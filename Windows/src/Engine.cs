using System.Diagnostics;
using System.IO;
using System.Globalization;
namespace HOS;

public sealed record EngineLine(int Rank, int Depth, string Score, string Notation, Move First) { public override string ToString() => $"{Score}   {Notation}   (depth {Depth})"; }
public sealed class Engine : IDisposable
{
    CancellationTokenSource? cancellation; int generation; string? key;
    public int Generation => generation;
    public event Action<int, string, List<EngineLine>>? Updated;
    public void Analyze(Position? position, string? positionCommand = null)
    {
        string? nextKey = position == null ? null : (positionCommand ?? position.Fen); if (nextKey == key) return; Stop(); key = nextKey; if (position == null) return; try { Position.Parse(position.Fen); if (!position.Consistent) throw new FormatException(); } catch { Updated?.Invoke(generation, "Engine unavailable for this recorded position.", []); return; }
        if (position.LegalMoves().Count == 0) { Updated?.Invoke(generation, position.InCheck ? "Checkmate." : "Stalemate.", []); return; }
        if (position.Insufficient) { Updated?.Invoke(generation, "Draw by insufficient material.", []); return; }
        cancellation = new(); int current = ++generation; _ = Search(position, current, cancellation.Token, positionCommand);
    }
    public void Stop() { key = null; generation++; cancellation?.Cancel(); cancellation?.Dispose(); cancellation = null; }
    async Task Search(Position state, int current, CancellationToken token, string? positionCommand)
    {
        Process? p = null;
        void Publish(string message, List<EngineLine> lines) { if (current == generation && !token.IsCancellationRequested) Updated?.Invoke(current, message, lines); }
        try
        {
            await Task.Delay(180, token); string exe = Path.Combine(AppContext.BaseDirectory, "stockfish.exe"); if (!File.Exists(exe)) throw new IOException("Stockfish is missing from this installation.");
            p = Process.Start(new ProcessStartInfo(exe) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, WorkingDirectory = AppContext.BaseDirectory }) ?? throw new IOException("Cannot start Stockfish.");
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token); timeout.CancelAfter(TimeSpan.FromSeconds(20)); var input = p.StandardInput; input.AutoFlush = true;
            _ = p.StandardError.ReadToEndAsync(token);
            async Task WaitFor(string word) { while (true) { var line = await p.StandardOutput.ReadLineAsync(timeout.Token); if (line == null) throw new IOException("Stockfish exited unexpectedly."); if (line == word) return; } }
            Publish("Starting Stockfish…", []); await input.WriteLineAsync("uci"); await WaitFor("uciok"); await input.WriteLineAsync("setoption name Threads value 2"); await input.WriteLineAsync("setoption name Hash value 64"); await input.WriteLineAsync("setoption name MultiPV value 2"); await input.WriteLineAsync("isready"); await WaitFor("readyok");
            await input.WriteLineAsync(positionCommand ?? ("position fen " + state.Fen)); await input.WriteLineAsync("go movetime 4000");
            var lines = new Dictionary<int, EngineLine>();
            while (true) { string? line = await p.StandardOutput.ReadLineAsync(timeout.Token); if (line == null) break; if (line.StartsWith("bestmove")) break; var parsed = Parse(line, state); if (parsed != null && (!lines.TryGetValue(parsed.Rank, out var old) || parsed.Depth >= old.Depth)) { lines[parsed.Rank] = parsed; Publish("Stockfish analysis", lines.OrderBy(x => x.Key).Select(x => x.Value).ToList()); } }
            await input.WriteLineAsync("quit"); await p.WaitForExitAsync(timeout.Token); Publish("Stockfish analysis", lines.OrderBy(x => x.Key).Select(x => x.Value).ToList());
        }
        catch (OperationCanceledException) { if (!token.IsCancellationRequested) Publish("Stockfish timed out.", []); }
        catch (Exception e) { Publish(e.Message, []); }
        finally { if (p != null) { try { if (!p.HasExited) p.Kill(true); } catch { } p.Dispose(); } }
    }
    public static EngineLine? Parse(string line, Position state)
    {
        var w = line.Split(' ', StringSplitOptions.RemoveEmptyEntries); string? Value(string key) { int i = Array.IndexOf(w, key); return i < 0 || i + 1 >= w.Length ? null : w[i + 1]; }
        int scoreIndex = Array.IndexOf(w, "score"), pv = Array.IndexOf(w, "pv");
        if (w.Length < 2 || w[0] != "info" || w.Contains("lowerbound") || w.Contains("upperbound") || !int.TryParse(Value("depth"), out int depth) || !int.TryParse(Value("multipv"), out int rank) || rank is < 1 or > 2 || scoreIndex < 0 || scoreIndex + 2 >= w.Length || !int.TryParse(w[scoreIndex + 2], out int score) || pv < 0 || pv + 1 >= w.Length) return null;
        string value; if (w[scoreIndex + 1] == "cp") value = ((state.White ? 1 : -1) * score / 100.0).ToString("+0.00;-0.00;0.00", CultureInfo.InvariantCulture); else if (w[scoreIndex + 1] == "mate") value = ((state.White ? score >= 0 : score <= 0) ? "+" : "−") + "M" + Math.Abs(score); else return null;
        var s = state; Move? first = null; var words = new List<string>(); foreach (string uci in w.Skip(pv + 1).Take(10)) { Move m; try { m = s.ParseMove(uci, true); } catch { break; } if (s.White) words.Add(s.Full + "."); else if (first == null) words.Add(s.Full + "…"); first ??= m; words.Add(s.San(m)); s = s.Apply(m); }
        return first is Move move ? new(rank, depth, value, string.Join(' ', words), move) : null;
    }
    public void Dispose() => Stop();
}


