using System.Text.Json.Nodes;
using Windows.Foundation;

namespace CompScope;

internal sealed class Component(string name, Component? parent, Rect bounds, int window, JsonObject raw)
{
    public string Name { get; } = name;
    public Component? Parent { get; } = parent;
    public Rect Bounds { get; } = bounds;
    public int Window { get; } = window;
    public JsonObject Raw { get; } = raw;
    public JsonObject? Layout { get; private set; }
    public JsonNode? Style { get; private set; }
    public int Depth { get; } = (parent?.Depth ?? -1) + 1;
    public string Description = "";
    public HashSet<string> CheckedFields = [];
    public string Source => Raw["source"]?["file"] is {} file ? $"{file}:{Raw["source"]?["line"]}" : "";
    public override string ToString() => Name;

    public string Markdown()
    {
        var path = new Stack<string>();
        for (Component? n = this; n != null; n = n.Parent)
            if (n == this || n.Source.Length > 0) path.Push($"{n.Source} ({n.Name})".Trim());
        return "## 组件路径\n" + string.Join("\n→ ", path) + "\n" + string.Join("\n", CheckedFields)
            + (Description.Length == 0 ? "" : "\n\n## 修改要求\n" + Description);
    }

    public static List<Component> Parse(JsonObject doc)
    {
        var result = new List<Component>();
        var windows = doc["windows"]!.AsArray();
        for (int i = 0; i < windows.Count; i++)
        {
            var window = windows[i]!;
            var offset = window["screenOffset"]!;
            foreach (var table in window["tables"]!.AsArray())
            {
                var records = new Dictionary<int,JsonNode>();
                if (table!["styleCatalogIndex"] is {} catalogIndex &&
                    window["styleCatalogs"]?[(int)catalogIndex]?["records"] is JsonArray catalog)
                    foreach (var record in catalog)
                        if (record?["layoutIdentity"] is {} id) records[(int)id]=record;
                var tree=table["tree"]!.AsObject();
                // Named calls may own a single anonymous layout with identical bounds.
                var layoutRoots = new Dictionary<JsonObject,(int Count, JsonObject? Layout)>();
                var postorder = new Stack<(JsonObject Raw,bool Visited)>();
                postorder.Push((tree,false));
                while (postorder.TryPop(out var frame))
                {
                    var children=frame.Raw["children"]!.AsArray();
                    if (!frame.Visited)
                    {
                        postorder.Push((frame.Raw,true));
                        foreach (var child in children) postorder.Push((child!.AsObject(),false));
                        continue;
                    }
                    int count=0;
                    JsonObject? layout=null;
                    if (frame.Raw["kind"]?.ToString()=="layout" || frame.Raw["layoutIdentity"] != null)
                    { count=1; layout=frame.Raw; }
                    else if ((bool?)doc["onlySourceNodes"]!=true)
                        foreach (var child in children) {
                            var next=layoutRoots[child!.AsObject()];
                            count=Math.Min(count+next.Count,2);
                            if (next.Count>0) layout=next.Layout;
                        }
                    layoutRoots.Add(frame.Raw,(count,layout));
                }
                var pending = new Stack<(JsonObject Raw, Component? Parent)>();
                pending.Push((table!["tree"]!.AsObject(), null));
                while (pending.TryPop(out var item))
                {
                    var parent = item.Parent;
                    if (item.Raw["name"]?.ToString() is { Length: >0 } name)
                    {
                        var b = item.Raw["boundsInWindow"]!;
                        var box = new Rect((double)b[0]! + (double)offset[0]!, (double)b[1]! + (double)offset[1]!,
                            (double)b[2]! - (double)b[0]!, (double)b[3]! - (double)b[1]!);
                        parent = new Component(name, parent, box, i, item.Raw);
                        var owner=layoutRoots[item.Raw];
                        if (owner.Count==1 && JsonNode.DeepEquals(owner.Layout?["boundsInWindow"],b))
                        {
                            parent.Layout=owner.Layout;
                            if (owner.Layout?["layoutIdentity"] is {} id && records.TryGetValue((int)id,out var style)) parent.Style=style;
                        }
                        result.Add(parent);
                    }
                    foreach (var child in item.Raw["children"]!.AsArray().Reverse())
                        pending.Push((child!.AsObject(), parent));
                }
            }
        }
        if (result.Count == 0) throw new InvalidDataException("没有可检查的 Compose 组件");
        return result;
    }
}
