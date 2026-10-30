using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
namespace HOS;

public sealed record Ply(Move Move, string San, string FenAfter, int Number, bool White);
public sealed class Game
{
    public Dictionary<string, string> Tags { get; set; } = DefaultTags();
    public List<Position> States { get; set; } = [Position.Initial];
    public List<Ply> Moves { get; set; } = [];
    public string Result { get => Tags.GetValueOrDefault("Result", "*"); set => Tags["Result"] = value; }
    public bool Observed { get; set; }
    public string Title => Tags.GetValueOrDefault("Title", $"{Tags.GetValueOrDefault("White", "White")} — {Tags.GetValueOrDefault("Black", "Black")}") + " · " + Tags.GetValueOrDefault("Event", "?");
    public static readonly string[] Roster = ["Event", "Site", "Date", "Round", "White", "Black", "Result"];
    public static readonly string[] Protected = ["FEN", "SetUp", "Variant", "HOSPositions", "PlyCount"];
    public static Dictionary<string, string> DefaultTags() => new() { ["Event"] = "Casual game", ["Site"] = "?", ["Date"] = DateTime.Now.ToString("yyyy.MM.dd"), ["Round"] = "?", ["White"] = "White", ["Black"] = "Black", ["Result"] = "*" };
    public static bool IsResult(string s) => s is "*" or "1-0" or "0-1" or "1/2-1/2";
    public static void ValidateTags(Dictionary<string, string> tags)
    {
        if (!IsResult(tags.GetValueOrDefault("Result", ""))) throw new FormatException("Choose a game result.");
        foreach (var (k, v) in tags) { if (!Regex.IsMatch(k, @"^[A-Za-z0-9_]+$") || v.IndexOfAny(['\n', '\r', '\0']) >= 0) throw new FormatException($"Invalid PGN tag: {k}."); if (k is "Date" or "UTCDate" or "EventDate" && v != "" && v != "?" && !Regex.IsMatch(v, @"^[0-9?]{4}\.[0-9?]{2}\.[0-9?]{2}$")) throw new FormatException($"Use YYYY.MM.DD for {k}."); }
    }
    public Game Copy() => new() { Tags = new(Tags), States = new(States), Moves = new(Moves), Observed = Observed };
    public void Add(Move m, Position next, string san, bool? white = null) { var s = States[^1]; Moves.Add(new(m, san, next.Fen, s.Full, white ?? s.White)); States.Add(next); }
    public string Pgn
    {
        get
        {
            var tags = new Dictionary<string, string>(Tags); foreach (string k in Roster) if (!tags.ContainsKey(k)) tags[k] = k == "Date" ? "????.??.??" : "?"; tags["Result"] = Result;
            if (States[0].Fen != Position.StartFen || Tags.ContainsKey("FEN")) { tags["SetUp"] = "1"; tags["FEN"] = States[0].Fen; } else { tags.Remove("SetUp"); tags.Remove("FEN"); }
            if (Observed && !tags.ContainsKey("HOSPositions")) tags["HOSPositions"] = Convert.ToBase64String(JsonSerializer.SerializeToUtf8Bytes(States.Skip(1).Select(s => s.Fen).ToArray())); else if (!Observed) tags.Remove("HOSPositions");
            string Escape(string s) => s.Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\r", " ").Replace("\n", " ");
            var text = new StringBuilder(); foreach (string k in Roster.Concat(tags.Keys.Where(k => !Roster.Contains(k)).OrderBy(k => k, StringComparer.Ordinal))) text.Append('[').Append(k).Append(" \"").Append(Escape(tags[k])).Append("\"]\n");
            text.Append('\n'); var words = new List<string>(); for (int i = 0; i < Moves.Count; i++) { var m = Moves[i]; if (m.White) words.Add(m.Number + "."); else if (i == 0 || Moves[i - 1].Number != m.Number) words.Add(m.Number + "..."); words.Add(m.San); }
            words.Add(Result);
            int count = 0; foreach (string w in words) { if (count > 0 && count + 1 + w.Length > 80) { text.Append('\n'); count = 0; } if (count > 0) { text.Append(' '); count++; } text.Append(w); count += w.Length; }
            return text.Append('\n').ToString();
        }
    }
    public static List<Game> Parse(string text)
    {
        if (Encoding.UTF8.GetByteCount(text) > 32 * 1024 * 1024) throw new FormatException("Import up to 32 MB per PGN file.");
        var result = new List<Game>(); Game g = new() { Tags = [], States = [], Moves = [] }; int depth = 0; bool started = false, numberSeen = false, lastEp = false; string[]? observed = null;
        void Prepare()
        {
            if (g.States.Count > 0) return;
            if (g.Tags.TryGetValue("Variant", out var variant) && !new[] { "standard", "chess", "normal" }.Contains(variant.Trim().ToLowerInvariant())) throw new FormatException("Only standard chess is supported.");
            if (g.Tags.TryGetValue("SetUp", out var setup) && setup != "0" && setup != "1") throw new FormatException("Invalid SetUp tag.");
            if (setup == "1" && !g.Tags.ContainsKey("FEN")) throw new FormatException("SetUp requires FEN.");
            var s = g.Tags.TryGetValue("FEN", out var fen) ? Position.Parse(fen) : Position.Initial; if ((fen != null && setup == "0") || !s.Consistent) throw new FormatException("Invalid starting FEN.");
            if (g.Tags.TryGetValue("Result", out var r) && !IsResult(r)) throw new FormatException("Invalid result tag.");
            if (g.Tags.TryGetValue("HOSPositions", out var h)) { observed = JsonSerializer.Deserialize<string[]>(Convert.FromBase64String(h)) ?? throw new FormatException("Invalid recorded positions."); g.Observed = true; }
            g.States.Add(s);
        }
        foreach (var t in Tokens(text))
        {
            try
            {
                if (t.kind == "(") { if (g.Moves.Count == 0) throw new FormatException("Variation must follow a move."); depth++; continue; }
                if (t.kind == ")") { if (depth == 0) throw new FormatException("Unexpected closing variation."); depth--; continue; }
                if (depth > 0) continue;
                if (t.kind == "tag") { if (started) throw new FormatException("Previous game is missing its result."); if (!g.Tags.TryAdd(t.key, t.value)) throw new FormatException("Duplicate tag."); continue; }
                if (t.kind == "nag") { if (g.Moves.Count == 0) throw new FormatException("Annotation must follow a move."); continue; }
                started = true; Prepare(); string word = t.value; var state = g.States[^1];
                var num = Regex.Match(word, @"^([0-9]+)(\.*)(.*)$"); if (num.Success && (num.Groups[2].Length > 0 || num.Groups[3].Length == 0)) { if (!int.TryParse(num.Groups[1].Value, out int n) || n != state.Full) throw new FormatException("Move number does not match position."); word = num.Groups[3].Value; numberSeen = true; if (word.Length == 0) continue; }
                else if (word.All(c => c == '.')) { if (!numberSeen) throw new FormatException("Periods need a move number."); continue; }
                if (IsResult(word)) { if (g.Tags.TryGetValue("Result", out var declared) && declared != word) throw new FormatException("Result marker disagrees with tag."); if (observed != null && observed.Length != g.Moves.Count) throw new FormatException("Recorded position count mismatch."); g.Result = word; result.Add(g); if (result.Count > 5000) throw new FormatException("Import up to 5,000 games."); g = new() { Tags = [], States = [], Moves = [] }; started = false; observed = null; numberSeen = false; lastEp = false; continue; }
                if (word is "ep" or "e.p.") { if (!lastEp) throw new FormatException("Invalid en passant annotation."); lastEp = false; continue; }
                if (new[] { "!", "?", "!!", "??", "!?", "?!" }.Contains(word)) { if (g.Moves.Count == 0) throw new FormatException("Annotation needs a move."); continue; }
                if (observed != null)
                {
                    if (g.Moves.Count >= observed.Length) throw new FormatException("Missing recorded position."); var next = Position.Parse(observed[g.Moves.Count], true); var tr = state.ObservedTransfer(next.Board) ?? throw new FormatException("Invalid recorded transfer.");
                    if (tr.next.Fen != next.Fen) throw new FormatException("Recorded position metadata mismatch.");
                    string normalized = Position.NormalizeSan(word); if (normalized != tr.notation && !(state.LegalMoves().Contains(tr.move) && normalized == Position.NormalizeSan(state.San(tr.move)))) throw new FormatException("Notation does not match observed transfer.");
                    g.Add(tr.move, next, word, state.Board[tr.move.From] <= 6);
                }
                else { var m = state.ParseMove(word); var next = state.Apply(m); lastEp = state.Ep == m.To && state.Board[m.To] == 0 && Position.Kind(state.Board[m.From]) == 6 && m.From % 8 != m.To % 8; g.Add(m, next, state.San(m)); }
                numberSeen = false;
            }
            catch (Exception e) when (e is FormatException or JsonException or ArgumentException) { throw new FormatException($"PGN game {result.Count + 1}, line {t.line}: {e.Message}", e); }
        }
        if (depth != 0) throw new FormatException("Unclosed variation."); if (started || g.Tags.Count > 0) throw new FormatException("Missing final result marker."); if (result.Count == 0) throw new FormatException("No games found."); return result;
    }
    static IEnumerable<(string kind, string key, string value, int line)> Tokens(string s)
    {
        int p = 0, line = 1;
        while (p < s.Length)
        {
            char c = s[p]; if (char.IsWhiteSpace(c) || c == '\ufeff') { if (c == '\n') line++; p++; continue; }
            int at = line;
            if (c == ';' || (c == '%' && (p == 0 || s[p - 1] == '\n'))) { while (p < s.Length && s[p] != '\n') p++; continue; }
            if (c == '{') { p++; while (p < s.Length && s[p] != '}') { if (s[p] == '\n') line++; p++; } if (p == s.Length) throw new FormatException($"Unclosed comment at line {at}."); p++; continue; }
            if (c is '(' or ')') { p++; yield return (c.ToString(), "", "", at); continue; }
            if (c == '$') { p++; int start = p; while (p < s.Length && char.IsAsciiDigit(s[p])) p++; if (start == p) throw new FormatException("Invalid numeric annotation."); yield return ("nag", "", "", at); continue; }
            if (c == '[')
            {
                p++; while (p < s.Length && char.IsWhiteSpace(s[p])) p++; int start = p; while (p < s.Length && (char.IsAsciiLetterOrDigit(s[p]) || s[p] == '_')) p++; if (p == start) throw new FormatException("Invalid PGN tag."); string key = s[start..p];
                while (p < s.Length && char.IsWhiteSpace(s[p])) p++; if (p >= s.Length || s[p++] != '"') throw new FormatException("Expected quoted tag value."); var value = new StringBuilder(); bool closed = false;
                while (p < s.Length) { char v = s[p++]; if (v == '"') { closed = true; break; } if (v == '\r' || v == '\n' || v == '\0') throw new FormatException("Invalid multiline tag."); if (v == '\\') { if (p >= s.Length) throw new FormatException("Invalid tag escape."); v = s[p++]; if (v != '\\' && v != '"') throw new FormatException("Invalid tag escape."); } value.Append(v); }
                if (!closed) throw new FormatException("Unclosed tag."); while (p < s.Length && char.IsWhiteSpace(s[p])) p++; if (p >= s.Length || s[p++] != ']') throw new FormatException("Unclosed tag."); yield return ("tag", key, value.ToString(), at); continue;
            }
            if ("}]\"".Contains(c)) throw new FormatException($"Unexpected PGN character at line {line}.");
            int begin = p; while (p < s.Length && !char.IsWhiteSpace(s[p]) && !"{}[]();$\"".Contains(s[p])) p++; if (begin == p) throw new FormatException("Invalid PGN token."); yield return ("word", "", s[begin..p], at);
        }
    }
}


