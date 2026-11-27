using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace CompScope;

internal static class WindowScreenshot
{
    // SDK windows arrive frontmost first. Composite their premultiplied pixels back to front
    // so 2D, the eyedropper and the textured scene all refer to the same captured frame.
    public static async Task<byte[]> Composite(Capture capture, CancellationToken token)
    {
        if (capture.WindowImages.Count==0) return capture.Screenshot;
        var size=capture.Document["displaySize"]!;
        int width=(int)size[0]!,height=(int)size[1]!;
        if (width<=0 || height<=0 || (long)width*height>32_000_000) throw new InvalidDataException("无效的屏幕尺寸");
        var pixels=new byte[width*height*4];
        foreach (var (index,png) in capture.WindowImages.OrderByDescending(entry=>entry.Key))
        {
            using var input=new MemoryStream(png).AsRandomAccessStream();
            var decoder=await BitmapDecoder.CreateAsync(input);
            var source=(await decoder.GetPixelDataAsync(BitmapPixelFormat.Bgra8,BitmapAlphaMode.Premultiplied,
                new BitmapTransform(),ExifOrientationMode.IgnoreExifOrientation,ColorManagementMode.DoNotColorManage)).DetachPixelData();
            int w=(int)decoder.PixelWidth,h=(int)decoder.PixelHeight;
            var origin=capture.Document["windows"]![index]!["screenOffset"]!;
            int left=(int)origin[0]!,top=(int)origin[1]!;
            int x0=Math.Max(0,-left),x1=Math.Min(w,width-left);
            if (x1<=x0) continue;
            for (int y=Math.Max(0,-top);y<Math.Min(h,height-top);y++) {
                token.ThrowIfCancellationRequested();
                int src=(y*w+x0)*4,dst=((top+y)*width+left+x0)*4;
                for (int x=x0;x<x1;x++,src+=4,dst+=4) {
                    int inverse=255-source[src+3];
                    for (int c=0;c<4;c++) pixels[dst+c]=(byte)(source[src+c]+(pixels[dst+c]*inverse+127)/255);
                }
            }
        }
        using var stream=new InMemoryRandomAccessStream();
        var encoder=await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId,stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8,BitmapAlphaMode.Premultiplied,(uint)width,(uint)height,96,96,pixels);
        await encoder.FlushAsync();
        stream.Seek(0);
        using var reader=new DataReader(stream); await reader.LoadAsync((uint)stream.Size);
        var result=new byte[stream.Size]; reader.ReadBytes(result); return result;
    }
}
