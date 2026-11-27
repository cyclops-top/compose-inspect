using System.Text.Json.Nodes;
using G = System.Windows.Media;
using Box = System.Windows.Rect;
using FacePath = Microsoft.UI.Xaml.Shapes.Path;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.System;
using Windows.UI.Core;

namespace CompScope;

public sealed partial class InspectorWindow
{
    // Each retained visual uses screenshot pixel coordinates. Only its projection changes while orbiting.
    private sealed class Surface(Component node, G.Geometry face, int rank, bool paints)
    {
        public readonly Component Node=node;
        public readonly G.Geometry Face=face;
        public readonly Box Box=face.Bounds;
        public int Rank=rank, Level;
        public bool Paints=paints;
        public readonly Canvas Visual=new();
        public readonly FacePath Outline=new();
        public readonly FacePath Sides=new();
        public readonly List<(Point A, Point B)> Edges=[];
    }

    private readonly List<Surface> surfaces = [];
    private readonly Dictionary<Component,Surface> surfaceFor = [];
    private double yaw, pitch, sceneZoom, panX, panY;
    private bool in3D, sceneDirty = true;

    private void InitializeScene()
    {
        Point? pressed=null;
        Point previous=default;
        bool dragged=false, pan=false;
        Component? pressedNode=null;
        Scene.PointerPressed+=(_,e)=>{
            var point=e.GetCurrentPoint(Scene);
            if (e.Pointer.PointerDeviceType!=PointerDeviceType.Mouse || !point.Properties.IsLeftButtonPressed) return;
            pressed=previous=point.Position; dragged=false; pan=SpaceDown();
            pressedNode=HitComponent(e.OriginalSource as DependencyObject);
            Scene.CapturePointer(e.Pointer); e.Handled=true;
        };
        Scene.PointerMoved+=(_,e)=>{
            if (pressed is not {} start) return;
            var point=e.GetCurrentPoint(Scene).Position;
            if (!dragged && Math.Abs(point.X-start.X)+Math.Abs(point.Y-start.Y)<4) return;
            dragged=true;
            if (pan) { panX+=point.X-previous.X; panY+=point.Y-previous.Y; }
            else { yaw+=(point.X-previous.X)*.009; pitch=Math.Clamp(pitch-(point.Y-previous.Y)*.009,-1.48,1.48); }
            previous=point; Project(); e.Handled=true;
        };
        Scene.PointerReleased+=(_,e)=>{
            if (pressed==null) return;
            if (!dragged && !pan && pressedNode!=null) Select(pressedNode);
            pressed=null; Scene.ReleasePointerCapture(e.Pointer); e.Handled=true;
        };
        Scene.PointerCaptureLost+=(_,_)=>pressed=null;
        Scene.ManipulationMode = ManipulationModes.TranslateX | ManipulationModes.TranslateY | ManipulationModes.Scale;
        Scene.ManipulationDelta += (_, e) => {
            if (Math.Abs(e.Delta.Scale - 1) > .0001) ZoomScene(e.Position,e.Delta.Scale);
            var delta=e.Delta.Translation;
            if (SpaceDown() || e.Cumulative.Scale != 1) { panX+=delta.X; panY+=delta.Y; }
            else { yaw+=delta.X*.009; pitch=Math.Clamp(pitch-delta.Y*.009,-1.48,1.48); }
            Project(); e.Handled=true;
        };
        Scene.PointerWheelChanged += (_, e) => {
            var point=e.GetCurrentPoint(Scene);
            ZoomScene(point.Position,Math.Exp(Math.Clamp(point.Properties.MouseWheelDelta/800.0,-1,1)));
            Project(); e.Handled=true;
        };
        Scene.Tapped += (_, e) => {
            if (e.PointerDeviceType!=PointerDeviceType.Mouse && HitComponent(e.OriginalSource as DependencyObject) is {} node)
            { Select(node); e.Handled=true; }
        };
        Scene.SizeChanged += (_,_) => Project();
        ResetScene(this,new RoutedEventArgs());
    }

    private Component? HitComponent(DependencyObject? source)
    {
        for (var element=source; element!=null && element!=Scene; element=VisualTreeHelper.GetParent(element))
            if (element is FrameworkElement {Tag: Component node}) return node;
        return null;
    }

    private static bool SpaceDown() =>
        InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Space).HasFlag(CoreVirtualKeyStates.Down);

    private void ZoomScene(Point anchor,double factor)
    {
        double next=Math.Clamp(sceneZoom*factor,.12,12);
        double ratio=next/sceneZoom;
        panX=(anchor.X-Scene.ActualWidth/2)*(1-ratio)+panX*ratio;
        panY=(anchor.Y-Scene.ActualHeight/2)*(1-ratio)+panY*ratio;
        sceneZoom=next;
    }

    private void ResetScene(object sender,RoutedEventArgs e)
    {
        yaw=-.48; pitch=.21; sceneZoom=1; panX=panY=0; Project();
    }
    private void SetMode(object sender,RoutedEventArgs e)
    {
        in3D=ReferenceEquals(sender,Mode3D) && capture!=null;
        Mode2D.IsChecked=!in3D; Mode3D.IsChecked=in3D;
        Scene.Visibility=ResetView.Visibility=in3D ? Visibility.Visible : Visibility.Collapsed;
        Viewport.Visibility=CanvasTools.Visibility=SkipBounds.Visibility=in3D ? Visibility.Collapsed : Visibility.Visible;
        if (in3D) { if (sceneDirty) BuildScene(); Project(); }
    }
    private void BuildScene()
    {
        Scene.Children.Clear(); surfaces.Clear(); surfaceFor.Clear(); sceneDirty=false;
        if (Screen.Source is not BitmapImage screen) return;
        var screenBox=new Box(0,0,screen.PixelWidth,screen.PixelHeight);
        int windowBase=0;
        foreach(var group in nodes.GroupBy(n=>n.Window).OrderByDescending(g=>g.Key))
        {
            if (!group.Any(visible.ContainsKey)) continue;
            BitmapImage bitmap=screen;
            double x=0,y=0;
            var window=capture!.Document["windows"]![group.Key]!;
            if(windowImages.TryGetValue(group.Key,out var local) && window["screenOffset"] is {} offset) {
                bitmap=local; x=(double)offset[0]!; y=(double)offset[1]!;
            }
            var imageBox=new Box(x,y,bitmap.PixelWidth,bitmap.PixelHeight);
            var list=CollectFaces(group.ToList(),window,Box.Intersect(screenBox,imageBox));
            // One SDK window image is already composited. Assign each pixel to its topmost
            // paint-bearing surface, including surfaces from other composition tables.
            var painted=new List<Surface>();
            foreach(var surface in list.AsEnumerable().Reverse()) {
                G.Geometry texture=surface.Paints ? surface.Face : G.Geometry.Empty;
                if(surface.Paints) {
                    foreach(var front in painted) {
                        if(texture.Bounds.IsEmpty) break;
                        if(!front.Box.IntersectsWith(texture.Bounds)) continue;
                        texture=SceneGeometry.Combine(texture,front.Face,G.GeometryCombineMode.Exclude);
                    }
                    painted.Add(surface);
                }
                CreateVisual(surface,texture,bitmap,imageBox);
                surface.Level+=windowBase;
                surfaces.Add(surface);
            }
            if(list.Count>0) windowBase=list.Max(s=>s.Level)+2;
        }
    }

    private List<Surface> CollectFaces(List<Component> windowNodes,JsonNode window,Box viewport)
    {
        var ranks=new Dictionary<int,int>();
        if(window["styleCatalogs"] is JsonArray { Count:1 } catalogs && catalogs[0]?["records"] is JsonArray records)
            for(int i=0;i<records.Count;i++)
                if(records[i]?["layoutIdentity"] is {} id && !ranks.TryAdd((int)id,i)) { ranks.Clear(); break; }

        var rankOf=new Dictionary<Component,int>();
        var layoutHosts=new HashSet<int>();
        foreach(var n in windowNodes.AsEnumerable().Reverse()) {
            if(n.Layout?["layoutIdentity"] is {} identity && ranks.TryGetValue((int)identity,out int rank)) {
                rankOf[n]=rank;
                if(n.Name is "SubcomposeLayout" or "BoxWithConstraints" && SceneGeometry.Layers(n).All(l=>
                    (string?)l["kind"] is "padding" or "clip" || ((string?)l["kind"]=="unsupported" &&
                    ((string?)l["name"])?.EndsWith("PaddingModifierElement")==true))) layoutHosts.Add((int)identity);
            }
            if(n.Parent!=null && rankOf.TryGetValue(n,out int childRank))
                rankOf[n.Parent]=Math.Min(rankOf.GetValueOrDefault(n.Parent,int.MaxValue),childRank);
        }
        var clipByNode=new Dictionary<Component,G.Geometry>();
        var parentOf=new Dictionary<Component,Component?>();
        var children=new Dictionary<Component,int>();
        foreach(var n in windowNodes) {
            var parent=n.Parent;
            if(parent!=null && !visible.ContainsKey(parent)) parent=parentOf[parent];
            parentOf[n]=parent;
            if(visible.ContainsKey(n) && parent!=null && !SceneGeometry.Bounds(n).IsEmpty)
                children[parent]=children.GetValueOrDefault(parent)+1;
        }
        var faces=new List<Surface>();
        var imageClip=new G.RectangleGeometry(viewport);
        foreach(var n in windowNodes) {
            var inherited=n.Parent!=null ? clipByNode[n.Parent] : imageClip;
            clipByNode[n]=SceneGeometry.ClipChildren(n,inherited);
            if(!visible.ContainsKey(n) || n.Bounds.Width<=0 || n.Bounds.Height<=0) continue;
            var face=SceneGeometry.Intersect(SceneGeometry.Outline(n),inherited);
            if(face.Bounds.IsEmpty || face.GetArea()<.5) continue;
            var parent=parentOf[n];
            int rank=rankOf.GetValueOrDefault(n,int.MaxValue);
            bool paints=n.Layout?["layoutIdentity"] is not {} id || !layoutHosts.Contains((int)id);
            if(parent!=null && children[parent]==1 && surfaceFor.TryGetValue(parent,out var outer) &&
                SceneGeometry.Mergeable(parent,n) && outer.Box==face.Bounds &&
                SceneGeometry.Combine(outer.Face,face,G.GeometryCombineMode.Xor).GetArea()<.25) {
                surfaceFor[n]=outer; outer.Rank=rank; outer.Paints=paints; continue;
            }
            var surface=new Surface(n,face,rank,paints);
            surfaceFor[n]=surface; faces.Add(surface);
        }
        // A partial layout catalog cannot order independent composition tables reliably.
        if(faces.All(s=>s.Rank!=int.MaxValue)) faces=faces.OrderBy(s=>s.Rank).ToList();
        for(int i=0;i<faces.Count;i++) {
            var s=faces[i];
            for(int j=0;j<i;j++) {
                var lower=faces[j];
                if(lower.Level<s.Level || !lower.Box.IntersectsWith(s.Box)) continue;
                if(lower.Face.FillContainsWithDetail(s.Face)!=G.IntersectionDetail.Empty)
                    s.Level=lower.Level+1;
            }
        }
        return faces;
    }

    private void CreateVisual(Surface surface,G.Geometry texture,BitmapImage image,Box imageBox)
    {
        var box=surface.Box;
        surface.Visual.Width=box.Width; surface.Visual.Height=box.Height;
        surface.Visual.Tag=surface.Node; surface.Sides.Tag=surface.Node;
        if(!texture.Bounds.IsEmpty && texture.GetArea()>=.5) {
            var bounds=texture.Bounds;
            // Relative brush coordinates refer to the remaining path's bounds, not the original node.
            var brush=new ImageBrush {ImageSource=image,Stretch=Stretch.Fill,RelativeTransform=new MatrixTransform {
                Matrix=new Matrix(imageBox.Width/bounds.Width,0,0,imageBox.Height/bounds.Height,
                    (imageBox.X-bounds.X)/bounds.Width,(imageBox.Y-bounds.Y)/bounds.Height)}};
            surface.Visual.Children.Add(new FacePath {Data=SceneGeometry.ToXaml(texture,box),Fill=brush});
        }
        surface.Outline.Data=SceneGeometry.ToXaml(surface.Face,box);
        surface.Visual.Children.Add(surface.Outline);
        // Side walls describe the physical perimeter, independently of the screenshot cutouts.
        var contour=SceneGeometry.ToXaml(surface.Face,box);
        foreach(var f in contour.Figures) {
            var previous=f.StartPoint;
            foreach(var segment in f.Segments.OfType<PolyLineSegment>())
                foreach(var point in segment.Points) {
                    if(point!=previous) surface.Edges.Add((previous,point));
                    previous=point;
                }
            if(previous!=f.StartPoint) surface.Edges.Add((previous,f.StartPoint));
        }
        surface.Sides.Fill=new SolidColorBrush(Windows.UI.Color.FromArgb(255,110,125,144));
        Scene.Children.Add(surface.Sides); Scene.Children.Add(surface.Visual);
    }
    private void Project()
    {
        if (!in3D || Scene.ActualWidth<=0 || Scene.ActualHeight<=0 || surfaces.Count==0) return;
        double w=Scene.ActualWidth,h=Scene.ActualHeight, imageW=Picture.Width,imageH=Picture.Height;
        Scene.Clip=new RectangleGeometry {Rect=new Rect(0,0,w,h)};
        double unit=Math.Min(w*.76/imageW,h*.77/imageH)*sceneZoom;
        int levels=surfaces.Max(s=>s.Level);
        double gap=Math.Max(imageW,imageH)*.22/6;
        double cy=Math.Cos(yaw),sy=Math.Sin(yaw),cp=Math.Cos(pitch),sp=Math.Sin(pitch);
        Point Map(double x,double y,double z) {
            x-=imageW/2; y-=imageH/2;
            return new(w/2+panX+unit*(cy*x+sy*z),h/2+panY+unit*(sp*sy*x+cp*y-sp*cy*z));
        }
        var highlight=selected!=null ? surfaceFor.GetValueOrDefault(selected) : null;
        foreach(var s in surfaces) {
            var b=s.Box; double z=(s.Level-levels*.5)*gap;
            var a=Map(b.Left,b.Top,z); var right=Map(b.Right,b.Top,z);
            var bottom=Map(b.Right,b.Bottom,z); var left=Map(b.Left,b.Bottom,z);
            var sideMesh=new PathGeometry {FillRule=FillRule.Nonzero};
            double back=z-gap*(.065/.22);
            foreach(var (start,end) in s.Edges) {
                var p=Map(b.X+start.X,b.Y+start.Y,z); var q=Map(b.X+end.X,b.Y+end.Y,z);
                var far=Map(b.X+end.X,b.Y+end.Y,back);
                if((q.X-p.X)*(far.Y-q.Y)-(q.Y-p.Y)*(far.X-q.X)<=0) continue;
                var f=new PathFigure {StartPoint=p,IsClosed=true};
                f.Segments.Add(new PolyLineSegment {Points=new PointCollection {q,far,Map(b.X+start.X,b.Y+start.Y,back)}});
                sideMesh.Figures.Add(f);
            }
            s.Sides.Data=sideMesh;
            s.Visual.RenderTransform=new MatrixTransform { Matrix=new Matrix((right.X-a.X)/b.Width,(right.Y-a.Y)/b.Width,
                (left.X-a.X)/b.Height,(bottom.Y-right.Y)/b.Height,a.X,a.Y) };
            int order=(cy>=0 ? s.Level : levels-s.Level)*2;
            Canvas.SetZIndex(s.Sides,order); Canvas.SetZIndex(s.Visual,order+1);
            bool active=s==highlight;
            s.Outline.Stroke=new SolidColorBrush(active ? Colors.OrangeRed : Windows.UI.Color.FromArgb(55,120,135,153));
            s.Outline.StrokeThickness=(active?2:.5)/unit;
        }
    }
}
