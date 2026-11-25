using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
namespace HOS;

public sealed class Recorder
{
    public Game Game { get; private set; } = new();
    public Position State => Game.States[^1];
    public bool Armed { get; private set; }
    public bool NeedsSync { get; private set; }
    public bool Passive { get; private set; } = true;
    public bool ManualResult { get; private set; }
    public string Reason { get; private set; } = "";
    public string Observation { get; private set; } = "Set up the starting position to begin recording.";
    public Move? Pending { get; private set; }
    byte[]? lastBoard;
    readonly Stack<(Game game, bool manual, string reason)> redo = new();
    public bool CanUndo => ManualResult || Game.Moves.Count > 0;
    public bool CanRedo => redo.Count > 0;
    public void SetPassive(bool passive) { Passive = passive; Pending = null; if (passive) { if (Game.Moves.Count > 0) Game.Observed = true; if (!ManualResult) { Game.Result = "*"; Reason = ""; } } }
    public void Synchronize() { NeedsSync = Armed; Pending = null; lastBoard = null; }
    public string Status => !Armed ? "Set up the starting position to begin recording." : NeedsSync ? "Restore pieces to the recorded position before continuing." : Game.Result != "*" ? Reason : Passive ? "Recording board moves." : Observation;
    public bool Observe(byte[] codes)
    {
        Pending = null; lastBoard = (byte[])codes.Clone();
        if (codes.Length != 64 || codes.Any(x => x > 12)) return false;
        if (!Armed) { if (codes.SequenceEqual(Game.States[0].Board)) { Armed = true; Evaluate(); Observation = "Ready."; } return false; }
        if (codes.SequenceEqual(State.Board)) { NeedsSync = false; Observation = (State.White ? "White" : "Black") + " to move."; return false; }
        if (NeedsSync || Game.Result != "*") return false;
        if (Passive)
        {
            if (CompleteObservedCastle(codes)) return true;
            if (Game.Moves.Count > 0) { var diff = Enumerable.Range(0, 64).Where(i => State.Board[i] != codes[i]).ToArray(); var last = Game.Moves[^1]; if (diff.Length == 1 && diff[0] == last.Move.To && Position.Kind(State.Board[diff[0]]) == 6) { var replacement = Game.States[^2].ObservedTransfer(codes); if (replacement != null) { Game.Moves.RemoveAt(Game.Moves.Count - 1); Game.States.RemoveAt(Game.States.Count - 1); CommitObserved(replacement.Value); return true; } } }
            var t = State.ObservedTransfer(codes); if (t == null) return false; CommitObserved(t.Value); return true;
        }
        var candidates = State.LegalMoves().Select(m => (move: m, next: State.Apply(m))).ToList(); var exact = candidates.Where(c => c.next.Board.SequenceEqual(codes)).ToList();
        if (exact.Count == 1)
        {
            var m = exact[0].move;
            bool castle = candidates.Any(c => Position.Kind(State.Board[c.move.From]) == 1 && Math.Abs(c.move.To - c.move.From) == 2 && c.move != m && (Intermediate(codes, c.move, c.next) || (m.From == c.move.From && m.To == (c.move.From + c.move.To) / 2)));
            if (castle) { Pending = m; Observation = "Finish castling, or confirm " + State.San(m) + "."; return false; }
            Commit(m); return true;
        }
        Observation = candidates.Any(c => Intermediate(codes, c.move, c.next)) ? "Finish the move on the board." : "Position does not match a legal move. Finish the move or restore the pieces."; return false;
    }
    bool CompleteObservedCastle(byte[] codes)
    {
        // A settled king-only or rook-only frame is already recorded in Display mode.
        // When the other piece arrives, replace that component with the whole castle.
        if (Game.Moves.Count == 0) return false;
        var before = Game.States[^2]; var transfer = before.ObservedTransfer(codes);
        if (transfer is not { } castle || castle.notation is not ("O-O" or "O-O-O")) return false;
        int kingFrom = castle.move.From, kingTo = castle.move.To;
        if (kingFrom != (before.Board[kingFrom] <= 6 ? 4 : 60) || !before.Apply(castle.move).Board.SequenceEqual(codes)) return false;
        int rookFrom = kingFrom + (kingTo > kingFrom ? 3 : -4), rookTo = (kingFrom + kingTo) / 2;
        var last = Game.Moves[^1].Move;
        if (last != castle.move && last != new Move(rookFrom, rookTo)) return false;
        byte[] partial = (byte[])before.Board.Clone(); partial[last.To] = partial[last.From]; partial[last.From] = 0;
        if (!partial.SequenceEqual(State.Board)) return false;
        Game.Moves.RemoveAt(Game.Moves.Count - 1); Game.States.RemoveAt(Game.States.Count - 1);
        CommitObserved(castle); return true;
    }
    bool Intermediate(byte[] b, Move m, Position next)
    {
        if (b.SequenceEqual(State.Board) || b.SequenceEqual(next.Board)) return false;
        for (int i = 0; i < 64; i++) { byte before = State.Board[i], after = next.Board[i], c = b[i]; if (before == after) { if (c != before) return false; } else if (c != before && c != after && c != 0 && !(m.Promotion != 0 && i == m.To && c == State.Board[m.From])) return false; }
        return true;
    }
    void Commit(Move m) { var s = State; Game.Add(m, s.Apply(m), s.San(m)); redo.Clear(); Pending = null; Evaluate(); Observation = (State.White ? "White" : "Black") + " to move" + (State.InCheck ? " — check." : "."); }
    void CommitObserved((Move move, Position next, string notation) t) { bool white = State.Board[t.move.From] <= 6; Game.Observed = true; Game.Add(t.move, t.next, t.notation, white); redo.Clear(); Pending = null; }
    void Evaluate()
    {
        if (Passive || ManualResult) return;
        var legal = State.LegalMoves(); if (legal.Count == 0) { Game.Result = State.InCheck ? (State.White ? "0-1" : "1-0") : "1/2-1/2"; Reason = State.InCheck ? "Checkmate." : "Draw by stalemate."; }
        else if (State.Insufficient) { Game.Result = "1/2-1/2"; Reason = "Draw by insufficient material."; }
        else if (State.Half >= 150) { Game.Result = "1/2-1/2"; Reason = "Draw by the seventy-five-move rule."; }
        else if (Game.States.Count(s => s.RepetitionKey == State.RepetitionKey) >= 5) { Game.Result = "1/2-1/2"; Reason = "Draw by fivefold repetition."; }
    }
    public bool Play(Move m)
    {
        if (m.From < 0 || m.From >= 64 || m.To < 0 || m.To >= 64 || m.From == m.To || State.Board[m.From] == 0 || Game.Result != "*") return false;
        if (Passive) { byte[] b; if (State.LegalMoves().Contains(m)) b = State.Apply(m).Board; else { b = (byte[])State.Board.Clone(); b[m.To] = b[m.From]; b[m.From] = 0; if (m.Promotion is >= 2 and <= 5 && Position.Kind(b[m.To]) == 6) b[m.To] = (byte)(m.Promotion + (b[m.To] <= 6 ? 0 : 6)); } var t = State.ObservedTransfer(b); if (t == null) return false; Armed = true; NeedsSync = false; CommitObserved(t.Value); }
        else { if (!State.LegalMoves().Contains(m)) return false; Armed = true; NeedsSync = false; Commit(m); }
        lastBoard = State.Board; return true;
    }
    public bool Confirm() { if (Pending is not Move m || lastBoard == null || Game.Result != "*" || !State.Apply(m).Board.SequenceEqual(lastBoard)) return false; Commit(m); return true; }
    public bool Undo()
    {
        if (!CanUndo) return false; redo.Push((Game.Copy(), ManualResult, Reason)); if (!ManualResult) { Game.Moves.RemoveAt(Game.Moves.Count - 1); Game.States.RemoveAt(Game.States.Count - 1); NeedsSync = true; }
        ManualResult = false; Game.Result = "*"; Reason = ""; Pending = null; return true;
    }
    public bool Redo() { if (redo.Count == 0) return false; var item = redo.Pop(); Game = item.game; ManualResult = item.manual; Reason = item.reason; if (Passive && !ManualResult) { Game.Result = "*"; Reason = ""; } NeedsSync = true; Pending = null; return true; }
    public void UpdateTags(Dictionary<string, string> tags)
    {
        HOS.Game.ValidateTags(tags); foreach (string k in HOS.Game.Protected) if (tags.GetValueOrDefault(k) != Game.Tags.GetValueOrDefault(k)) throw new FormatException($"{k} cannot be changed in game details.");
        if (tags["Result"] != Game.Result) { redo.Clear(); ManualResult = tags["Result"] != "*"; if (ManualResult) Armed = true; Reason = ManualResult ? "Result entered by player" : ""; if (Game.Moves.Count > 0) Game.Observed = true; }
        Game.Tags = new(tags);
    }
    public void Finish(string result) { if (!HOS.Game.IsResult(result)) throw new FormatException("Invalid result."); var tags = new Dictionary<string, string>(Game.Tags) { ["Result"] = result }; UpdateTags(tags); }
    public bool Recover(byte[] target, string? entered = null, bool explicitly = true)
    {
        if (!Armed || Passive || Game.Result != "*" || target.SequenceEqual(State.Board) || !State.Consistent || (!explicitly && NeedsSync)) return false;
        try { Position.Parse(State.Fen); } catch { return false; }
        List<Move>? chosen = null;
        if (entered != null)
        {
            if (entered.Length > 4096) return false; var tokens = Regex.Split(entered.Trim(), @"\s+").Select(t => Regex.Replace(t, @"^\d+\.(?:\.\.)?", "")).Where(t => t.Length > 0).ToArray(); if (tokens.Length is < 1 or > 16) return false;
            var candidate = Clone(); var list = new List<Move>(); try { foreach (string token in tokens) { if (candidate.Game.Result != "*") return false; var m = candidate.State.ParseMove(token, true); list.Add(m); candidate.Commit(m); } } catch { return false; }
            if (!candidate.State.Board.SequenceEqual(target)) return false; chosen = list;
        }
        else
        {
            foreach (var first in State.LegalMoves()) { var candidate = Clone(); candidate.Commit(first); if (explicitly && candidate.State.Board.SequenceEqual(target)) { if (chosen != null) return false; chosen = [first]; } if (candidate.Game.Result != "*") continue; foreach (var second in candidate.State.LegalMoves()) { var next = candidate.State.Apply(second); if (next.Board.SequenceEqual(target)) { if (chosen != null) return false; chosen = [first, second]; } } }
        }
        if (chosen == null) return false; foreach (var m in chosen) Commit(m); NeedsSync = false; lastBoard = (byte[])target.Clone(); return true;
    }
    Recorder Clone() => new() { Game = Game.Copy(), Armed = Armed, NeedsSync = NeedsSync, Passive = Passive, ManualResult = ManualResult, Reason = Reason };
    public static Recorder FromGame(Game game, bool armed = true, bool manual = false, string reason = "") => new() { Game = game.Copy(), Armed = armed, NeedsSync = armed, ManualResult = manual, Reason = reason };
    public void Save(string path)
    {
        var tags = Game.Tags; var metadata = new { @event = tags.GetValueOrDefault("Event", "?"), site = tags.GetValueOrDefault("Site", "?"), date = tags.GetValueOrDefault("Date", "????.??.??"), round = tags.GetValueOrDefault("Round", "?"), white = tags.GetValueOrDefault("White", "?"), black = tags.GetValueOrDefault("Black", "?"), extraTags = tags.Where(kv => !HOS.Game.Roster.Contains(kv.Key) && !HOS.Game.Protected.Contains(kv.Key)).ToDictionary() };
        var data = new { version = Game.Observed ? 2 : 1, metadata, initialFEN = Game.States[0].Fen, moves = Game.Moves.Select(m => m.Move.Uci), isArmed = Armed, result = Game.Result, resultReason = Reason, observedPositions = Game.Observed ? Game.States.Skip(1).Select(s => s.Fen).ToArray() : null, notations = Game.Observed ? Game.Moves.Select(m => m.San).ToArray() : null, observationOnly = Passive, resultIsManual = ManualResult };
        Files.Atomic(path, JsonSerializer.Serialize(data, Files.Json));
    }
    public static Recorder Load(string path)
    {
        using var doc = JsonDocument.Parse(File.ReadAllBytes(path)); var r = doc.RootElement; int version = r.GetProperty("version").GetInt32(); if (version is not 1 and not 2) throw new FormatException("Unsupported saved recording.");
        var meta = r.GetProperty("metadata"); var tags = new Dictionary<string, string>(); foreach (var (k, j) in new[] { ("Event", "event"), ("Site", "site"), ("Date", "date"), ("Round", "round"), ("White", "white"), ("Black", "black") }) tags[k] = meta.GetProperty(j).GetString() ?? "?";
        if (meta.TryGetProperty("extraTags", out var extras) && extras.ValueKind == JsonValueKind.Object) foreach (var p in extras.EnumerateObject()) if (!HOS.Game.Protected.Contains(p.Name)) tags[p.Name] = p.Value.GetString() ?? "";
        tags["Result"] = r.GetProperty("result").GetString() ?? "*"; HOS.Game.ValidateTags(tags);
        var game = new Game { Tags = tags, States = [Position.Parse(r.GetProperty("initialFEN").GetString()!)], Observed = version == 2 };
        var moves = r.GetProperty("moves").EnumerateArray().Select(x => x.GetString()!).ToArray();
        string[]? positions = version == 2 ? r.GetProperty("observedPositions").EnumerateArray().Select(x => x.GetString()!).ToArray() : null;
        string[]? notation = r.TryGetProperty("notations", out var n) && n.ValueKind == JsonValueKind.Array ? n.EnumerateArray().Select(x => x.GetString()!).ToArray() : null;
        if (positions != null && positions.Length != moves.Length || notation != null && notation.Length != moves.Length) throw new FormatException("Saved recording lengths disagree.");
        for (int i = 0; i < moves.Length; i++) { var s = game.States[^1]; if (positions != null) { var next = Position.Parse(positions[i], true); var t = s.ObservedTransfer(next.Board) ?? throw new FormatException("Invalid saved transfer."); if (t.next.Fen != next.Fen || t.move.Uci != moves[i]) throw new FormatException("Saved recording mismatch."); var san = notation?[i] ?? t.notation; if (san != t.notation && !(s.LegalMoves().Contains(t.move) && s.San(t.move) == san)) throw new FormatException("Saved notation mismatch."); game.Add(t.move, next, san, s.Board[t.move.From] <= 6); } else { var m = s.ParseMove(moves[i], true); game.Add(m, s.Apply(m), s.San(m)); } }
        bool armed = r.GetProperty("isArmed").GetBoolean(); if (!armed && (moves.Length > 0 || game.Result != "*")) throw new FormatException("Saved recording is inconsistent.");
        bool manual = r.TryGetProperty("resultIsManual", out var manualValue) && manualValue.GetBoolean(); if (manual && game.Result == "*") throw new FormatException("Invalid manual result.");
        return FromGame(game, armed, manual, r.TryGetProperty("resultReason", out var rr) ? rr.GetString() ?? "" : "");
    }
}
public static class Files
{
    public static readonly JsonSerializerOptions Json = new() { WriteIndented = true, PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
    public static string DataDirectory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HOS Board");
    public static void Atomic(string path, string text) { Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!); string temp = path + ".tmp-" + Guid.NewGuid().ToString("N"); try { File.WriteAllText(temp, text, new System.Text.UTF8Encoding(false)); File.Move(temp, path, true); } finally { if (File.Exists(temp)) File.Delete(temp); } }
}


