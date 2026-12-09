using System.Diagnostics;
using System.IO.Compression;
using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace CompScope;

internal sealed record CaptureOptions(string[] Details, bool SourceOnly, string SkipNodes, string PruneNodes)
{
    public static readonly string[] AllDetails = ["parameters", "styles", "interactions", "viewport"];
}

internal sealed class RestartRequired(string message) : IOException(message) { }

internal sealed record Capture(byte[] Json, JsonObject Document, byte[] Screenshot, Dictionary<int,byte[]> WindowImages, CaptureOptions Options, double? DisplayDensity);

internal sealed class DeviceClient(string adb)
{
    public static readonly JsonDocumentOptions JsonOptions = new() { MaxDepth = 2048 };

    public async Task<byte[]> Run(CancellationToken token, params string[] args)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromSeconds(30));
        var info = new ProcessStartInfo(adb) { UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (var arg in args) info.ArgumentList.Add(arg);
        using var process = Process.Start(info) ?? throw new IOException("无法启动 ADB");
        using var cancel = timeout.Token.Register(() => {
            try { process.Kill(true); } catch (InvalidOperationException) { }
        });
        using var output = new MemoryStream();
        var errors = process.StandardError.ReadToEndAsync();
        await Task.WhenAll(process.StandardOutput.BaseStream.CopyToAsync(output, timeout.Token), errors,
            process.WaitForExitAsync(timeout.Token));
        if (process.ExitCode != 0) throw new IOException((await errors).Trim());
        return output.ToArray();
    }

    public async Task<string> Text(CancellationToken token, params string[] args) =>
        Encoding.UTF8.GetString(await Run(token, args)).Trim();

    private static async Task<(byte[] Bytes, JsonObject Object)> Exchange(int port, JsonObject request,
        CancellationToken token, byte[]? body = null)
    {
        using var socket = new TcpClient();
        await socket.ConnectAsync(IPAddress.Loopback, port, token);
        using var stream = socket.GetStream();
        await stream.WriteAsync(Encoding.UTF8.GetBytes(request.ToJsonString() + "\n"), token);
        if (body != null) await stream.WriteAsync(body, token);
        using var data = new MemoryStream();
        var buffer = new byte[65536];
        while (true)
        {
            int count = await stream.ReadAsync(buffer, token);
            if (count == 0) throw new EndOfStreamException("SDK 响应被截断");
            int end = Array.IndexOf(buffer, (byte)10, 0, count);
            data.Write(buffer, 0, end < 0 ? count : end);
            if (data.Length > 64 * 1024 * 1024) throw new InvalidDataException("SDK 响应过大");
            if (end >= 0) break;
        }
        var bytes = data.ToArray();
        var obj = JsonNode.Parse(bytes, documentOptions: JsonOptions)?.AsObject() ?? throw new InvalidDataException();
        ThrowIfError(obj);
        return (bytes, obj);
    }

    private static async Task<(byte[] Json, JsonObject Document, Dictionary<int,byte[]> Images)> ReadCapture(
        int port, JsonObject request, CancellationToken token)
    {
        using var socket=new TcpClient();
        await socket.ConnectAsync(IPAddress.Loopback,port,token);
        using var stream=socket.GetStream();
        await stream.WriteAsync(Encoding.UTF8.GetBytes(request.ToJsonString()+"\n"),token);
        var header=new byte[4];
        await stream.ReadExactlyAsync(header,token);
        int size=BinaryPrimitives.ReadInt32BigEndian(header);
        if (size<=0 || size>64*1024*1024) throw new InvalidDataException("SDK 压缩帧长度无效");
        var compressed=new byte[size];
        await stream.ReadExactlyAsync(compressed,token);
        using var gzip=new GZipStream(new MemoryStream(compressed),CompressionMode.Decompress);
        using var output=new MemoryStream();
        var buffer=new byte[65536];
        int n;
        while ((n=await gzip.ReadAsync(buffer,token))>0) {
            if (output.Length+n>96*1024*1024) throw new InvalidDataException("SDK 响应过大");
            output.Write(buffer,0,n);
        }
        var payload=output.GetBuffer();
        int length=checked((int)output.Length);
        int end=Array.IndexOf(payload,(byte)10,0,length);
        if (end<0 || payload[length-1]!=10) throw new InvalidDataException("SDK 响应不完整");
        var json=payload[..end];
        var doc=JsonNode.Parse(json,documentOptions:JsonOptions)!.AsObject();
        ThrowIfError(doc);
        var images=new Dictionary<int,byte[]>();
        int offset=end+1;
        bool binary = request["snapshotFormat"] != null;
        if (binary)
        {
            int count = (int?)doc["snapshotBytes"] ?? 0;
            if ((string?)doc["snapshotFormat"] != "snapshot-protobuf-v1" || count <= 0 || count > length-offset-1)
                throw new InvalidDataException("SDK 快照长度无效");
            json = SnapshotProtobuf.Decode(payload.AsSpan(offset, count), doc);
            doc = JsonNode.Parse(json, documentOptions: JsonOptions)!.AsObject();
            offset += count;
        }
        var windows=doc["windows"]!.AsArray();
        for (int i=0;i<windows.Count;i++) {
            if (windows[i]?["pngBytes"] is not {} count) continue;
            int bytes=(int)count;
            if (bytes<=0 || bytes>length-offset-1) throw new InvalidDataException("窗口截图不完整");
            images.Add(i,payload[offset..(offset+bytes)]);
            offset+=bytes;
        }
        if (offset!=length-(binary || images.Count>0 ? 1 : 0)) throw new InvalidDataException("窗口截图长度不匹配");
        return (json,doc,images);
    }

    private static void ThrowIfError(JsonObject response)
    {
        if ((string?)response["error"] is not string message) return;
        if ((string?)response["errorCode"] == "collector_restart_required" ||
            message.EndsWith("请重启目标应用以切换采集器构建。") || message.EndsWith("请重启目标应用以切换采集器版本。"))
            throw new RestartRequired(message);
        throw new IOException(message);
    }

    public async Task Restart(string serial, string package, CancellationToken token)
    {
        var resolved = await Text(token, "-s", serial, "shell", "cmd", "package", "resolve-activity", "--brief",
            "--user", "current", "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", "-p", package);
        var activity = resolved.Split('\n').Last().Trim();
        if (!activity.StartsWith(package + "/", StringComparison.Ordinal) || !Regex.IsMatch(activity, @"^[A-Za-z0-9_.]+/[A-Za-z0-9_.$]+$"))
            throw new IOException("找不到应用启动入口，请在设备上手动重启。");
        var result = await Text(token, "-s", serial, "shell", "am", "start", "-S", "-W", "--user", "current",
            "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", "-n", $"'{activity}'");
        if (!result.Split('\n').Any(line => line.Trim() == "Status: ok")) throw new IOException(result);
    }

    public async Task<Capture> Grab(string serial, string package, CaptureOptions options, CancellationToken token)
    {
        if (!Regex.IsMatch(package, @"^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)+$"))
            throw new ArgumentException("请选择有效的应用包名");
        var service = "localabstract:composeinspect." + package;
        var configuredPort = Environment.GetEnvironmentVariable("COMPSCOPE_ADB_FORWARD_PORT")
            ?? Environment.GetEnvironmentVariable("COMPSCOPE_ADB_FORWARD_PORT", EnvironmentVariableTarget.User);
        int port;
        if (string.IsNullOrWhiteSpace(configuredPort))
            port = int.Parse(await Text(token, "-s", serial, "forward", "tcp:0", service));
        else
        {
            if (!ushort.TryParse(configuredPort, out var fixedPort) || fixedPort == 0)
                throw new ArgumentException("COMPSCOPE_ADB_FORWARD_PORT 必须在 1 到 65535 之间");
            port = fixedPort;
            await Text(token, "-s", serial, "forward", "--no-rebind", $"tcp:{port}", service);
        }
        try
        {
            var hello = (await Exchange(port, new() { ["command"] = "hello" }, token)).Object;
            int pid = (int)hello["pid"]!;
            void CheckIdentity(JsonObject value)
            {
                if ((string?)value["packageName"] != package || (int?)value["pid"] != pid || (int?)value["protocolVersion"] != 1)
                    throw new InvalidDataException("应用进程或采集协议已变化，请重新抓取");
            }
            CheckIdentity(hello);
            var request = new JsonObject();
            var ready = hello;
            if (hello["collectorABI"] != null)
            {
                if ((int)hello["collectorABI"]! != 1) throw new InvalidDataException("采集器 ABI 不兼容");
                var dir = Path.Combine(AppContext.BaseDirectory, "Collector");
                var jar = await File.ReadAllBytesAsync(Path.Combine(dir, "collector.jar"), token);
                var manifest = JsonNode.Parse(await File.ReadAllBytesAsync(Path.Combine(dir, "collector.json"), token))!;
                var digest = Convert.ToHexString(SHA256.HashData(jar)).ToLowerInvariant();
                if (digest != (string?)manifest["digest"]) throw new InvalidDataException("采集器摘要不匹配");
                request = new() { ["command"]="prepare", ["pid"]=pid, ["collectorABI"]=1,
                    ["digest"]=digest, ["collectorVersion"]=(string?)manifest["version"],
                    ["signature"]=Convert.ToBase64String(await File.ReadAllBytesAsync(Path.Combine(dir,"collector.sig"),token)) };
                ready = (await Exchange(port, request, token)).Object;
                CheckIdentity(ready);
                if ((string?)ready["state"] == "missing")
                {
                    request["command"]="install";
                    request["length"]=jar.Length;
                    ready = (await Exchange(port, request, token, jar)).Object;
                    CheckIdentity(ready);
                }
                if ((string?)ready["digest"] != digest || ((bool?)hello["checksCollectorVersion"] == true &&
                    (string?)ready["collectorVersion"] != (string?)manifest["version"])) throw new InvalidDataException("采集器版本不匹配");
            }
            var capabilities = ready["capabilities"]!.AsArray().Select(v => (string?)v).ToHashSet();
            bool details = options.Details.Length > 0;
            bool sourceOnly = options.SourceOnly;
            if (!capabilities.Contains(details ? "component-details-v1" : "geometry-only-v1") ||
                (sourceOnly && !capabilities.Contains("source-only-v1"))) throw new InvalidDataException("请更新目标应用的 SDK");
            if (details && options.Details.Length < CaptureOptions.AllDetails.Length)
            {
                if (!capabilities.Contains("detail-selection-v1")) throw new IOException("当前采集器不支持按项抓取组件详情");
                request["detailSelection"] = string.Join(",", options.Details);
            }
            if (options.SkipNodes.Length + options.PruneNodes.Length > 0)
            {
                if (!capabilities.Contains("node-filters-v1")) throw new IOException("当前采集器不支持节点筛选");
                request["skipNodes"] = options.SkipNodes;
                request["pruneNodes"] = options.PruneNodes;
            }
            request["command"]="capture-gzip";
            request["windowImages"]=capabilities.Contains("window-images-v1");
            if (details && capabilities.Contains("snapshot-protobuf-v1")) request["snapshotFormat"] = "snapshot-protobuf-v1";
            request["geometryOnly"]=!details;
            request["onlySourceNodes"]=sourceOnly;
            var (bytes, document, images) = await ReadCapture(port, request, token);
            CheckIdentity(document);
            if ((bool?)document["complete"] != true || (bool?)document["geometryOnly"] != !details ||
                document["diagnostics"] is not JsonArray { Count: 0 }) throw new InvalidDataException("SDK 返回了不完整的组件树");
            if (document["detailSelection"] is JsonArray selection &&
                !options.Details.ToHashSet().SetEquals(selection.Select(value => (string?)value ?? "")))
                throw new InvalidDataException("SDK 返回的详情选项与请求不匹配");
            byte[] image = images.Count > 0 ? [] : await Run(token, "-s", serial, "exec-out","screencap","-p");
            double? density = null;
            try
            {
                var output = await Text(token, "-s", serial, "shell", "wm", "density");
                foreach (Match match in Regex.Matches(output, @"(?m)^(?:Physical|Override) density: (\d+)"))
                    if (int.TryParse(match.Groups[1].Value, out int dpi) && dpi > 0) density = dpi / 160.0;
            }
            catch (IOException) { }
            catch (OperationCanceledException) when (!token.IsCancellationRequested) { }
            return new(bytes, document, image, images, options, density);
        }
        finally { await Text(CancellationToken.None, "-s", serial, "forward","--remove","tcp:" + port); }
    }
}
