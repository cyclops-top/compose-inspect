using System.Diagnostics;
using System.Text.RegularExpressions;
using System.Xml.Linq;
using Windows.Foundation;

namespace CompScope;

internal static class ClickVerifier
{
    private const string BoxPattern = @"\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]";
    private static InvalidOperationException Ambiguous() => new("无法确认唯一且未遮挡的点击目标，请重新抓取");
    private static bool Contains(Match box, Point p) => box.Success &&
        int.Parse(box.Groups[1].Value) <= p.X && p.X < int.Parse(box.Groups[3].Value) &&
        int.Parse(box.Groups[2].Value) <= p.Y && p.Y < int.Parse(box.Groups[4].Value);

    private static void CheckInput(string dump, string package, int pid, Point point, int rotation, int width, int height)
    {
        dump = dump.Replace("\r","");
        var focus = Regex.Match(dump, @"\n  FocusedWindows:\n\s*displayId=0, name='([^'\n]+)'\s*\n  FocusRequests:");
        var display = Regex.Match(dump, @"(?s)\n  Display: 0\n(.*?)\n    Windows:\n(.*?)(?:\n  \S|$)");
        var name = focus.Groups[1].Value;
        var header = display.Groups[1].Value;
        var displays = dump.Split('\n').Where(l => l.Contains("Viewport ") && l.Contains("isActive=[1]"))
            .Select(l => Regex.Match(l,@"displayId=(\d+),").Groups[1].Value).ToHashSet();
        if (!displays.SetEquals(["0"]) || !name.Contains(" " + package + "/") ||
            !header.Contains($"logicalSize={width}x{height}") || !header.Contains($"ROT_{90*rotation}")) throw Ambiguous();
        int index=0;
        foreach (var line in display.Groups[2].Value.Split('\n'))
        {
            var row=Regex.Match(line.Trim(),@"^(\d+): name=(.*?), id=");
            if (!row.Success) continue;
            var flags=Regex.Match(line,@", inputConfig=([^,]+),");
            if (int.Parse(row.Groups[1].Value)!=index++ || !flags.Success || !line.Contains(", displayId=0,")) throw Ambiguous();
            var values=flags.Groups[1].Value.Split(" | ").ToHashSet();
            if (row.Groups[2].Value==name)
            {
                if (!line.Contains($", ownerPid={pid},") || values.Contains("NOT_TOUCHABLE") || values.Contains("NOT_VISIBLE") ||
                    !Contains(Regex.Match(line,"touchableRegion="+BoxPattern+","),point)) throw Ambiguous();
                return;
            }
            if (values.Contains("NOT_VISIBLE") || (values.Contains("SPY") && values.Contains("TRUSTED_OVERLAY"))) continue;
            var frame=Regex.Match(line,"frame="+BoxPattern);
            if (!frame.Success || Contains(frame,point) || !(values.Contains("NOT_TOUCHABLE") || line.Contains("touchableRegion=<empty>") ||
                line.Contains("touchableRegion="+frame.Value[6..]+","))) throw Ambiguous();
        }
        throw Ambiguous();
    }

    public static async Task Run(DeviceClient client, string serial, string package, int pid, Component original,
        List<Component> before, bool sourceOnly, string expected, int width, int height, CancellationToken token)
    {
        string Key(Component node)
        {
            var path=new Stack<string>();
            for (Component? n=node;n!=null;n=n.Parent)
            {
                if (n.Name.StartsWith("Lazy") || n.Name=="ReusableContent") return "";
                path.Push(n.Source+" "+n.Name);
            }
            return string.Join("\n",path);
        }
        var key=Key(original);
        if (key.Length == 0 || original.Source.Length == 0 || original.Window!=0 || before.Count(n=>Key(n)==key)!=1) throw Ambiguous();
        var fresh=await client.Grab(serial,package,true,sourceOnly,token);
        if ((int?)fresh.Document["pid"] != pid) throw Ambiguous();
        var matches=Component.Parse(fresh.Document).Where(n=>Key(n)==key).ToList();
        if (matches.Count != 1) throw Ambiguous();
        var node=matches[0];
        if (node.Window != 0 || node.Bounds != original.Bounds ||
            node.Layout?["interaction"]?["hasClickAction"]?.GetValue<bool>() != true ||
            node.Layout?["layoutIdentity"] == null || node.Layout?["layoutIdentity"]?.ToString()!=original.Layout?["layoutIdentity"]?.ToString()) throw Ambiguous();
        Point center=new(Math.Floor(node.Bounds.X+node.Bounds.Width/2),Math.Floor(node.Bounds.Y+node.Bounds.Height/2));
        async Task<XElement> Hierarchy()
        {
            var xml=await client.Text(token,"-s",serial,"exec-out","uiautomator","dump","/dev/tty");
            var end=xml.IndexOf("</hierarchy>",StringComparison.Ordinal);
            if (end<0 || end>8*1024*1024) throw Ambiguous();
            return XElement.Parse(xml[..(end+12)]);
        }
        bool Expected(XElement tree) => tree.Descendants("node").Any(n=>(string?)n.Attribute("package")==package &&
            ((string?)n.Attribute("text")==expected || (string?)n.Attribute("content-desc")==expected));
        var tree=await Hierarchy();
        if (Expected(tree)) throw new InvalidOperationException("预期文本已存在");
        var actions=tree.Descendants("node").Where(n=>(string?)n.Attribute("clickable")=="true" &&
            Contains(Regex.Match((string?)n.Attribute("bounds")??"",BoxPattern),center)).ToList();
        var bounds=$"[{node.Bounds.Left},{node.Bounds.Top}][{node.Bounds.Right},{node.Bounds.Bottom}]";
        if (actions.Count!=1 || (string?)actions[0].Attribute("package")!=package || (string?)actions[0].Attribute("enabled")!="true" ||
            (string?)actions[0].Attribute("bounds")!=bounds) throw Ambiguous();
        var input=await client.Text(token,"-s",serial,"shell","dumpsys","input");
        CheckInput(input,package,pid,center,(int?)tree.Attribute("rotation")??-1,width,height);
        await client.Text(token,"-s",serial,"shell","input","tap",((int)center.X).ToString(),((int)center.Y).ToString());
        var watch=Stopwatch.StartNew();
        do {
            if (Expected(await Hierarchy())) return;
            await Task.Delay(250,token);
        } while (watch.Elapsed < TimeSpan.FromSeconds(15));
        throw new TimeoutException("已点击一次，等待预期文本超时");
    }
}
