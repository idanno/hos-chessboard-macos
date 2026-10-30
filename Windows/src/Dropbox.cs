using System.ComponentModel;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Diagnostics;
namespace HOS;

public sealed class Dropbox
{
    const string Repository = "/games-library-v1.json";
    readonly string credentialPath = Path.Combine(Files.DataDirectory, "dropbox.dat");
    static readonly HttpClient http = new(new HttpClientHandler { AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(120) };
    public bool Connected => File.Exists(credentialPath);
    public record Credentials(string AppKey, string RefreshToken);
    string? verifier, appKey; DateTime authExpires;
    public string Begin(string key)
    {
        if (string.IsNullOrWhiteSpace(key) || !key.All(char.IsAsciiLetterOrDigit)) throw new FormatException("Enter the Dropbox app key from your app-folder application.");
        appKey = key; verifier = Base64Url(RandomNumberGenerator.GetBytes(32)); authExpires = DateTime.UtcNow.AddMinutes(10);
        string challenge = Base64Url(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));
        return "https://www.dropbox.com/oauth2/authorize?client_id=" + Uri.EscapeDataString(key) + "&response_type=code&token_access_type=offline&scope=files.content.read%20files.content.write&code_challenge_method=S256&code_challenge=" + challenge;
    }
    static string Base64Url(byte[] data) => Convert.ToBase64String(data).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    public async Task Complete(string code)
    {
        if (verifier == null || appKey == null || DateTime.UtcNow > authExpires) throw new InvalidOperationException("Start Connect again; the authorization request expired.");
        using var response = await http.PostAsync("https://api.dropboxapi.com/oauth2/token", new FormUrlEncodedContent(new Dictionary<string, string> { { "grant_type", "authorization_code" }, { "code", code.Trim() }, { "client_id", appKey }, { "code_verifier", verifier } }));
        var bytes = await ReadBounded(response, 256 * 1024); Check(response.StatusCode); using var doc = JsonDocument.Parse(bytes); string token = doc.RootElement.GetProperty("refresh_token").GetString() ?? throw new IOException("Dropbox did not supply offline access.");
        var creds = new Credentials(appKey, token); Files.Atomic(credentialPath, Convert.ToBase64String(Protect(JsonSerializer.SerializeToUtf8Bytes(creds), true))); verifier = null; appKey = null;
    }
    public void Disconnect() { if (File.Exists(credentialPath)) File.Delete(credentialPath); verifier = null; appKey = null; }
    async Task<string> AccessToken()
    {
        if (!Connected) throw new IOException("Connect Dropbox first."); var creds = JsonSerializer.Deserialize<Credentials>(Protect(Convert.FromBase64String(File.ReadAllText(credentialPath)), false)) ?? throw new IOException("Invalid Dropbox credentials.");
        using var response = await http.PostAsync("https://api.dropboxapi.com/oauth2/token", new FormUrlEncodedContent(new Dictionary<string, string> { { "grant_type", "refresh_token" }, { "refresh_token", creds.RefreshToken }, { "client_id", creds.AppKey } }));
        var bytes = await ReadBounded(response, 256 * 1024); Check(response.StatusCode); using var doc = JsonDocument.Parse(bytes); return doc.RootElement.GetProperty("access_token").GetString() ?? throw new IOException("Missing Dropbox access token.");
    }
    static void Check(HttpStatusCode status) { int s = (int)status; if (s is >= 200 and < 300) return; throw new IOException(s switch { 401 => "Dropbox authorization expired. Disconnect and reconnect.", 403 => "Dropbox denied access. Check the app-folder permissions.", 429 => "Dropbox is busy. Try again later.", 409 => "Dropbox changed during the merge. Try again.", _ => $"Dropbox request failed (HTTP {s})." }); }
    static async Task<byte[]> ReadBounded(HttpResponseMessage response, int max)
    {
        if (response.Content.Headers.ContentLength > max) throw new IOException("Dropbox response exceeds its size limit."); await using var stream = await response.Content.ReadAsStreamAsync(); using var data = new MemoryStream(); byte[] b = new byte[65536]; int n; while ((n = await stream.ReadAsync(b)) > 0) { if (data.Length + n > max) throw new IOException("Dropbox response exceeds its size limit."); data.Write(b, 0, n); }
        return data.ToArray();
    }
    public static string ContentHash(byte[] bytes) { using var h = IncrementalHash.CreateHash(HashAlgorithmName.SHA256); const int block = 4 * 1024 * 1024; for (int i = 0; i < bytes.Length; i += block) h.AppendData(SHA256.HashData(bytes.AsSpan(i, Math.Min(block, bytes.Length - i)))); return Convert.ToHexStringLower(h.GetHashAndReset()); }
    static void Verify(JsonElement metadata, byte[] data)
    {
        if (metadata.GetProperty("size").GetInt64() != data.Length || metadata.GetProperty("content_hash").GetString() != ContentHash(data)) throw new IOException("Dropbox file integrity check failed.");
    }
    static HttpRequestMessage Request(string endpoint, string token, object args, byte[]? bytes = null)
    {
        var r = new HttpRequestMessage(HttpMethod.Post, "https://content.dropboxapi.com/2/files/" + endpoint); r.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token); r.Headers.Add("Dropbox-API-Arg", JsonSerializer.Serialize(args)); if (bytes != null) { r.Content = new ByteArrayContent(bytes); r.Content.Headers.ContentType = new MediaTypeHeaderValue("application/octet-stream"); }
        return r;
    }
    async Task<(CloudSnapshot snapshot, string? revision)> Download(string token)
    {
        using var request = Request("download", token, new { path = Repository }); using var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead); var bytes = await ReadBounded(response, CloudSnapshot.Limit);
        if (response.StatusCode == HttpStatusCode.Conflict) { using var err = JsonDocument.Parse(bytes); if (err.RootElement.TryGetProperty("error", out var e) && e.TryGetProperty(".tag", out var tag) && tag.GetString() == "path" && e.GetProperty("path").GetProperty(".tag").GetString() == "not_found") return (new(), null); }
        Check(response.StatusCode); if (!response.Headers.TryGetValues("Dropbox-API-Result", out var headers)) throw new IOException("Missing Dropbox metadata."); using var metadata = JsonDocument.Parse(headers.Single()); Verify(metadata.RootElement, bytes); string revision = metadata.RootElement.GetProperty("rev").GetString() ?? throw new IOException("Missing Dropbox revision."); if (revision.Length == 0 || !revision.All(char.IsAsciiHexDigit)) throw new IOException("Invalid Dropbox revision."); var snapshot = JsonSerializer.Deserialize<CloudSnapshot>(bytes, CloudSnapshot.Options) ?? throw new IOException("Invalid cloud library."); snapshot.Validate(); return (snapshot, revision);
    }
    public async Task<int> Merge(Library library)
    {
        string token = await AccessToken(); var accumulated = library.Snapshot(); accumulated.Validate();
        for (int attempt = 0; attempt < 3; attempt++)
        {
            var (remote, revision) = await Download(token); var local = library.Snapshot(); var merged = await Task.Run(() => accumulated.Merge(local).Merge(remote)); accumulated = merged; byte[] bytes = JsonSerializer.SerializeToUtf8Bytes(merged, CloudSnapshot.Options); if (bytes.Length > CloudSnapshot.Limit) throw new IOException("Cloud library exceeds 50 MB.");
            object mode = revision == null ? "add" : new Dictionary<string, string> { { ".tag", "update" }, { "update", revision } };
            using var request = Request("upload", token, new { path = Repository, mode, autorename = false, strict_conflict = true, mute = true, content_hash = ContentHash(bytes) }, bytes);
            using var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead); var data = await ReadBounded(response, 256 * 1024); if (response.StatusCode == HttpStatusCode.Conflict && attempt < 2) continue; Check(response.StatusCode); using var metadata = JsonDocument.Parse(data); Verify(metadata.RootElement, bytes); return await Task.Run(() => library.Merge(merged));
        }
        throw new IOException("Dropbox changed during merging. Try again.");
    }
    [StructLayout(LayoutKind.Sequential)] struct Blob { public int Size; public IntPtr Data; }
    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool CryptProtectData(ref Blob input, string? description, IntPtr entropy, IntPtr reserved, IntPtr prompt, uint flags, out Blob output);
    [DllImport("crypt32.dll", SetLastError = true)] static extern bool CryptUnprotectData(ref Blob input, IntPtr description, IntPtr entropy, IntPtr reserved, IntPtr prompt, uint flags, out Blob output);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr ptr);
    static byte[] Protect(byte[] data, bool protect)
    {
        var input = new Blob { Size = data.Length, Data = Marshal.AllocHGlobal(data.Length) }; Blob output = default; try { Marshal.Copy(data, 0, input.Data, data.Length); bool success = protect ? CryptProtectData(ref input, "HOS Board Dropbox", IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 1, out output) : CryptUnprotectData(ref input, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 1, out output); if (!success) throw new Win32Exception(Marshal.GetLastWin32Error()); byte[] result = new byte[output.Size]; Marshal.Copy(output.Data, result, 0, result.Length); return result; } finally { Marshal.FreeHGlobal(input.Data); if (output.Data != IntPtr.Zero) LocalFree(output.Data); }
    }
}


