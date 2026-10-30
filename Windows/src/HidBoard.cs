using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using System.Text.Json;
namespace HOS;

public interface IBoard : IAsyncDisposable
{
    event Action<byte[]>? PositionReceived;
    event Action<string, bool>? Status;
    bool HasLeds { get; }
    Task RunAsync(CancellationToken token);
    Task LedAsync(int? square, CancellationToken token = default);
}
public sealed class HidBoard : IBoard
{
    public event Action<byte[]>? PositionReceived;
    public event Action<string, bool>? Status;
    public bool HasLeds => true;
    SafeFileHandle? handle; FileStream? io; readonly SemaphoreSlim writes = new(1, 1);
    DateTime lastWrite = DateTime.MinValue;
    public record Device(string Path, ushort UsagePage, ushort Usage, ushort InputBytes, ushort OutputBytes);
    [StructLayout(LayoutKind.Sequential)] struct InterfaceData { public int Size; public Guid Class; public int Flags; public IntPtr Reserved; }
    [StructLayout(LayoutKind.Sequential)] struct Attributes { public int Size; public ushort Vendor, Product, Version; }
    [StructLayout(LayoutKind.Sequential)]
    struct Caps
    {
        public ushort Usage, UsagePage, InputBytes, OutputBytes, FeatureBytes;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 17)] public ushort[] Reserved;
        public ushort LinkCollectionNodes, InputButtons, InputValues, InputData, OutputButtons, OutputValues, OutputData, FeatureButtons, FeatureValues, FeatureData;
    }
    [DllImport("hid.dll")] static extern void HidD_GetHidGuid(out Guid guid);
    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr SetupDiGetClassDevs(ref Guid guid, IntPtr enumerator, IntPtr window, uint flags);
    [DllImport("setupapi.dll", SetLastError = true)] static extern bool SetupDiEnumDeviceInterfaces(IntPtr set, IntPtr info, ref Guid guid, uint index, ref InterfaceData data);
    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool SetupDiGetDeviceInterfaceDetail(IntPtr set, ref InterfaceData data, IntPtr detail, uint size, out uint required, IntPtr deviceInfo);
    [DllImport("setupapi.dll")] static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("hid.dll", SetLastError = true)] static extern bool HidD_GetAttributes(SafeFileHandle handle, ref Attributes attributes);
    [DllImport("hid.dll", SetLastError = true)] static extern bool HidD_GetPreparsedData(SafeFileHandle handle, out IntPtr data);
    [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr data);
    [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr data, out Caps caps);
    [DllImport("hid.dll", SetLastError = true)] static extern bool HidD_SetOutputReport(SafeFileHandle handle, byte[] report, int length);
    public static List<Device> Enumerate()
    {
        var found = new List<Device>(); HidD_GetHidGuid(out var guid); var set = SetupDiGetClassDevs(ref guid, IntPtr.Zero, IntPtr.Zero, 0x12);
        if (set == new IntPtr(-1)) throw new Win32Exception(); try
        {
            for (uint i = 0; ; i++)
            {
                var data = new InterfaceData { Size = Marshal.SizeOf<InterfaceData>() }; if (!SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, ref guid, i, ref data)) break;
                SetupDiGetDeviceInterfaceDetail(set, ref data, IntPtr.Zero, 0, out uint size, IntPtr.Zero); if (size < 8) continue;
                var buf = Marshal.AllocHGlobal((int)size); try
                {
                    Marshal.WriteInt32(buf, IntPtr.Size == 8 ? 8 : 6); if (!SetupDiGetDeviceInterfaceDetail(set, ref data, buf, size, out _, IntPtr.Zero)) continue; string? path = Marshal.PtrToStringUni(buf + 4); if (path == null || !path.Contains("vid_0925&pid_1010", StringComparison.OrdinalIgnoreCase)) continue;
                    using var file = CreateFile(path, 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero); if (file.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "Windows denied access to the HOS USB board. Close other board apps and reconnect."); var attrs = new Attributes { Size = Marshal.SizeOf<Attributes>() }; if (!HidD_GetAttributes(file, ref attrs) || attrs.Vendor != 0x0925 || attrs.Product != 0x1010) continue;
                    if (HidD_GetPreparsedData(file, out var prep)) try { if (HidP_GetCaps(prep, out var caps) >= 0 && caps.UsagePage == 0xff00 && caps.Usage == 0xff01) found.Add(new(path, caps.UsagePage, caps.Usage, caps.InputBytes, caps.OutputBytes)); } finally { HidD_FreePreparsedData(prep); }
                }
                finally { Marshal.FreeHGlobal(buf); }
            }
        }
        finally { SetupDiDestroyDeviceInfoList(set); }
        return found;
    }
    public async Task RunAsync(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            try
            {
                var devices = Enumerate(); if (devices.Count != 1) { Status?.Invoke(devices.Count == 0 ? "HOS USB: waiting for board." : "Connect only one HOS board.", false); await Task.Delay(1500, token); continue; }
                var d = devices[0]; if (d.InputBytes != 33 || d.OutputBytes != 2) throw new IOException($"Unexpected HOS report sizes: {d.InputBytes}/{d.OutputBytes}.");
                using var file = CreateFile(d.Path, 0xc0000000, 3, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
                if (file.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "Cannot open HOS board. Close other chessboard apps, then reconnect.");
                handle = file; using var stream = new FileStream(file, FileAccess.ReadWrite, 1, true); io = stream; bool ready = false; var buffer = new byte[d.InputBytes];
                Status?.Invoke("HOS USB: waiting for position…", false);
                while (!token.IsCancellationRequested)
                {
                    int n = await stream.ReadAsync(buffer, token); if (n == 0) throw new IOException("HOS board disconnected.");
                    if (n == 33 && buffer[0] == 0) { var board = Position.DecodeHid(buffer[1..]); if (board != null) { if (!ready) { ready = true; Status?.Invoke("HOS USB connected", true); } PositionReceived?.Invoke(board); } else if (buffer[1] != 255) { ready = false; Status?.Invoke("HOS returned an invalid position; waiting for a complete reading.", false); } }
                }
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { break; }
            catch (Exception e) { Status?.Invoke(e.Message, false); try { await Task.Delay(1500, token); } catch (OperationCanceledException) { break; } }
            finally { io = null; handle = null; }
        }
    }
    public async Task LedAsync(int? square, CancellationToken token = default)
    {
        if (square is < 0 or > 63) throw new ArgumentOutOfRangeException(nameof(square));
        await writes.WaitAsync(token); try { var h = handle; if (h == null || h.IsInvalid || h.IsClosed) return; var delay = TimeSpan.FromMilliseconds(60) - (DateTime.UtcNow - lastWrite); if (delay > TimeSpan.Zero) await Task.Delay(delay, token); var stream = io; if (stream == null) return; await stream.WriteAsync(new byte[] { 0, (byte)(square.HasValue ? 100 + square.Value : 186) }, token); await stream.FlushAsync(token); lastWrite = DateTime.UtcNow; } finally { writes.Release(); }
    }
    public async ValueTask DisposeAsync() { try { await LedAsync(null); } catch { } handle?.Dispose(); handle = null; }
    public static async Task Probe(string output)
    {
        var devices = Enumerate(); var frames = new List<object>(); var status = new List<string>(); using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(8));
        var board = new HidBoard(); board.Status += (s, c) => status.Add(s); board.PositionReceived += b => { if (frames.Count < 5) frames.Add(new { placement = new Position(b).Placement, codes = b.Select(x => (int)x).ToArray() }); };
        await board.RunAsync(stop.Token); // Read-only probe: no LED or other output.
        File.WriteAllText(output, JsonSerializer.Serialize(new { architecture = RuntimeInformation.ProcessArchitecture.ToString(), devices, status, frames }, new JsonSerializerOptions { WriteIndented = true }));
    }
}





