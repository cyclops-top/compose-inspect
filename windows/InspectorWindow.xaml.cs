using System.Diagnostics;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Windows.System;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Rectangle = Microsoft.UI.Xaml.Shapes.Rectangle;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.Storage;
using Windows.Storage.Pickers;
using Windows.Storage.Streams;
using Windows.Graphics.Imaging;
using WinRT.Interop;

namespace CompScope;

public sealed partial class InspectorWindow : Window
{
    private readonly Dictionary<TreeViewNode,Component> treeItems = [];
    private readonly ApplicationDataContainer settings = ApplicationData.Current.LocalSettings;
    private CancellationTokenSource? work;
    private Capture? capture;
    private string captureSerial = "";
    private List<Component> nodes = [];
    private Dictionary<Component, TreeViewNode> visible = [];
    private List<Component> lastHits = [];
    private Component? selected;
    private List<Component> issues = [];
    private List<(Component Item, string Text)>? undo;
    private bool selecting;
    private bool rebuilding;
    private byte[]? pixels;
    private readonly Dictionary<int,BitmapImage> windowImages = [];
    private static async Task<BitmapImage> DecodeImage(byte[] bytes)
    {
        using var stream = new InMemoryRandomAccessStream();
        using (var writer = new DataWriter(stream)) { writer.WriteBytes(bytes); await writer.StoreAsync(); writer.DetachStream(); }
        stream.Seek(0);
        var bitmap = new BitmapImage(); await bitmap.SetSourceAsync(stream); return bitmap;
    }

    public InspectorWindow()
    {
        InitializeComponent();
        ExtendsContentIntoTitleBar=true;
        SetTitleBar(TitleDrag);
        void UpdateCaptionInset() => Toolbar.Padding=new Thickness(8,0,
            AppWindow.TitleBar.RightInset/(Toolbar.XamlRoot?.RasterizationScale ?? 1)+8,0);
        Toolbar.Loaded+=(_,_)=>UpdateCaptionInset();
        Toolbar.SizeChanged+=(_,_)=>UpdateCaptionInset();
        InitializeScene();
        Mode3D.IsEnabled=false;
        AppMenu.Flyout.Closed += (_,_) => TargetMode(this,new RoutedEventArgs());
        EnableCanvasPan();
        string? sdk = Environment.GetEnvironmentVariable("ANDROID_HOME") ?? Environment.GetEnvironmentVariable("ANDROID_SDK_ROOT");
        string candidate = Path.Combine(sdk ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Android","Sdk"), "platform-tools","adb.exe");
        AdbPath.Text = settings.Values["adb"] as string ?? Environment.GetEnvironmentVariable("ADB") ?? (File.Exists(candidate) ? candidate : "adb.exe");
        Simplify.IsChecked = settings.Values["simplify"] as bool? ?? true;
        Details.IsChecked = settings.Values["details"] as bool? ?? false;
        SourceOnly.IsChecked = settings.Values["source"] as bool? ?? false;
        Closed += (_,_) => work?.Cancel();
        if (settings.Values["treeWidth"] is double tree) TreeColumn.Width=new GridLength(tree);
        if (settings.Values["infoWidth"] is double info) InfoColumn.Width=new GridLength(info);
        if (settings.Values["issueHeight"] is double height) IssueRow.Height=new GridLength(height);
        Activated += FirstActivation;
    }

    private void Resize(object sender, DragDeltaEventArgs args)
    {
        if (sender is not Thumb bar) return;
        double width=Inspector.ActualWidth;
        switch (bar.Tag)
        {
            case "tree":
                var tree=Math.Clamp(TreeColumn.ActualWidth+args.HorizontalChange,110,Math.Max(110,width-InfoColumn.ActualWidth-180));
                TreeColumn.Width=new GridLength(tree); settings.Values["treeWidth"]=tree; break;
            case "info":
                var info=Math.Clamp(InfoColumn.ActualWidth-args.HorizontalChange,125,Math.Max(125,width-TreeColumn.ActualWidth-180));
                InfoColumn.Width=new GridLength(info); settings.Values["infoWidth"]=info; break;
            case "issues":
                var height=Math.Clamp(IssueRow.ActualHeight-args.VerticalChange,125,Math.Max(125,IssueRow.ActualHeight+Inspector.ActualHeight-180));
                IssueRow.Height=new GridLength(height); settings.Values["issueHeight"]=height; break;
        }
    }
    private void KeyPressed(object sender,KeyRoutedEventArgs args)
    {
        if (args.Key==VirtualKey.Escape) { lastHits.Clear(); Select(null); args.Handled=true; }
    }
    private void CopyAllShortcut(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    { CopyAll(this,new RoutedEventArgs()); args.Handled=true; }
    private void CopyCurrentShortcut(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    { CopyCurrent(this,new RoutedEventArgs()); args.Handled=true; }

    private void FirstActivation(object sender, WindowActivatedEventArgs args)
    {
        Activated -= FirstActivation;
        Refresh(this, new RoutedEventArgs());
    }

    private async Task Busy(Func<CancellationToken,Task> action)
    {
        if (work != null) return;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(90));
        work = timeout;
        DeviceMenu.IsEnabled=AppMenu.IsEnabled=false;
        CaptureIcon.Glyph="\uE71A"; ToolTipService.SetToolTip(GrabButton,"停止");
        try { await action(timeout.Token); }
        catch (OperationCanceledException) { Status.Text = "操作已取消或超时"; }
        catch (Exception ex) { Status.Text = ex.Message; }
        finally {
            work=null; DeviceMenu.IsEnabled=AppMenu.IsEnabled=true;
            CaptureIcon.Glyph="\uE722"; ToolTipService.SetToolTip(GrabButton,"获取界面"); GrabButton.IsEnabled=Devices.SelectedItem!=null;
        }
    }

    private DeviceClient Client() => new(AdbPath.Text.Trim());
    private async void Refresh(object sender, RoutedEventArgs e) => await Busy(async token => {
        var client = Client();
        var previous = Devices.SelectedItem as string;
        var devices = (await client.Text(token, "devices")).Split('\n').Select(s => s.Trim().Split('\t'))
            .Where(s => s.Length == 2 && s[1] == "device").Select(s => s[0]).ToList();
        Devices.ItemsSource = devices;
        Devices.SelectedItem = devices.Contains(previous ?? "") ? previous : devices.FirstOrDefault();
        settings.Values["adb"] = AdbPath.Text;
        await LoadPackages(token);
    });

    private async void DeviceChanged(object sender, SelectionChangedEventArgs e) => await Busy(LoadPackages);
    private async Task LoadPackages(CancellationToken token)
    {
        Packages.ItemsSource = null;
        Packages.Text = "";
        if (Devices.SelectedItem is not string serial) { DeviceMenu.Content="选择设备"; Status.Text = "未发现已授权设备"; return; }
        Packages.ItemsSource = (await Client().Text(token,"-s",serial,"shell","pm","list","packages"))
            .Split('\n').Select(s => s.Trim()).Where(s => s.StartsWith("package:")).Select(s => s[8..]).Order().ToList();
        var model=await Client().Text(token,"-s",serial,"shell","getprop","ro.product.model");
        DeviceMenu.Content=string.IsNullOrEmpty(model)?serial:model;
        Status.Text = serial;
    }

    private async void Grab(object sender, RoutedEventArgs e) => await Busy(async token => {
        if (Devices.SelectedItem is not string serial) throw new InvalidOperationException("请先选择设备");
        var client = Client();
        var package = Packages.Text;
        if (Foreground.IsChecked == true)
        {
            var activities = await client.Text(token,"-s",serial,"shell","dumpsys","activity","activities");
            var match = Regex.Match(activities, @"(?:topResumedActivity|mResumedActivity)[^\n]*?\s([A-Za-z_][A-Za-z0-9_.]*)/");
            if (!match.Success) throw new IOException("无法识别前台应用，可关闭自动识别后手动选择");
            Packages.Text = package = match.Groups[1].Value;
        }
        bool details = Details.IsChecked == true, source = SourceOnly.IsChecked == true;
        settings.Values["details"] = details;
        settings.Values["source"] = source;
        ResetIssues();
        Status.Text = "正在抓取 " + package;
        var next = await client.Grab(serial, package, details, source, token);
        var parsed = await Task.Run(() => Component.Parse(next.Document), token);
        next=next with {Screenshot=await Task.Run(()=>WindowScreenshot.Composite(next,token),token)};
        var bitmap=await DecodeImage(next.Screenshot);
        var decoded=new Dictionary<int,BitmapImage>();
        foreach (var (index,png) in next.WindowImages) decoded.Add(index,await DecodeImage(png));
        token.ThrowIfCancellationRequested();
        windowImages.Clear();
        foreach (var entry in decoded) windowImages.Add(entry.Key,entry.Value);
        captureSerial = serial;
        capture = next;
        EmptyCanvas.Visibility=Visibility.Collapsed; Mode3D.IsEnabled=true;
        CaptureInfo.Visibility=Visibility.Visible; CaptureSummary.Text=$"本次通过 SDK 获取\n{package}\n{parsed.Count} 个组件";
        ResetScene(this,new RoutedEventArgs());
        selecting=true;
        PropertyTab.ItemsSource=details ? new[]{"基础","定位","参数","状态","样式"} : new[]{"基础","定位"};
        PropertyTab.SelectedIndex=0; selecting=false;
        nodes = parsed;
        Screen.Source = bitmap;
        Picture.Width = bitmap.PixelWidth;
        Picture.Height = bitmap.PixelHeight;
        rebuilding = true;
        WindowsMenu.ItemsSource = new[]{"全部窗口"}.Concat(Enumerable.Range(1,next.Document["windows"]!.AsArray().Count).Select(i => $"窗口 {i}")).ToList();
        WindowsMenu.SelectedIndex = 0;
        rebuilding = false;
        Rebuild();
        pixels = null;
        Fit(this,new RoutedEventArgs());
        Status.Text = $"{package} · {nodes.Count} 个组件";
    });
    private async void VerifyClick(object sender, RoutedEventArgs e) => await Busy(async token => {
        if (selected is not {} node || capture is not {} current || string.IsNullOrWhiteSpace(ExpectedText.Text))
            throw new InvalidOperationException("选择组件并输入预期文本");
        if (Devices.SelectedItem as string != captureSerial) throw new InvalidOperationException("设备已改变，请重新抓取");
        var doc=current.Document;
        if ((bool?)doc["geometryOnly"] != false) throw new InvalidOperationException("请开启组件详情并重新抓取");
        string package=(string)doc["packageName"]!;
        var client=Client();
        await ClickVerifier.Run(client,captureSerial,package,(int)doc["pid"]!,node,nodes,(bool?)doc["onlySourceNodes"]==true,
            ExpectedText.Text,(int)Picture.Width,(int)Picture.Height,token);
        Status.Text="单次点击验证成功";
    });
    private void Stop(object sender, RoutedEventArgs e) => work?.Cancel();

    private static bool IsImplementationNode(Component node)
    {
        string? file=System.IO.Path.GetFileName((string?)node.Raw["source"]?["file"]);
        switch(node.Name) {
            case "Layout":
                return file is "Layout.kt" or "Text.kt" or "BasicText.kt" or "Box.kt" or "Row.kt"
                    or "Column.kt" or "Spacer.kt" or "SubcomposeLayout.kt" or "Icon.kt" or "Image.kt" or "FlowLayout.kt";
            case "ReusableComposeNode":
                return file is null or "Layout.kt" or "SubcomposeLayout.kt" or "Composables.kt" or "LookaheadScope.kt";
            case "BasicText" when file is null or "Text.kt":
                for(var parent=node.Parent;parent!=null;parent=parent.Parent)
                    if(parent.Name=="Text") return true;
                return false;
            default:
                return node.Name is "CompositionLocalProvider" or "SaveableStateProvider" or "ReusableContent"
                    or "SideEffect" or "LaunchedEffect" or "ProvideCommonCompositionLocals";
        }
    }

    private void Rebuild()
    {
        if (rebuilding || Tree == null) return;
        int index=WindowsMenu.SelectedIndex-1;
        bool single=windowImages.TryGetValue(index,out var image);
        Screen.Opacity=single ? 0 : 1;
        WindowImage.Source=image;
        if (single && capture?.Document["windows"]?[index]?["screenOffset"] is {} origin) {
            Canvas.SetLeft(WindowImage,(double)origin[0]!); Canvas.SetTop(WindowImage,(double)origin[1]!);
            WindowImage.Width=image!.PixelWidth; WindowImage.Height=image.PixelHeight;
        }
        pixels=null;
        visible.Clear(); treeItems.Clear(); Tree.RootNodes.Clear(); lastHits.Clear();
        foreach (var n in nodes)
        {
            if (WindowsMenu.SelectedIndex > 0 && n.Window != WindowsMenu.SelectedIndex - 1) continue;
            if (Simplify.IsChecked == true && n.Parent!=null && IsImplementationNode(n)) continue;
            if (!n.Name.Contains(Search.Text,StringComparison.OrdinalIgnoreCase)) continue;
            var item = new TreeViewNode { Content = n.Name, IsExpanded = n.Parent == null };
            visible.Add(n,item); treeItems.Add(item,n);
            var ancestor = n.Parent;
            while (ancestor != null && !visible.ContainsKey(ancestor)) ancestor = ancestor.Parent;
            if (ancestor == null) Tree.RootNodes.Add(item); else visible[ancestor].Children.Add(item);
        }
        sceneDirty=true; if(in3D) BuildScene();
        Select(null);
    }
    private void SimplifyChanged(object sender, RoutedEventArgs e)
    {
        settings.Values["simplify"]=Simplify.IsChecked==true;
        Rebuild();
    }
    private void TargetMode(object sender,RoutedEventArgs e)
    {
        Packages.IsEnabled=Foreground.IsChecked!=true;
        AppMenu.Content=Foreground.IsChecked==true ? "自动获取前台应用" : string.IsNullOrWhiteSpace(Packages.Text) ? "选择应用" : Packages.Text;
    }
    private void Zoom(object sender,RoutedEventArgs e)
    {
        var factor=((Button)sender).Tag?.ToString()=="in" ? 1.25 : .8;
        Viewport.ChangeView(null,null,(float)Math.Clamp(Viewport.ZoomFactor*factor,Viewport.MinZoomFactor,Viewport.MaxZoomFactor),true);
    }
    private void ChooseTool(object sender,RoutedEventArgs e)
    {
        PanTool.IsChecked=ReferenceEquals(sender,PanTool); SelectTool.IsChecked=ReferenceEquals(sender,SelectTool); ColorPick.IsChecked=ReferenceEquals(sender,ColorPick);
    }
    private void EnableCanvasPan()
    {
        Point? anchor=null;
        double left=0,top=0;
        Picture.PointerPressed+=(_,e)=>{
            if ((PanTool.IsChecked!=true && !SpaceDown()) || !e.GetCurrentPoint(Picture).Properties.IsLeftButtonPressed) return;
            anchor=e.GetCurrentPoint(Viewport).Position; left=Viewport.HorizontalOffset; top=Viewport.VerticalOffset;
            Picture.CapturePointer(e.Pointer); e.Handled=true;
        };
        Picture.PointerMoved+=(_,e)=>{
            if (anchor is not {} start) return;
            var p=e.GetCurrentPoint(Viewport).Position;
            Viewport.ChangeView(left+start.X-p.X,top+start.Y-p.Y,null,true); e.Handled=true;
        };
        Picture.PointerReleased+=(_,e)=>{ if(anchor!=null) { Picture.ReleasePointerCapture(e.Pointer); anchor=null; e.Handled=true; } };
        Picture.PointerCaptureLost+=(_,_)=>anchor=null;
    }
    private void CaptureOrStop(object sender,RoutedEventArgs e)
    {
        if (work!=null) work.Cancel(); else Grab(sender,e);
    }
    private void TabChanged(object sender,SelectionChangedEventArgs e)
    {
        if (!selecting && selected!=null) Select(selected);
    }
    private void FilterText(object sender, TextChangedEventArgs e) => Rebuild();
    private void FiltersChanged(object sender, SelectionChangedEventArgs e) => Rebuild();
    private void TreeInvoked(TreeView sender, TreeViewItemInvokedEventArgs args)
    {
        lastHits.Clear();
        if ((args.InvokedItem as TreeViewNode ?? sender.SelectedNode) is {} row && treeItems.TryGetValue(row,out var node)) Select(node);
    }

    private void Fit(object sender, RoutedEventArgs e)
    {
        if (capture == null) return;
        var scale = Math.Min(Viewport.ActualWidth / Picture.Width, Viewport.ActualHeight / Picture.Height);
        Viewport.ChangeView(0,0,(float)Math.Clamp(scale,Viewport.MinZoomFactor,Viewport.MaxZoomFactor),true);
    }
    private void ParentNode(object sender, RoutedEventArgs e)
    {
        var parent = selected?.Parent;
        while (parent != null && !visible.ContainsKey(parent)) parent=parent.Parent;
        if (parent != null) Select(parent);
    }
    private async void ShowJson(object sender, RoutedEventArgs e)
    {
        if (capture == null) return;
        var json = System.Text.Encoding.UTF8.GetString(capture.Json);
        var dialog = new ContentDialog { Title="原始采集 JSON", XamlRoot=Picture.XamlRoot,
            Content=new TextBox { Text=json, IsReadOnly=true, AcceptsReturn=true, MaxHeight=480,
                TextWrapping=TextWrapping.Wrap }, PrimaryButtonText="复制", CloseButtonText="关闭" };
        if (await dialog.ShowAsync() == ContentDialogResult.Primary) Copy(json);
    }
    private async void ReadColor(Point point)
    {
        if (capture is not {} snapshot) return;
        int index=WindowsMenu.SelectedIndex-1;
        var source=snapshot.Screenshot;
        int width=(int)Picture.Width,height=(int)Picture.Height;
        if (snapshot.WindowImages.TryGetValue(index,out var png)) {
            source=png; point.X-=Canvas.GetLeft(WindowImage); point.Y-=Canvas.GetTop(WindowImage);
            width=(int)WindowImage.Width; height=(int)WindowImage.Height;
        }
        if (point.X<0 || point.Y<0 || point.X>=width || point.Y>=height) return;
        try {
            if (pixels == null)
            {
                using var stream = new InMemoryRandomAccessStream();
                using (var writer = new DataWriter(stream)) {
                    writer.WriteBytes(source); await writer.StoreAsync(); writer.DetachStream();
                }
                stream.Seek(0);
                var decoder = await BitmapDecoder.CreateAsync(stream);
                var data = await decoder.GetPixelDataAsync(BitmapPixelFormat.Rgba8,BitmapAlphaMode.Straight,
                    new BitmapTransform(),ExifOrientationMode.IgnoreExifOrientation,ColorManagementMode.DoNotColorManage);
                if (capture != snapshot || index!=WindowsMenu.SelectedIndex-1) return;
                pixels = data.DetachPixelData();
            }
            int offset = checked(4 * ((int)point.Y * width + (int)point.X));
            if (offset >= 0 && offset + 3 < pixels.Length) {
                string color = $"#{pixels[offset]:X2}{pixels[offset+1]:X2}{pixels[offset+2]:X2}";
                Copy(color); Status.Text = $"已复制 {color}";
            }
        } catch (Exception ex) { Status.Text = ex.Message; }
    }
    private void Pick(object sender, TappedRoutedEventArgs e)
    {
        if (PanTool.IsChecked==true || SpaceDown()) return;
        var point = e.GetPosition(Picture);
        if (ColorPick.IsChecked == true) { ReadColor(point); return; }
        var hits = visible.Keys.Reverse().Where(n => n.Bounds.Contains(point))
            .OrderBy(n => n.Bounds.Width * n.Bounds.Height).ToList();
        if (SkipBounds.IsChecked==true) hits=hits.DistinctBy(n=>n.Bounds).ToList();
        int index = hits.SequenceEqual(lastHits) && selected != null ? hits.IndexOf(selected) + 1 : 0;
        lastHits = hits;
        Select(hits.Count == 0 ? null : hits[index % hits.Count]);
    }

    private void Measure(object sender,PointerRoutedEventArgs args)
    {
        if (selected == null || capture == null) return;
        var point=args.GetCurrentPoint(Picture).Position;
        var hovered=visible.Keys.Where(n=>n!=selected && n.Bounds.Contains(point))
            .OrderBy(n=>n.Bounds.Width*n.Bounds.Height).ThenByDescending(n=>n.Depth).FirstOrDefault();
        if (hovered == null) return;
        var a=selected.Bounds; var b=hovered.Bounds;
        double x=Math.Max(0,Math.Max(a.Left-b.Right,b.Left-a.Right));
        double y=Math.Max(0,Math.Max(a.Top-b.Bottom,b.Top-a.Bottom));
        Status.Text=x>0 || y>0 ? $"{hovered.Name} · 水平间距 {x:g} px · 垂直间距 {y:g} px"
            : $"{hovered.Name} · 边缘偏移 L {b.Left-a.Left:g}  T {b.Top-a.Top:g}  R {a.Right-b.Right:g}  B {a.Bottom-b.Bottom:g} px";
    }
    private static int EstimateTokens(string value)
    {
        int ascii=value.Count(c=>c<128);
        return (int)Math.Ceiling(ascii/4.0+(System.Text.Encoding.UTF8.GetByteCount(value)-ascii)/2.0);
    }
    private string AllIssues() => string.Join("\n\n",issues.Select((n,i) => $"{i+1}. {n.Markdown()}"));
    private void UpdatePreview()
    {
        Preview.Text=selected?.Markdown() ?? "";
        TokenCount.Text=$"预计 Token · 当前 {EstimateTokens(Preview.Text)} · 全部 {EstimateTokens(AllIssues())}";
    }
    private void Select(Component? item)
    {
        selecting = true;
        selected = item;
        NoSelection.Visibility=item==null ? Visibility.Visible : Visibility.Collapsed;
        PropertyPane.Visibility=item==null ? Visibility.Collapsed : Visibility.Visible;
        SourceButton.Visibility=PropertyTab.SelectedIndex==1 ? Visibility.Visible : Visibility.Collapsed;
        VerifyPane.Visibility=PropertyTab.SelectedIndex==3 ? Visibility.Visible : Visibility.Collapsed;
        Heading.Text = item?.Name ?? "";
        Location.Text = item?.Source ?? "";
        Fields.Children.Clear();
        Description.IsEnabled = item != null;
        Description.Text = item?.Description ?? "";
        UpdatePreview();
        if (item != null)
        {
            if (visible.TryGetValue(item,out var row))
            {
                for (var p = row.Parent; p != null; p = p.Parent) p.IsExpanded = true;
                Tree.SelectedNode = row;
            }
            var keys = PropertyTab.SelectedIndex switch {
                0 => new[]{"name","kind","boundsInWindow"}, 1 => new[]{"source","sourceInfo"},
                3 => new[]{"interaction","interactionError"}, _ => Array.Empty<string>()
            };
            var fields = item.Raw.Where(f=>keys.Contains(f.Key)).ToList();
            if (PropertyTab.SelectedIndex==2 && item.Raw["parameters"] is JsonArray parameters)
                foreach (var parameter in parameters)
                    fields.Add(new(parameter?["name"]?.ToString() ?? "参数",parameter?["value"]));
            if (PropertyTab.SelectedIndex==4 && item.Style is {} style) fields.Add(new("布局样式",style));
            if (PropertyTab.SelectedIndex==3 && item.Layout?["interaction"] is {} interaction && item.Raw["interaction"] == null)
                fields.Add(new("交互状态",interaction));
            foreach (var field in fields)
            {
                var label = field.Key + " · " + field.Value;
                var check = new CheckBox { Content = new TextBlock { Text=label, TextWrapping=TextWrapping.Wrap }, IsChecked=item.CheckedFields.Contains(label) };
                check.Click += (_,_) => { if (check.IsChecked == true) item.CheckedFields.Add(label); else item.CheckedFields.Remove(label);
                    undo = null; UpdatePreview(); };
                Fields.Children.Add(check);
            }
        }
        else Tree.SelectedNode = null;
        selecting = false;
        Draw(); Project();
    }
    private void Redraw(object sender, RoutedEventArgs e) => Draw();
    private void Draw()
    {
        Overlay.Children.Clear();
        void Outline(Rect b, bool active)
        {
            if (b.Width <= 0 || b.Height <= 0) return;
            var shape = new Rectangle { Width=b.Width, Height=b.Height, StrokeThickness=active ? 4 : 1,
                Stroke=new SolidColorBrush(active ? Colors.OrangeRed : Colors.DodgerBlue) };
            Canvas.SetLeft(shape,b.X); Canvas.SetTop(shape,b.Y); Overlay.Children.Add(shape);
        }
        if (Frames.IsChecked == true) foreach (var b in visible.Keys.Select(n => n.Bounds).Distinct()) Outline(b,false);
        if (selected != null) Outline(selected.Bounds,true);
    }

    private void Edit(object sender, TextChangedEventArgs e)
    {
        if (selecting || selected == null) return;
        undo = null;
        selected.Description = Description.Text;
        if (string.IsNullOrWhiteSpace(Description.Text)) issues.Remove(selected);
        else if (!issues.Contains(selected)) issues.Add(selected);
        UpdateIssues();
        UpdatePreview();
    }
    private void UpdateIssues()
    {
        Issues.ItemsSource=issues.ToList(); IssueTitle.Text=$"问题列表 · {issues.Count}";
        NoIssues.Visibility=issues.Count==0 ? Visibility.Visible : Visibility.Collapsed;
    }
    private void IssueClicked(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is Component n) { Search.Text=""; WindowsMenu.SelectedIndex=0; Select(n); }
    }
    private void ResetIssues()
    {
        foreach (var n in nodes) { n.Description=""; n.CheckedFields.Clear(); }
        undo=null; issues.Clear(); UpdateIssues(); Select(selected);
    }
    private void ClearIssues(object sender, RoutedEventArgs e)
    {
        if (issues.Count == 0) return;
        undo = issues.Select(n => (n,n.Description)).ToList();
        foreach (var n in issues) n.Description="";
        issues.Clear(); UpdateIssues(); Select(selected);
    }
    private void Undo(object sender, RoutedEventArgs e)
    {
        if (undo == null) return;
        foreach (var (n,text) in undo) { n.Description=text; issues.Add(n); }
        undo=null; UpdateIssues(); Select(selected);
    }
    private static void Copy(string text)
    {
        if (text.Length == 0) return;
        var data = new DataPackage(); data.SetText(text); Clipboard.SetContent(data);
    }
    private void CopyCurrent(object sender, RoutedEventArgs e) => Copy(Preview.Text);
    private void CopyAll(object sender, RoutedEventArgs e) => Copy(AllIssues());
    private async void Export(object sender, RoutedEventArgs e)
    {
        if (capture is not {} snapshot) return;
        try {
            var picker = new FileSavePicker { SuggestedFileName = "CompScope" };
            InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
            picker.FileTypeChoices.Add("JSON",new List<string>{".json"});
            if (await picker.PickSaveFileAsync() is {} file) await FileIO.WriteBytesAsync(file,snapshot.Json);
        } catch (Exception ex) { Status.Text=ex.Message; }
    }
    private async void ChooseProject(object sender, RoutedEventArgs e)
    {
        try {
            var picker = new FolderPicker();
            InitializeWithWindow.Initialize(picker,WindowNative.GetWindowHandle(this));
            picker.FileTypeFilter.Add("*");
            if (await picker.PickSingleFolderAsync() is {} folder) {
                settings.Values["project"] = folder.Path; Status.Text=folder.Path;
            }
        } catch (Exception ex) { Status.Text=ex.Message; }
    }
    private async void OpenSource(object sender, RoutedEventArgs e)
    {
        if (selected?.Raw["source"] is not {} source || source["file"] is not {} name) return;
        try {
            string fileName = Path.GetFileName(name.ToString());
            string? path = null;
            if (settings.Values["project"] is string project && Directory.Exists(project))
            {
                var matches = await Task.Run(() => Directory.EnumerateFiles(project,fileName,
                    new EnumerationOptions { RecurseSubdirectories=true, IgnoreInaccessible=true,
                        AttributesToSkip=System.IO.FileAttributes.ReparsePoint|System.IO.FileAttributes.Hidden }).Take(2).ToList());
                if (matches.Count == 1) path = matches[0];
            }
            if (path == null) {
                var picker = new FileOpenPicker();
                InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
                picker.FileTypeFilter.Add(".kt"); picker.FileTypeFilter.Add(".java");
                Status.Text="选择 " + fileName;
                if (await picker.PickSingleFileAsync() is not {} file) return;
                if (!file.Name.Equals(fileName,StringComparison.OrdinalIgnoreCase)) throw new IOException("请选择匹配的源码文件");
                path=file.Path;
            }
            string studio = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"Android","Android Studio","bin","studio64.exe");
            var info = new ProcessStartInfo(File.Exists(studio) ? studio : "studio64.exe") { UseShellExecute=false };
            info.ArgumentList.Add("--line"); info.ArgumentList.Add(source["line"]?.ToString() ?? "1"); info.ArgumentList.Add(path);
            Process.Start(info)?.Dispose();
        } catch (Exception ex) { Status.Text=ex.Message; }
    }
}
