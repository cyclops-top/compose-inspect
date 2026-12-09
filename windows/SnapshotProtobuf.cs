using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace CompScope;

internal static class SnapshotProtobuf
{
    private static int ReadInteger(ref ReadOnlySpan<byte> data)
    {
        int value = 0;
        for (int shift = 0; shift <= 28 && !data.IsEmpty; shift += 7)
        {
            byte next = data[0];
            data = data[1..];
            if (shift == 28 && next > 7) break;
            value |= (next & 127) << shift;
            if (next < 128) return value;
        }
        throw new InvalidDataException("快照索引无效");
    }

    public static byte[] Decode(ReadOnlySpan<byte> data, JsonObject header)
    {
        var strings = new List<string>();
        var utf8 = new UTF8Encoding(false, true);
        ReadOnlySpan<byte> events = default, references = default;
        while (!data.IsEmpty)
        {
            int tag = ReadInteger(ref data);
            int size = ReadInteger(ref data);
            if (size > data.Length) throw new InvalidDataException("快照字段被截断");
            var field = data[..size];
            data = data[size..];
            switch (tag)
            {
                case 10 when strings.Count < 2_000_000: strings.Add(utf8.GetString(field)); break;
                case 18 when events.IsEmpty: events = field; break;
                case 26 when references.IsEmpty: references = field; break;
                default: throw new InvalidDataException("快照字段无效");
            }
        }
        if (events.IsEmpty || events.Length > 2_000_000 || events[0] != 5)
            throw new InvalidDataException("快照根节点无效");
        using var output = new MemoryStream();
        using var writer = new Utf8JsonWriter(output, new() { MaxDepth = DeviceClient.JsonOptions.MaxDepth });
        var containers = new Stack<byte>();
        for (int i = 0; i < events.Length; i++)
        {
            byte kind = events[i];
            string text = "";
            if (kind is 3 or 4 or 8)
            {
                int index = ReadInteger(ref references);
                if (index >= strings.Count) throw new InvalidDataException("快照字符串索引无效");
                text = strings[index];
            }
            if (writer.BytesCommitted + writer.BytesPending + (long)text.Length > 96 * 1024 * 1024)
                throw new InvalidDataException("展开的快照过大");
            switch (kind)
            {
                case 0: writer.WriteNullValue(); break;
                case 1: case 2: writer.WriteBooleanValue(kind == 2); break;
                case 3: writer.WriteStringValue(text); break;
                case 4:
                    var number = new Utf8JsonReader(Encoding.UTF8.GetBytes(text));
                    if (!number.Read() || number.TokenType != JsonTokenType.Number || number.Read())
                        throw new InvalidDataException("快照数值无效");
                    writer.WriteRawValue(text); break;
                case 5: writer.WriteStartObject(); containers.Push(kind); break;
                case 6: writer.WriteStartArray(); containers.Push(kind); break;
                case 7 when containers.TryPop(out byte container):
                    if (containers.Count == 0)
                    {
                        if (i != events.Length - 1) throw new InvalidDataException("快照包含多余事件");
                        foreach (string key in new[] { "protocolVersion", "sdkVersion", "pid", "packageName" })
                            if (header[key] is {} value) { writer.WritePropertyName(key); value.WriteTo(writer); }
                    }
                    if (container == 5) writer.WriteEndObject(); else writer.WriteEndArray();
                    break;
                case 8: writer.WritePropertyName(text); break;
                default: throw new InvalidDataException("快照事件无效");
            }
        }
        if (containers.Count != 0 || !references.IsEmpty) throw new InvalidDataException("快照不完整");
        writer.Flush();
        return output.ToArray();
    }
}
