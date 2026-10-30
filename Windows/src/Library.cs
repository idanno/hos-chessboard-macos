using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Diagnostics;
namespace HOS;

public sealed record LibraryEntry(string Id, string Pgn, string White, string Black, string Event, string Date, string Result, int Plies, string Source, string? ImportId)
{
    public string Title => $"{White} — {Black} · {Event} · {Date}  {Result}";
    public override string ToString() => Title;
}
public sealed record CloudGame(string Fingerprint, string Pgn, string Source, string? ImportID = null);
public sealed record CloudImport(string Id, string Name, string OriginalPGN);
public sealed class CloudSnapshot
{
    public int Version { get; set; } = 1;
    public List<CloudGame> Games { get; set; } = [];
    public List<CloudImport> Imports { get; set; } = [];
    public const int Limit = 50 * 1024 * 1024;
    public static readonly JsonSerializerOptions Options = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, PropertyNameCaseInsensitive = true };
    public void Validate()
    {
        if (Version != 1 || Games.Count > Limit / 128 || Imports.Count > Limit / 128) throw new FormatException("Unsupported or oversized cloud library.");
        if (JsonSerializer.SerializeToUtf8Bytes(this, Options).Length > Limit) throw new FormatException("Cloud library exceeds 50 MB.");
        var ii = new HashSet<string>(); var gg = new HashSet<string>(); foreach (var i in Imports) { if (!ii.Add(i.Id) || i.Id != Library.Hash(i.OriginalPGN)) throw new FormatException("Import integrity check failed."); Game.Parse(i.OriginalPGN); }
        foreach (var g in Games) { if (!gg.Add(g.Fingerprint) || g.Fingerprint != Library.Hash(g.Pgn) || (g.ImportID != null && !ii.Contains(g.ImportID))) throw new FormatException("Game integrity check failed."); var parsed = Game.Parse(g.Pgn); if (parsed.Count != 1 || parsed[0].Pgn != g.Pgn) throw new FormatException("Cloud game is not canonical PGN."); }
    }
    public CloudSnapshot Merge(CloudSnapshot other)
    {
        Validate(); other.Validate(); var imports = Imports.ToDictionary(x => x.Id); var games = Games.ToDictionary(x => x.Fingerprint);
        foreach (var i in other.Imports) { if (imports.TryGetValue(i.Id, out var old) && old.OriginalPGN != i.OriginalPGN) throw new FormatException("Conflicting original import."); if (old == null || string.CompareOrdinal(i.Name, old.Name) < 0) imports[i.Id] = i; }
        foreach (var g in other.Games) { if (games.TryGetValue(g.Fingerprint, out var old) && old.Pgn != g.Pgn) throw new FormatException("Conflicting game."); if (old == null || string.CompareOrdinal(g.Source, old.Source) < 0 || (g.Source == old.Source && g.ImportID != null && (old.ImportID == null || string.CompareOrdinal(g.ImportID, old.ImportID) < 0))) games[g.Fingerprint] = g; }
        var result = new CloudSnapshot { Games = games.Values.OrderBy(x => x.Fingerprint, StringComparer.Ordinal).ToList(), Imports = imports.Values.OrderBy(x => x.Id, StringComparer.Ordinal).ToList() }; result.Validate(); return result;
    }
}
public sealed class Library : IDisposable
{
    IntPtr db; readonly object gate = new();
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)] string filename, out IntPtr db, int flags, IntPtr vfs);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr db);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_prepare_v2(IntPtr db, [MarshalAs(UnmanagedType.LPUTF8Str)] string sql, int n, out IntPtr statement, IntPtr tail);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_step(IntPtr statement);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_finalize(IntPtr statement);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_bind_text(IntPtr statement, int index, byte[] text, int count, IntPtr free);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern IntPtr sqlite3_column_text(IntPtr statement, int index);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_column_bytes(IntPtr statement, int index);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern IntPtr sqlite3_errmsg(IntPtr db);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_changes(IntPtr db);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_busy_timeout(IntPtr db, int ms);
    public Library(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!); if (sqlite3_open_v2(path, out db, 2 | 4 | 0x10000, IntPtr.Zero) != 0) throw Failure(); sqlite3_busy_timeout(db, 3000);
        Exec("PRAGMA foreign_keys=ON"); Exec("PRAGMA journal_mode=WAL"); if (int.Parse(Query("PRAGMA user_version", 1)[0][0]) > 1) throw new IOException("Library requires a newer HOS Board.");
        Exec("CREATE TABLE IF NOT EXISTS imports(id TEXT PRIMARY KEY,name TEXT NOT NULL,original_pgn TEXT NOT NULL)");
        Exec("CREATE TABLE IF NOT EXISTS games(id TEXT PRIMARY KEY,fingerprint TEXT UNIQUE NOT NULL,pgn TEXT NOT NULL,white TEXT NOT NULL,black TEXT NOT NULL,event TEXT NOT NULL,game_date TEXT NOT NULL,result TEXT NOT NULL,plies INTEGER NOT NULL,source TEXT NOT NULL,import_id TEXT REFERENCES imports(id),added REAL NOT NULL)");
        Exec("CREATE TABLE IF NOT EXISTS migrations(path TEXT PRIMARY KEY,digest TEXT NOT NULL)"); Exec("PRAGMA user_version=1");
    }
    Exception Failure() => new IOException(Marshal.PtrToStringUTF8(sqlite3_errmsg(db)) ?? "SQLite failure.");
    IntPtr Prepare(string sql, string?[] values) { if (sqlite3_prepare_v2(db, sql, -1, out var st, IntPtr.Zero) != 0) throw Failure(); try { for (int i = 0; i < values.Length; i++) if (values[i] != null) { byte[] utf = Encoding.UTF8.GetBytes(values[i]!); if (sqlite3_bind_text(st, i + 1, utf, utf.Length, new IntPtr(-1)) != 0) throw Failure(); } return st; } catch { sqlite3_finalize(st); throw; } }
    void Exec(string sql, params string?[] values) { var st = Prepare(sql, values); try { int rc; do { rc = sqlite3_step(st); } while (rc == 100); if (rc != 101) throw Failure(); } finally { sqlite3_finalize(st); } }
    List<string[]> Query(string sql, int columns, params string?[] values) { var result = new List<string[]>(); var st = Prepare(sql, values); try { int rc; while ((rc = sqlite3_step(st)) == 100) { var row = new string[columns]; for (int i = 0; i < columns; i++) { var p = sqlite3_column_text(st, i); int n = sqlite3_column_bytes(st, i); row[i] = p == IntPtr.Zero ? "" : Marshal.PtrToStringUTF8(p, n)!; } result.Add(row); } if (rc != 101) throw Failure(); } finally { sqlite3_finalize(st); } return result; }
    public static string Hash(string s) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(s)));
    public List<LibraryEntry> Entries() { lock (gate) return Query("SELECT id,pgn,white,black,event,game_date,result,plies,source,import_id FROM games ORDER BY added DESC,rowid DESC", 10).Select(r => new LibraryEntry(r[0], r[1], r[2], r[3], r[4], r[5], r[6], int.Parse(r[7]), r[8], r[9].Length == 0 ? null : r[9])).ToList(); }
    int Insert(Game g, string pgn, string source, string? importId) { Exec("INSERT OR IGNORE INTO games VALUES(?,?,?,?,?,?,?,?,?,?,?,?)", Guid.NewGuid().ToString(), Hash(pgn), pgn, g.Tags.GetValueOrDefault("White", "?"), g.Tags.GetValueOrDefault("Black", "?"), g.Tags.GetValueOrDefault("Event", "?"), g.Tags.GetValueOrDefault("Date", "????.??.??"), g.Result, g.Moves.Count.ToString(), source, importId, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds().ToString()); return sqlite3_changes(db); }
    void Transaction(Action body) { Exec("BEGIN IMMEDIATE"); try { body(); Exec("COMMIT"); } catch { Exec("ROLLBACK"); throw; } }
    public int Add(string pgn, string source) { var games = Game.Parse(pgn); int added = 0; lock (gate) Transaction(() => { string id = Hash(pgn); Exec("INSERT OR IGNORE INTO imports VALUES(?,?,?)", id, source, pgn); foreach (var game in games) added += Insert(game, game.Pgn, source, id); }); return added; }
    public void Update(string id, Game game) { string pgn = game.Pgn; Game.Parse(pgn); lock (gate) Transaction(() => { Exec("UPDATE games SET fingerprint=?,pgn=?,white=?,black=?,event=?,game_date=?,result=?,plies=? WHERE id=?", Hash(pgn), pgn, game.Tags.GetValueOrDefault("White", "?"), game.Tags.GetValueOrDefault("Black", "?"), game.Tags.GetValueOrDefault("Event", "?"), game.Tags.GetValueOrDefault("Date", "?"), game.Result, game.Moves.Count.ToString(), id); }); }
    public string Original(string id) { lock (gate) { var rows = Query("SELECT original_pgn FROM imports WHERE id=?", 1, id); if (rows.Count == 0) throw new IOException("Original import is unavailable."); return rows[0][0]; } }
    public CloudSnapshot Snapshot() { lock (gate) return new() { Games = Query("SELECT fingerprint,pgn,source,import_id FROM games", 4).Select(r => new CloudGame(r[0], r[1], r[2], r[3].Length == 0 ? null : r[3])).ToList(), Imports = Query("SELECT id,name,original_pgn FROM imports", 3).Select(r => new CloudImport(r[0], r[1], r[2])).ToList() }; }
    public int Merge(CloudSnapshot snapshot) { snapshot.Validate(); int added = 0; lock (gate) Transaction(() => { foreach (var i in snapshot.Imports) Exec("INSERT OR IGNORE INTO imports VALUES(?,?,?)", i.Id, i.Name, i.OriginalPGN); foreach (var g in snapshot.Games) added += Insert(Game.Parse(g.Pgn)[0], g.Pgn, g.Source, g.ImportID); }); return added; }
    public void ImportArchives(string folder) { if (!Directory.Exists(folder)) return; foreach (var file in Directory.EnumerateFiles(folder, "*.pgn")) { string text = File.ReadAllText(file); var digest = Hash(text); lock (gate) { var rows = Query("SELECT digest FROM migrations WHERE path=?", 1, file); if (rows.Count > 0 && rows[0][0] == digest) continue; Add(text, Path.GetFileName(file)); Exec("INSERT OR REPLACE INTO migrations VALUES(?,?)", file, digest); } } }
    public void Dispose() { lock (gate) { if (db != IntPtr.Zero) sqlite3_close(db); db = IntPtr.Zero; } }
}
public static class Importer
{
    public static async Task<string> Read(string path, CancellationToken token = default)
    {
        string ext = Path.GetExtension(path).ToLowerInvariant(); if (ext == ".pgn") { byte[] data = await File.ReadAllBytesAsync(path, token); if (data.Length > 32 * 1024 * 1024) throw new IOException("PGN limit is 32 MB."); try { return new UTF8Encoding(false, true).GetString(data); } catch (DecoderFallbackException) { Encoding.RegisterProvider(CodePagesEncodingProvider.Instance); return Encoding.GetEncoding(1252).GetString(data); } }
        if (ext != ".cbh") throw new IOException("Import PGN or classic CBH. Export other ChessBase formats to PGN first.");
        string temp = Path.Combine(Path.GetTempPath(), "HOS-CBH-" + Guid.NewGuid().ToString("N")); Directory.CreateDirectory(temp);
        try
        {
            long size = 0; foreach (string suffix in new[] { ".cbh", ".cbp", ".cbt", ".cbc", ".cbs", ".cbg", ".cba" }) { string source = Path.ChangeExtension(path, suffix); if (!File.Exists(source)) throw new IOException("Missing companion: " + Path.GetFileName(source)); size += new FileInfo(source).Length; if (size > 256 * 1024 * 1024) throw new IOException("CBH limit is 256 MB."); File.Copy(source, Path.Combine(temp, "database" + suffix)); }
            string exe = Path.Combine(AppContext.BaseDirectory, "cbh-reader.exe"); if (!File.Exists(exe)) throw new IOException("The CBH reader is missing from this installation.");
            var info = new ProcessStartInfo(exe) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardError = true, RedirectStandardOutput = true, WorkingDirectory = temp }; info.ArgumentList.Add("database.cbh"); info.ArgumentList.Add("games.json");
            using var p = Process.Start(info) ?? throw new IOException("Cannot start CBH reader."); using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token); timeout.CancelAfter(TimeSpan.FromMinutes(2)); var errors = p.StandardError.ReadToEndAsync(token); var discardedOutput = p.StandardOutput.ReadToEndAsync(token);
            try { await p.WaitForExitAsync(timeout.Token); } catch { try { p.Kill(true); } catch { } throw; }
            if (p.ExitCode != 0) throw new IOException(await errors);
            using var doc = JsonDocument.Parse(await File.ReadAllBytesAsync(Path.Combine(temp, "games.json"), token)); var output = new StringBuilder();
            foreach (var item in doc.RootElement.EnumerateArray()) { var tags = item.GetProperty("tags").Deserialize<Dictionary<string, string>>()!; string fen = item.GetProperty("fen").GetString()!; var g = new Game { Tags = tags, States = [string.IsNullOrWhiteSpace(fen) ? Position.Initial : Position.Parse(fen)] }; if (!g.States[0].Consistent) throw new FormatException("Invalid CBH starting position."); foreach (var uci in item.GetProperty("moves").EnumerateArray()) { var s = g.States[^1]; var m = s.ParseMove(uci.GetString()!, true); g.Add(m, s.Apply(m), s.San(m)); } output.Append(g.Pgn).Append('\n'); }
            string text = output.ToString(); Game.Parse(text); return text;
        }
        finally { Directory.Delete(temp, true); }
    }
}


