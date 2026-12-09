using System;
using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using Microsoft.Win32;

namespace DeskHush
{
    /// <summary>
    /// 壁纸底图（tech-design §10.2 预模糊红线）：不截屏，读壁纸文件按铺法重排 + 一次性高斯模糊 +
    /// 压暗遮罩，合成单张快照位图。运行时只贴图，零实时模糊——与 Mac 版"壁纸预取完成才收拢"同时序约定。
    /// 来源：DesktopDance Desktop.cs:634~764 的 Compose（真机验证过）。
    /// </summary>
    public static class Wallpaper
    {
        /// <summary>合成结果。Wallpaper 为 null 表示没有壁纸文件（用纯色遮罩兜底）。</summary>
        public sealed class Curtain
        {
            public BitmapSource? Bitmap;      // 已含模糊与压暗，尺寸 = 目标屏物理像素
            public Color Fallback = Color.FromRgb(20, 20, 20);
            public string Note = "";
        }

        /// <summary>
        /// 合成遮罩快照。pxW/pxH 为目标屏物理像素；blurRadius 为高斯半径；dim 为压暗透明度 0~0.4。
        /// </summary>
        public static Curtain Compose(int pxW, int pxH, double blurRadius, double dim)
        {
            var r = new Curtain();
            BitmapImage? src = LoadWallpaper(out string how);
            if (src == null)
            {
                r.Note = "遮罩：纯色背景（" + (how.Length == 0 ? "没有壁纸" : how) + "）";
                return r;
            }

            try
            {
                var visual = new DrawingVisual();
                using (var dc = visual.RenderOpen())
                {
                    // 底色（fit/center 的留边与模糊溢出的底）
                    dc.DrawRectangle(new SolidColorBrush(r.Fallback), null, new Rect(0, 0, pxW, pxH));
                    DrawWallpaper(dc, src, pxW, pxH, out r.Note);
                }
                visual.Effect = new BlurEffect { Radius = blurRadius, KernelType = KernelType.Gaussian };

                var rtb = new RenderTargetBitmap(pxW, pxH, 96, 96, PixelFormats.Pbgra32);
                rtb.Render(visual);

                // 压暗层单独画（模糊不该作用于压暗，Mac 版也是先模糊再压暗）
                var dimVisual = new DrawingVisual();
                using (var dc = dimVisual.RenderOpen())
                {
                    dc.DrawImage(rtb, new Rect(0, 0, pxW, pxH));
                    dc.DrawRectangle(new SolidColorBrush(Color.FromArgb((byte)Math.Round(dim * 255), 0, 0, 0)), null,
                        new Rect(0, 0, pxW, pxH));
                }
                var outBmp = new RenderTargetBitmap(pxW, pxH, 96, 96, PixelFormats.Pbgra32);
                outBmp.Render(dimVisual);
                outBmp.Freeze();               // 跨线程/多窗共享
                r.Bitmap = outBmp;
                r.Note = "遮罩：壁纸文件（" + how + "）+ 模糊 " + (int)blurRadius + "px + 压暗 " + Math.Round(dim * 100) + "%";
                return r;
            }
            catch (Exception ex)
            {
                r.Bitmap = null;
                r.Note = "壁纸处理失败（" + ex.GetType().Name + "），用纯色盖住真实图标";
                return r;
            }
        }

        /// <summary>读壁纸：优先 TranscodedWallpaper（系统转码后的真图），否则注册表 Wallpaper 指向的原图。</summary>
        static BitmapImage? LoadWallpaper(out string how)
        {
            how = "";
            try
            {
                string themes = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
                    @"Microsoft\Windows\Themes");
                string transcoded = Path.Combine(themes, "TranscodedWallpaper");
                if (File.Exists(transcoded) && new FileInfo(transcoded).Length > 0)
                {
                    var b = TryLoad(transcoded);
                    if (b != null) { how = "TranscodedWallpaper"; return b; }
                }

                string? path = Registry.GetValue(@"HKCU\Control Panel\Desktop", "Wallpaper", null) as string;
                if (!string.IsNullOrEmpty(path) && File.Exists(path))
                {
                    var b = TryLoad(path);
                    if (b != null) { how = "注册表壁纸"; return b; }
                }

                // 兜底：SPI_GETDESKWALLPAPER
                var sb = new System.Text.StringBuilder(520);
                if (Native.SystemParametersInfo(Native.SPI_GETDESKWALLPAPER, 520, sb, 0) && File.Exists(sb.ToString()))
                {
                    var b = TryLoad(sb.ToString());
                    if (b != null) { how = "SPI 壁纸"; return b; }
                }
            }
            catch
            {
                // 落到下面的纯色兜底
            }
            return null;
        }

        static BitmapImage? TryLoad(string path)
        {
            try
            {
                var b = new BitmapImage();
                b.BeginInit();
                b.CacheOption = BitmapCacheOption.OnLoad;   // 立即读全量，之后壁纸文件被改也不影响
                b.UriSource = new Uri(path);
                b.EndInit();
                b.Freeze();
                return b;
            }
            catch { return null; }
        }

        /// <summary>按注册表铺法画壁纸（WallpaperStyle: 0=居中 2=拉伸 6=适应 10=填充 22=跨越；TileWallpaper=1 平铺）。</summary>
        static void DrawWallpaper(DrawingContext dc, BitmapSource src, int pxW, int pxH, out string note)
        {
            int style = 2;
            bool tile = false;
            try
            {
                var k = Registry.CurrentUser.OpenSubKey(@"Control Panel\Desktop");
                if (k != null)
                {
                    if (int.TryParse(k.GetValue("WallpaperStyle") as string, out int st)) style = st;
                    tile = (k.GetValue("TileWallpaper") as string) == "1";
                }
            }
            catch { }

            double iw = src.PixelWidth, ih = src.PixelHeight;
            note = "style=" + style + (tile ? " tile" : "");

            if (tile)
            {
                Brush tileBrush = new ImageBrush(src)
                {
                    TileMode = TileMode.Tile,
                    Viewport = new Rect(0, 0, iw, ih),
                    ViewportUnits = BrushMappingMode.Absolute,
                };
                dc.DrawRectangle(tileBrush, null, new Rect(0, 0, pxW, pxH));
                return;
            }

            switch (style)
            {
                case 0:   // 居中
                    dc.DrawImage(src, new Rect((pxW - iw) / 2, (pxH - ih) / 2, iw, ih));
                    break;
                case 6:   // 适应（等比缩到能放进屏幕，可能留边）
                {
                    double s = Math.Min(pxW / iw, pxH / ih);
                    double w = iw * s, h = ih * s;
                    dc.DrawImage(src, new Rect((pxW - w) / 2, (pxH - h) / 2, w, h));
                    break;
                }
                case 10:  // 填充（等比缩到盖满屏幕，可能裁边）
                case 22:  // 跨越多屏（单屏语境按填充处理）
                {
                    double s = Math.Max(pxW / iw, pxH / ih);
                    double w = iw * s, h = ih * s;
                    dc.DrawImage(src, new Rect((pxW - w) / 2, (pxH - h) / 2, w, h));
                    break;
                }
                default:  // 2 及其他 = 拉伸
                    dc.DrawImage(src, new Rect(0, 0, pxW, pxH));
                    break;
            }
        }
    }
}
