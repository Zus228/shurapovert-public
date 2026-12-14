using System;
using System.Globalization;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;

static class NcnnCpu
{
    const string Ncnn = "ncnn.dll";
    const int BgrToRgb = 2 | (1 << 16);
    const int RgbToBgr = 1 | (2 << 16);
    const int Factor = 4;
    const int Padding = 10;
#if ARM64
    const string Architecture = "arm64";
#else
    const string Architecture = "x64";
#endif
    static readonly float[] Normalize = { 1f / 255f, 1f / 255f, 1f / 255f };
    static readonly float[] Denormalize = { 255f, 255f, 255f };

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr LoadLibraryEx(string dll, IntPtr file, uint flags);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern IntPtr ncnn_net_create();
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern void ncnn_net_destroy(IntPtr net);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern IntPtr ncnn_net_get_option(IntPtr net);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern void ncnn_option_set_use_vulkan_compute(IntPtr option, int value);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern void ncnn_option_set_num_threads(IntPtr option, int value);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode, ExactSpelling = true)]
    static extern int ncnn_net_load_param_w(IntPtr net, string filename);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode, ExactSpelling = true)]
    static extern int ncnn_net_load_model_w(IntPtr net, string filename);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern IntPtr ncnn_mat_from_pixels(byte[] pixels, int type, int w, int h, int stride, IntPtr allocator);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern void ncnn_mat_substract_mean_normalize(IntPtr mat, float[] means, float[] norms);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern void ncnn_mat_destroy(IntPtr mat);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern int ncnn_mat_get_w(IntPtr mat);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern int ncnn_mat_get_h(IntPtr mat);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern void ncnn_mat_to_pixels(IntPtr mat, [Out] byte[] pixels, int type, int stride);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern IntPtr ncnn_extractor_create(IntPtr net);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl)]
    static extern void ncnn_extractor_destroy(IntPtr extractor);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    static extern int ncnn_extractor_input(IntPtr extractor, [MarshalAs(UnmanagedType.LPStr)] string name, IntPtr mat);
    [DllImport(Ncnn, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    static extern int ncnn_extractor_extract(IntPtr extractor, [MarshalAs(UnmanagedType.LPStr)] string name, out IntPtr mat);

    static void RequireSuccess(int code, string operation)
    {
        if (code != 0) throw new InvalidOperationException(operation + " failed (" + code + ")");
    }

    static Bitmap Draw(Image image, int width, int height, PixelFormat format)
    {
        var output = new Bitmap(width, height, format);
        using (var graphics = Graphics.FromImage(output))
        using (var attributes = new ImageAttributes())
        {
            graphics.CompositingMode = CompositingMode.SourceCopy;
            graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
            graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
            attributes.SetWrapMode(WrapMode.TileFlipXY);
            graphics.DrawImage(image, new Rectangle(0, 0, width, height),
                0, 0, image.Width, image.Height, GraphicsUnit.Pixel, attributes);
        }
        return output;
    }

    static byte[] GetPixels(Bitmap image)
    {
        int rowLength = checked(image.Width * 3);
        byte[] pixels = new byte[checked(image.Height * rowLength)];
        var data = image.LockBits(new Rectangle(0, 0, image.Width, image.Height),
            ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try
        {
            for (int row = 0; row < image.Height; row++)
                Marshal.Copy(IntPtr.Add(data.Scan0, row * data.Stride), pixels, row * rowLength, rowLength);
        }
        finally { image.UnlockBits(data); }
        return pixels;
    }

    static Bitmap CreateBitmap(byte[] bytes, int width, int height)
    {
        var bitmap = new Bitmap(width, height, PixelFormat.Format24bppRgb);
        int rowLength = width * 3;
        var data = bitmap.LockBits(new Rectangle(0, 0, width, height),
            ImageLockMode.WriteOnly, PixelFormat.Format24bppRgb);
        try
        {
            for (int row = 0; row < height; row++)
                Marshal.Copy(bytes, row * rowLength, IntPtr.Add(data.Scan0, row * data.Stride), rowLength);
        }
        finally { bitmap.UnlockBits(data); }
        return bitmap;
    }

    static byte[] RunTile(IntPtr net, byte[] input, int width, int height)
    {
        IntPtr inputMat = IntPtr.Zero;
        IntPtr outputMat = IntPtr.Zero;
        IntPtr extractor = IntPtr.Zero;
        try
        {
            inputMat = ncnn_mat_from_pixels(input, BgrToRgb, width, height, width * 3, IntPtr.Zero);
            ncnn_mat_substract_mean_normalize(inputMat, null, Normalize);
            extractor = ncnn_extractor_create(net);
            RequireSuccess(ncnn_extractor_input(extractor, "data", inputMat), "Input");
            RequireSuccess(ncnn_extractor_extract(extractor, "output", out outputMat), "Inference");
            int outWidth = ncnn_mat_get_w(outputMat);
            int outHeight = ncnn_mat_get_h(outputMat);
            if (outWidth != width * Factor || outHeight != height * Factor)
                throw new InvalidDataException("Unexpected ncnn output dimensions.");
            byte[] pixels = new byte[checked(outWidth * outHeight * 3)];
            ncnn_mat_substract_mean_normalize(outputMat, null, Denormalize);
            ncnn_mat_to_pixels(outputMat, pixels, RgbToBgr, outWidth * 3);
            return pixels;
        }
        finally
        {
            if (outputMat != IntPtr.Zero) ncnn_mat_destroy(outputMat);
            if (extractor != IntPtr.Zero) ncnn_extractor_destroy(extractor);
            if (inputMat != IntPtr.Zero) ncnn_mat_destroy(inputMat);
        }
    }

    static Bitmap RunPass(IntPtr net, Bitmap bitmap, int tile)
    {
        int width = bitmap.Width;
        int height = bitmap.Height;
        int outWidth = width * Factor;
        int outHeight = height * Factor;
        byte[] input = GetPixels(bitmap);
        byte[] result = new byte[checked(outWidth * outHeight * 3)];
        int tileCount = ((width + tile - 1) / tile) * ((height + tile - 1) / tile);
        int completed = 0;

        for (int y = 0; y < height; y += tile)
        {
            for (int x = 0; x < width; x += tile)
            {
                int contentWidth = Math.Min(tile, width - x);
                int contentHeight = Math.Min(tile, height - y);
                int left = Math.Max(0, x - Padding);
                int top = Math.Max(0, y - Padding);
                int paddedWidth = Math.Min(width, x + contentWidth + Padding) - left;
                int paddedHeight = Math.Min(height, y + contentHeight + Padding) - top;
                byte[] pixels = new byte[checked(paddedWidth * paddedHeight * 3)];
                for (int row = 0; row < paddedHeight; row++)
                    Buffer.BlockCopy(input, ((top + row) * width + left) * 3, pixels,
                        row * paddedWidth * 3, paddedWidth * 3);
                byte[] upscaled = RunTile(net, pixels, paddedWidth, paddedHeight);
                int cropLeft = (x - left) * Factor;
                int cropTop = (y - top) * Factor;
                for (int row = 0; row < contentHeight * Factor; row++)
                {
                    int source = ((cropTop + row) * paddedWidth * Factor + cropLeft) * 3;
                    int destination = ((y * Factor + row) * outWidth + x * Factor) * 3;
                    Buffer.BlockCopy(upscaled, source, result, destination, contentWidth * Factor * 3);
                }
                double percent = 100.0 * ++completed / tileCount;
                Console.Error.WriteLine(percent.ToString("F2", CultureInfo.InvariantCulture) + "%");
            }
        }
        return CreateBitmap(result, outWidth, outHeight);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct SystemInfo
    {
        public ushort Architecture;
        public ushort Reserved;
        public uint PageSize;
        public IntPtr MinimumAddress;
        public IntPtr MaximumAddress;
        public IntPtr ActiveProcessorMask;
        public uint NumberOfProcessors;
        public uint ProcessorType;
        public uint AllocationGranularity;
        public ushort ProcessorLevel;
        public ushort ProcessorRevision;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool IsWow64Process2(IntPtr process, out ushort processMachine, out ushort nativeMachine);
    [DllImport("kernel32.dll")]
    static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")]
    static extern void GetSystemInfo(out SystemInfo info);

    static string NativeArchitecture()
    {
        try
        {
            ushort processMachine;
            ushort nativeMachine;
            if (!IsWow64Process2(GetCurrentProcess(), out processMachine, out nativeMachine))
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            if (nativeMachine == 0xAA64) return "arm64";
            if (nativeMachine == 0x8664) return "x64";
        }
        catch (EntryPointNotFoundException)
        {
            SystemInfo info;
            GetSystemInfo(out info);
            if (info.Architecture == 12) return "arm64";
            if (info.Architecture == 9) return "x64";
        }
        throw new PlatformNotSupportedException("The CPU engine requires a 64-bit ARM or x64 CLR.");
    }

    static bool HasTransparency(Bitmap image)
    {
        var contents = image.LockBits(new Rectangle(0, 0, image.Width, image.Height),
            ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try
        {
            var row = new byte[image.Width * 4];
            for (int y = 0; y < image.Height; y++)
            {
                Marshal.Copy(IntPtr.Add(contents.Scan0, y * contents.Stride), row, 0, row.Length);
                for (int x = 3; x < row.Length; x += 4)
                    if (row[x] != 255) return true;
            }
            return false;
        }
        finally { image.UnlockBits(contents); }
    }

    static void ReplaceColors(Bitmap alpha, Bitmap colors)
    {
        var bounds = new Rectangle(0, 0, alpha.Width, alpha.Height);
        var alphaData = alpha.LockBits(bounds, ImageLockMode.ReadWrite, PixelFormat.Format32bppArgb);
        try
        {
            var colorData = colors.LockBits(bounds, ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
            try
            {
                var rgba = new byte[alpha.Width * 4];
                var rgb = new byte[alpha.Width * 3];
                for (int y = 0; y < alpha.Height; y++)
                {
                    IntPtr alphaRow = IntPtr.Add(alphaData.Scan0, y * alphaData.Stride);
                    Marshal.Copy(alphaRow, rgba, 0, rgba.Length);
                    Marshal.Copy(IntPtr.Add(colorData.Scan0, y * colorData.Stride), rgb, 0, rgb.Length);
                    for (int x = 0; x < alpha.Width; x++)
                    {
                        int from = x * 3;
                        int to = x * 4;
                        rgba[to] = rgb[from];
                        rgba[to + 1] = rgb[from + 1];
                        rgba[to + 2] = rgb[from + 2];
                    }
                    Marshal.Copy(rgba, 0, alphaRow, rgba.Length);
                }
            }
            finally { colors.UnlockBits(colorData); }
        }
        finally { alpha.UnlockBits(alphaData); }
    }

    static int ReadOption(string[] arguments, int index, int fallback, int lower, int upper)
    {
        if (arguments.Length <= index) return fallback;
        int option;
        if (!int.TryParse(arguments[index], NumberStyles.None, CultureInfo.InvariantCulture, out option) ||
            option < lower || option > upper)
            throw new ArgumentException("Numeric option outside valid range: " + arguments[index]);
        return option;
    }

    static int Main(string[] arguments)
    {
        try
        {
            if (arguments.Length == 1 && arguments[0] == "--native-arch")
            {
                Console.WriteLine(NativeArchitecture());
                return 0;
            }
            if (arguments.Length == 1 && arguments[0] == "--version")
            {
                Console.WriteLine("ncnn 20261020 CPU (" + Architecture + ")");
                return 0;
            }
            if (arguments.Length < 4 || arguments.Length > 6)
                throw new ArgumentException("Usage: ncnn-cpu INPUT OUTPUT MODELS_DIR MODEL_NAME [THREADS] [TILE]");
            string name = arguments[3];
            if (name != "realesrgan-x4plus" && name != "realesrgan-x4plus-anime")
                throw new ArgumentException("Unsupported model name: " + name);
            string model = Path.GetFullPath(Path.Combine(arguments[2], name));
            int threads = ReadOption(arguments, 4, Math.Min(8, Environment.ProcessorCount), 1, 32);
            int tile = ReadOption(arguments, 5, 128, 32, 256);
            string library = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, Architecture, "bin", Ncnn);
            // Keep all native library resolution adjacent to the architecture-specific ncnn DLL.
            const uint loadWithAlteredSearchPath = 8;
            if (LoadLibraryEx(library, IntPtr.Zero, loadWithAlteredSearchPath) == IntPtr.Zero)
            {
                int code = Marshal.GetLastWin32Error();
                throw new System.ComponentModel.Win32Exception(code,
                    "Could not load " + library + " (Windows error " + code + ").");
            }
            IntPtr net = ncnn_net_create();
            if (net == IntPtr.Zero) throw new InvalidOperationException("Could not create ncnn net.");
            try
            {
                IntPtr options = ncnn_net_get_option(net);
                ncnn_option_set_use_vulkan_compute(options, 0);
                ncnn_option_set_num_threads(options, threads);
                RequireSuccess(ncnn_net_load_param_w(net, model + ".param"), "Load .param");
                RequireSuccess(ncnn_net_load_model_w(net, model + ".bin"), "Load .bin");
                string result = Path.GetFullPath(arguments[1]);
                using (var input = Image.FromFile(Path.GetFullPath(arguments[0])))
                using (var rgb = Draw(input, input.Width, input.Height, PixelFormat.Format24bppRgb))
                using (var upscaled = RunPass(net, rgb, tile))
                using (var argb = Draw(input, input.Width, input.Height, PixelFormat.Format32bppArgb))
                {
                    if (HasTransparency(argb))
                    {
                        using (var alpha = Draw(argb, upscaled.Width, upscaled.Height, PixelFormat.Format32bppArgb))
                        {
                            ReplaceColors(alpha, upscaled);
                            alpha.Save(result, ImageFormat.Png);
                        }
                    }
                    else upscaled.Save(result, ImageFormat.Png);
                }
            }
            finally { ncnn_net_destroy(net); }
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error.Message);
            return 1;
        }
    }
}
