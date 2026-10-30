using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Storage.Streams;
namespace HOS;

public sealed class ChessUpDecoder
{
    readonly List<byte> pending = [];
    public record Event(string Kind, byte[]? Data = null, string? Message = null);
    public List<Event> Receive(byte[] bytes)
    {
        var events = new List<Event>(); if (bytes.Length == 0) return events; if (bytes.Length > 4096) { pending.Clear(); return [new("invalid", Message: "ChessUp notification exceeds limit.")]; }
        pending.AddRange(bytes); int offset = 0;
        while (offset < pending.Count)
        {
            byte header = pending[offset]; int len = header switch { 0x67 => 73, 0xa3 => 6, 0x97 or 0x33 or 0xb0 => 2, 0xb8 => 3, 0xb2 => 17, 0xfd => 10, 0x22 or 0x23 or 0x24 or 0xb1 or 0xbb => 1, _ => 0 };
            if (header == 0xbd) { events.Add(new("request")); pending.Clear(); return events; }
            if (len == 0) { events.Add(new("invalid", Message: $"Unknown ChessUp message 0x{header:X2}.")); pending.Clear(); return events; }
            if (pending.Count - offset < len) break; var f = pending.GetRange(offset, len).ToArray();
            bool invalid = false;
            if (header == 0x67) { byte[] board = new byte[64]; for (int i = 0; i < 64; i++) { int c = f[i + 1] switch { 0x40 => 0, 0 => 6, 1 => 3, 2 => 4, 3 => 5, 4 => 2, 5 => 1, 8 => 12, 9 => 9, 10 => 10, 11 => 11, 12 => 8, 13 => 7, _ => -1 }; if (c < 0) { invalid = true; break; } board[i] = (byte)c; } if (f.Skip(65).Take(5).Any(c => c > 1)) invalid = true; if (!invalid) events.Add(new("position", board)); }
            else if (header == 0xa3) { if (f[1] != 0x35 || f.Skip(2).Any(x => x >= 8)) invalid = true; else { events.Add(new("ack", [0x21])); events.Add(new("request")); } }
            else if (header == 0x97) { if (f[1] < 1 || f[1] > 4) invalid = true; else { events.Add(new("ack", [0x23])); events.Add(new("request")); } }
            else if (header == 0xb0) { if (f[1] > 1) invalid = true; else if (f[1] == 1) events.Add(new("request")); }
            else if (header == 0xb1) events.Add(new("request"));
            else if (header == 0xfd && f[1] != 0xfd) invalid = true;
            if (invalid) { events.Add(new("invalid", Message: "Invalid ChessUp frame.")); pending.Clear(); return events; }
            offset += len;
        }
        if (offset > 0) pending.RemoveRange(0, offset); return events;
    }
}
public sealed class ChessUpBoard : IBoard
{
    public event Action<byte[]>? PositionReceived;
    public event Action<string, bool>? Status;
    public bool HasLeds => false;
    public static readonly Guid Service = new("6E400001-B5A3-F393-E0A9-E50E24DCCA9E");
    static readonly Guid WriteId = new("6E400002-B5A3-F393-E0A9-E50E24DCCA9E"), NotifyId = new("6E400003-B5A3-F393-E0A9-E50E24DCCA9E");
    readonly SemaphoreSlim writing = new(1, 1);
    BluetoothLEDevice? device; GattDeviceService? service; GattCharacteristic? writer, notify;
    CancellationToken liveToken; ChessUpDecoder decoder = new(); DateTime lastPosition; bool ready;
    public Task LedAsync(int? square, CancellationToken token = default) => Task.CompletedTask;
    async Task Write(byte[] bytes) { await writing.WaitAsync(liveToken); try { if (writer == null) return; using var data = new DataWriter(); data.WriteBytes(bytes); var option = writer.CharacteristicProperties.HasFlag(GattCharacteristicProperties.Write) ? GattWriteOption.WriteWithResponse : GattWriteOption.WriteWithoutResponse; var status = await writer.WriteValueAsync(data.DetachBuffer(), option).AsTask(liveToken); if (status != GattCommunicationStatus.Success) throw new IOException("ChessUp write failed: " + status); } finally { writing.Release(); } }
    async void Notification(GattCharacteristic sender, GattValueChangedEventArgs args)
    {
        if (sender != notify) return; try
        {
            using var reader = DataReader.FromBuffer(args.CharacteristicValue); byte[] b = new byte[reader.UnconsumedBufferLength]; reader.ReadBytes(b); List<ChessUpDecoder.Event> events; lock (decoder) events = decoder.Receive(b);
            foreach (var e in events) { if (liveToken.IsCancellationRequested) return; if (e.Kind == "position") { lastPosition = DateTime.UtcNow; if (!ready) { ready = true; Status?.Invoke("ChessUp Bluetooth connected", true); } PositionReceived?.Invoke(e.Data!); } else if (e.Kind == "ack") await Write(e.Data!); else if (e.Kind == "request") await Write([0x67, 0]); else { ready = false; Status?.Invoke(e.Message ?? "Invalid ChessUp input", false); } }
        }
        catch (OperationCanceledException) { }
        catch (Exception e) { ready = false; Status?.Invoke(e.Message, false); }
    }
    public async Task RunAsync(CancellationToken token)
    {
        liveToken = token;
        while (!token.IsCancellationRequested)
        {
            try
            {
                Status?.Invoke("Scanning for ChessUp Bluetooth…", false); var addresses = new HashSet<ulong>(); var watcher = new BluetoothLEAdvertisementWatcher { ScanningMode = BluetoothLEScanningMode.Active };
                watcher.Received += (s, e) => { if (e.Advertisement.LocalName.Contains("chessup", StringComparison.OrdinalIgnoreCase) || e.Advertisement.ServiceUuids.Contains(Service)) lock (addresses) addresses.Add(e.BluetoothAddress); };
                watcher.Start(); try { await Task.Delay(6000, token); } finally { watcher.Stop(); }
                ulong address; lock (addresses) { if (addresses.Count != 1) throw new IOException(addresses.Count == 0 ? "No ChessUp found. Turn on the board and close other apps using it." : "Several ChessUp boards found. Turn off the others."); address = addresses.Single(); }
                device = await BluetoothLEDevice.FromBluetoothAddressAsync(address).AsTask(token) ?? throw new IOException("Windows could not connect to ChessUp.");
                var services = await device.GetGattServicesForUuidAsync(Service, BluetoothCacheMode.Uncached).AsTask(token); if (services.Status != GattCommunicationStatus.Success || services.Services.Count != 1) throw new IOException("ChessUp UART service is unavailable."); service = services.Services[0];
                var characteristics = await service.GetCharacteristicsAsync(BluetoothCacheMode.Uncached).AsTask(token); if (characteristics.Status != GattCommunicationStatus.Success) throw new IOException("ChessUp characteristics are unavailable.");
                writer = characteristics.Characteristics.SingleOrDefault(c => c.Uuid == WriteId); notify = characteristics.Characteristics.SingleOrDefault(c => c.Uuid == NotifyId); if (writer == null || notify == null || !notify.CharacteristicProperties.HasFlag(GattCharacteristicProperties.Notify)) throw new IOException("Unsupported ChessUp firmware.");
                decoder = new(); ready = false; lastPosition = DateTime.UtcNow; notify.ValueChanged += Notification;
                var subscribed = await notify.WriteClientCharacteristicConfigurationDescriptorAsync(GattClientCharacteristicConfigurationDescriptorValue.Notify).AsTask(token); if (subscribed != GattCommunicationStatus.Success) throw new IOException("Could not subscribe to ChessUp positions.");
                Status?.Invoke("ChessUp: waiting for game position…", false);
                while (!token.IsCancellationRequested) { await Write([0x67, 0]); await Task.Delay(1000, token); if (DateTime.UtcNow - lastPosition > TimeSpan.FromSeconds(12)) throw new IOException("ChessUp stopped reporting positions. Start a local game on the board, then reconnect."); }
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { break; }
            catch (Exception e) { Status?.Invoke(e.Message, false); }
            finally { Cleanup(); }
            try { await Task.Delay(3000, token); } catch (OperationCanceledException) { break; }
        }
    }
    void Cleanup() { if (notify != null) notify.ValueChanged -= Notification; notify = null; writer = null; service?.Dispose(); service = null; device?.Dispose(); device = null; ready = false; }
    public ValueTask DisposeAsync() { Cleanup(); return ValueTask.CompletedTask; }
}

