// Use the Windows desktop geometry engine for Boolean operations in screenshot coordinates.
// Only the resulting contours are handed to the WinUI scene.
using System.Text.Json.Nodes;
using G = System.Windows.Media;
using Box = System.Windows.Rect;
using P = System.Windows.Point;
using X = Microsoft.UI.Xaml.Media;

namespace CompScope;

internal static class SceneGeometry
{
    internal static Box Bounds(Component node) =>
        new(node.Bounds.X,node.Bounds.Y,node.Bounds.Width,node.Bounds.Height);

    private static Box LayerBox(JsonNode layer)
    {
        var b=layer["bounds"];
        if (b==null || (double?)b["width"] is not >0 || (double?)b["height"] is not >0) return Box.Empty;
        return new((double)b["x"]!, (double)b["y"]!, (double)b["width"]!, (double)b["height"]!);
    }

    internal static IEnumerable<JsonNode> Layers(Component node) =>
        (node.Style?["layers"] as JsonArray)?.OfType<JsonNode>() ?? Enumerable.Empty<JsonNode>();

    internal static G.Geometry Outline(Component node)
    {
        var box=Bounds(node);
        var layer=Layers(node).FirstOrDefault(l=>LayerBox(l)==box && (string?)l["kind"] is "clip" or "background");
        return Shape(box,layer?["shape"]);
    }

    internal static G.Geometry ClipChildren(Component node,G.Geometry inherited)
    {
        var result=inherited;
        foreach (var layer in Layers(node))
        {
            if ((string?)layer["kind"]!="clip" || layer["unsupported"]!=null ||
                (string?)layer["shape"]?["kind"] is not ("rounded" or "cut" or "rectangle" or "path")) continue;
            result=Intersect(result,Shape(LayerBox(layer),layer["shape"]));
        }
        return result;
    }

    internal static bool Mergeable(Component parent,Component child)
    {
        if (Bounds(parent)!=Bounds(child)) return false;
        if (JsonNode.DeepEquals(parent.Style,child.Style)) return true;
        bool Plain(JsonNode layer) => layer["unsupported"]==null && ((double?)layer["alpha"]??1)==1;
        return Layers(parent).All(l=>Plain(l) && (string?)l["kind"]=="padding") &&
            Layers(child).All(l=>Plain(l) && ((string?)l["kind"]=="padding" ||
                ((string?)l["kind"]=="background" && LayerBox(l)==Bounds(child) &&
                (l["shape"]==null || (string?)l["shape"]?["kind"]=="rectangle"))));
    }

    internal static G.Geometry Intersect(G.Geometry a,G.Geometry b)
    {
        if (Box.Intersect(a.Bounds,b.Bounds).IsEmpty) return G.Geometry.Empty;
        if (a is G.RectangleGeometry && a.Bounds.Contains(b.Bounds)) return b;
        if (b is G.RectangleGeometry && b.Bounds.Contains(a.Bounds)) return a;
        return Combine(a,b,G.GeometryCombineMode.Intersect);
    }
    internal static G.Geometry Combine(G.Geometry a,G.Geometry b,G.GeometryCombineMode mode) =>
        G.Geometry.Combine(a,b,mode,null,.25,G.ToleranceType.Absolute);

    private static G.Geometry Shape(Box box,JsonNode? shape)
    {
        if(box.IsEmpty) return G.Geometry.Empty;
        string? kind=(string?)shape?["kind"];
        if(kind is not ("path" or "rounded" or "cut")) return new G.RectangleGeometry(box);
        var path=new G.StreamGeometry { FillRule=(bool?)shape?["evenOdd"]==true ? G.FillRule.EvenOdd : G.FillRule.Nonzero };
        using var ctx=path.Open();
        if(kind=="path" && shape?["commands"] is JsonArray commands)
        {
            foreach(var command in commands.OfType<JsonArray>()) {
                P PointAt(int i)=>new(box.X+(double)command[i]!*box.Width,box.Y+(double)command[i+1]!*box.Height);
                switch((string?)command[0]) {
                    case "Move": ctx.BeginFigure(PointAt(1),true,true); break;
                    case "Line": ctx.LineTo(PointAt(1),true,false); break;
                    case "Quadratic": ctx.QuadraticBezierTo(PointAt(1),PointAt(3),true,false); break;
                    case "Cubic": ctx.BezierTo(PointAt(1),PointAt(3),PointAt(5),true,false); break;
                }
            }
        }
        else {
            double Radius(string key)=>Math.Clamp((double?)shape?["radiiPx"]?[key]??0,0,Math.Min(box.Width,box.Height)/2);
            double tl=Radius("topLeft"),tr=Radius("topRight"),br=Radius("bottomRight"),bl=Radius("bottomLeft");
            void Corner(double x,double y,double r){
                if(kind=="rounded" && r>0) ctx.ArcTo(new(x,y),new(r,r),0,false,G.SweepDirection.Clockwise,true,false);
                else ctx.LineTo(new(x,y),true,false);
            }
            ctx.BeginFigure(new(box.Left+tl,box.Top),true,true);
            ctx.LineTo(new(box.Right-tr,box.Top),true,false); Corner(box.Right,box.Top+tr,tr);
            ctx.LineTo(new(box.Right,box.Bottom-br),true,false); Corner(box.Right-br,box.Bottom,br);
            ctx.LineTo(new(box.Left+bl,box.Bottom),true,false); Corner(box.Left,box.Bottom-bl,bl);
            ctx.LineTo(new(box.Left,box.Top+tl),true,false); Corner(box.Left+tl,box.Top,tl);
        }
        return path;
    }

    internal static X.PathGeometry ToXaml(G.Geometry geometry,Box origin)
    {
        var flat=geometry.GetFlattenedPathGeometry(.35,G.ToleranceType.Absolute);
        var result=new X.PathGeometry {FillRule=flat.FillRule==G.FillRule.EvenOdd ? X.FillRule.EvenOdd : X.FillRule.Nonzero};
        Windows.Foundation.Point Local(P p)=>new(p.X-origin.X,p.Y-origin.Y);
        foreach(var f in flat.Figures)
        {
            var figure=new X.PathFigure {StartPoint=Local(f.StartPoint),IsClosed=true,IsFilled=true};
            var lines=new X.PolyLineSegment();
            foreach(var seg in f.Segments) {
                if(seg is G.PolyLineSegment poly) foreach(var p in poly.Points) lines.Points.Add(Local(p));
                else if(seg is G.LineSegment line) lines.Points.Add(Local(line.Point));
            }
            figure.Segments.Add(lines); result.Figures.Add(figure);
        }
        return result;
    }
}
