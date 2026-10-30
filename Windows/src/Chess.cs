using System.Text;
using System.Text.RegularExpressions;
namespace HOS;

// Ported from the supplied BoardPosition.swift and ChessRules.swift.
public readonly record struct Move(int From, int To, int Promotion = 0)
{
    public string Uci => Position.Square(From) + Position.Square(To) + (Promotion == 0 ? "" : Position.Letters[Promotion].ToString().ToLowerInvariant());
}
public sealed class Position
{
    public const string StartFen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
    public const string Letters = " KQRNBPkqrnbp";
    public byte[] Board { get; }
    public bool White { get; }
    public int Rights { get; }
    public int Ep { get; }
    public int Half { get; }
    public int Full { get; }
    static readonly (int x, int y)[] Knights = [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)];
    static readonly (int x, int y)[] Diagonals = [(1, 1), (1, -1), (-1, 1), (-1, -1)];
    static readonly (int x, int y)[] Straights = [(1, 0), (-1, 0), (0, 1), (0, -1)];
    static readonly (int x, int y)[] All = [.. Diagonals, .. Straights];
    public Position(byte[] board, bool white = true, int rights = 0, int ep = -1, int half = 0, int full = 1)
    {
        if (board.Length != 64 || board.Any(x => x > 12)) throw new FormatException("Invalid board.");
        Board = (byte[])board.Clone(); White = white; Rights = rights; Ep = ep; Half = half; Full = full;
    }
    public static int Kind(byte c) => c == 0 ? 0 : (c - 1) % 6 + 1;
    public static string Square(int n) => $"{(char)('a' + n % 8)}{n / 8 + 1}";
    public static int Index(string s) => s.Length == 2 && s[0] >= 'a' && s[0] <= 'h' && s[1] >= '1' && s[1] <= '8' ? s[0] - 'a' + 8 * (s[1] - '1') : -1;
    static bool Inside(int x, int y) => x >= 0 && x < 8 && y >= 0 && y < 8;
    public static Position Initial => Parse(StartFen);
    public static Position Parse(string fen, bool observed = false)
    {
        var f = fen.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (f.Length != 6 || !(f[1] == "w" || f[1] == "b") || !int.TryParse(f[4], out int half) || half < 0 || half > int.MaxValue / 2 || !int.TryParse(f[5], out int full) || full < 1 || full > int.MaxValue / 2) throw new FormatException("Invalid FEN fields.");
        var rows = f[0].Split('/'); if (rows.Length != 8) throw new FormatException("Invalid FEN ranks."); byte[] b = new byte[64];
        for (int r = 0; r < 8; r++) { int x = 0; foreach (char c in rows[r]) { if (c >= '1' && c <= '8') x += c - '0'; else { int p = Letters.IndexOf(c); if (p < 1 || x >= 8) throw new FormatException("Invalid FEN piece."); b[(7 - r) * 8 + x++] = (byte)p; } if (x > 8) throw new FormatException("Invalid FEN rank."); } if (x != 8) throw new FormatException("Invalid FEN rank."); }
        if (!observed && (b.Count(x => x == 1) != 1 || b.Count(x => x == 7) != 1 || Enumerable.Range(0, 8).Any(x => Kind(b[x]) == 6 || Kind(b[56 + x]) == 6))) throw new FormatException("Invalid kings or pawns.");
        int rights = 0; if (f[2] != "-") foreach (char c in f[2]) { int i = "KQkq".IndexOf(c); if (i < 0 || (rights & (1 << i)) != 0) throw new FormatException("Invalid castling rights."); int k = i < 2 ? 4 : 60, rook = new[] { 7, 0, 63, 56 }[i]; if (b[k] != (i < 2 ? 1 : 7) || b[rook] != (i < 2 ? 3 : 9)) throw new FormatException("Castling pieces missing."); rights |= 1 << i; }
        bool white = f[1] == "w"; int ep = -1; if (f[3] != "-") { ep = Index(f[3]); if (ep < 0 || ep / 8 != (white ? 5 : 2) || b[ep] != 0 || b[ep + (white ? -8 : 8)] != (white ? 12 : 6)) throw new FormatException("Invalid en passant target."); }
        return new(b, white, rights, ep, half, full);
    }
    public string Placement { get { var rows = new List<string>(); for (int r = 7; r >= 0; r--) { var s = new StringBuilder(); int n = 0; for (int x = 0; x < 8; x++) { byte p = Board[r * 8 + x]; if (p == 0) n++; else { if (n > 0) s.Append(n); n = 0; s.Append(Letters[p]); } } if (n > 0) s.Append(n); rows.Add(s.ToString()); } return string.Join('/', rows); } }
    string Castling { get { var s = new string(Enumerable.Range(0, 4).Where(i => (Rights & (1 << i)) != 0).Select(i => "KQkq"[i]).ToArray()); return s.Length == 0 ? "-" : s; } }
    public string Fen => $"{Placement} {(White ? "w" : "b")} {Castling} {(Ep < 0 ? "-" : Square(Ep))} {Half} {Full}";
    public string RepetitionKey => $"{Placement} {(White ? "w" : "b")} {Castling} {(Ep >= 0 && LegalMoves().Any(m => m.To == Ep && Kind(Board[m.From]) == 6 && m.From % 8 != m.To % 8) ? Square(Ep) : "-")}";
    public bool InCheck => KingAttacked(White); public bool Consistent => !KingAttacked(!White);
    public bool KingAttacked(bool white) { int k = Array.IndexOf(Board, (byte)(white ? 1 : 7)); return k < 0 || Attacked(k, !white); }
    public bool Attacked(int square, bool white)
    {
        int f = square % 8, r = square / 8, pr = r + (white ? -1 : 1);
        foreach (int pf in new[] { f - 1, f + 1 }) if (Inside(pf, pr) && Board[pr * 8 + pf] == (white ? 6 : 12)) return true;
        foreach (var (dx, dy) in Knights) { int x = f + dx, y = r + dy; if (Inside(x, y) && Board[y * 8 + x] == (white ? 4 : 10)) return true; }
        foreach (var (dx, dy) in All) { int x = f + dx, y = r + dy, d = 1; while (Inside(x, y)) { byte c = Board[y * 8 + x]; if (c != 0) { if ((c <= 6) == white) { int k = Kind(c); if ((d == 1 && k == 1) || k == 2 || ((dx == 0 || dy == 0) ? k == 3 : k == 5)) return true; } break; } x += dx; y += dy; d++; } }
        return false;
    }
    public List<Move> LegalMoves() => PseudoMoves().Where(m => !Apply(m).KingAttacked(White)).ToList();
    IEnumerable<Move> PseudoMoves()
    {
        var moves = new List<Move>(); bool Capture(byte c) => c != 0 && (c <= 6) != White && Kind(c) != 1;
        void Pawn(int from, int to) { if (to / 8 == 0 || to / 8 == 7) foreach (int p in new[] { 2, 3, 5, 4 }) moves.Add(new(from, to, p)); else moves.Add(new(from, to)); }
        for (int from = 0; from < 64; from++)
        {
            byte c = Board[from]; if (c == 0 || (c <= 6) != White) continue; int k = Kind(c), f = from % 8, r = from / 8;
            if (k == 6) { int delta = White ? 8 : -8, next = from + delta; if (next < 0 || next >= 64) continue; if (Board[next] == 0) { Pawn(from, next); if (r == (White ? 1 : 6) && Board[from + 2 * delta] == 0) moves.Add(new(from, from + 2 * delta)); } foreach (int tf in new[] { f - 1, f + 1 }) if (tf >= 0 && tf < 8) { int to = next - f + tf; if (Capture(Board[to])) Pawn(from, to); else if (to == Ep && Board[to] == 0 && Board[to - delta] == (White ? 12 : 6)) moves.Add(new(from, to)); } }
            else if (k == 4 || k == 1)
            {
                foreach (var (dx, dy) in k == 4 ? Knights : All) { int x = f + dx, y = r + dy; if (Inside(x, y) && (Board[y * 8 + x] == 0 || Capture(Board[y * 8 + x]))) moves.Add(new(from, y * 8 + x)); }
                if (k == 1) { int home = White ? 4 : 60; if (from != home || Attacked(from, !White)) continue; int rook = White ? 3 : 9; if ((Rights & (White ? 1 : 4)) != 0 && Board[home + 3] == rook && Board[home + 1] == 0 && Board[home + 2] == 0 && !Apply(new(home, home + 1)).KingAttacked(White)) moves.Add(new(home, home + 2)); if ((Rights & (White ? 2 : 8)) != 0 && Board[home - 4] == rook && Board[home - 1] == 0 && Board[home - 2] == 0 && Board[home - 3] == 0 && !Apply(new(home, home - 1)).KingAttacked(White)) moves.Add(new(home, home - 2)); }
            }
            else foreach (var (dx, dy) in k == 5 ? Diagonals : k == 3 ? Straights : All) { int x = f + dx, y = r + dy; while (Inside(x, y)) { int to = y * 8 + x; if (Board[to] == 0) moves.Add(new(from, to)); else { if (Capture(Board[to])) moves.Add(new(from, to)); break; } x += dx; y += dy; } }
        }
        return moves;
    }
    public Position Apply(Move m)
    {
        byte[] b = (byte[])Board.Clone(); byte p = b[m.From], captured = b[m.To]; int k = Kind(p); b[m.From] = 0; b[m.To] = m.Promotion == 0 ? p : (byte)(m.Promotion + (White ? 0 : 6));
        if (k == 6 && m.To == Ep && captured == 0 && m.From % 8 != m.To % 8) b[m.To + (White ? -8 : 8)] = 0;
        if (k == 1 && Math.Abs(m.To - m.From) == 2) { int rf = m.To > m.From ? m.From + 3 : m.From - 4, rt = m.To > m.From ? m.From + 1 : m.From - 1; b[rt] = b[rf]; b[rf] = 0; }
        int rights = Rights; if (k == 1) rights &= White ? 12 : 3; foreach (var (s, rook, flag) in new[] { (0, 3, 2), (7, 3, 1), (56, 9, 8), (63, 9, 4) }) if ((m.From == s && p == rook) || (m.To == s && captured == rook)) rights &= ~flag;
        return new(b, !White, rights, k == 6 && Math.Abs(m.To - m.From) == 16 ? (m.From + m.To) / 2 : -1, k == 6 || captured != 0 ? 0 : Half + 1, Full + (White ? 0 : 1));
    }
    public string San(Move m, List<Move>? legal = null)
    {
        int k = Kind(Board[m.From]); string s; bool capture = Board[m.To] != 0 || (k == 6 && m.From % 8 != m.To % 8);
        if (k == 1 && Math.Abs(m.To - m.From) == 2) s = m.To > m.From ? "O-O" : "O-O-O";
        else { s = k == 6 ? (capture ? Square(m.From)[..1] : "") : Letters[k].ToString(); if (k != 1 && k != 6) { var alts = (legal ?? LegalMoves()).Where(x => x.From != m.From && x.To == m.To && Kind(Board[x.From]) == k).ToList(); if (alts.Count > 0) s += !alts.Any(x => x.From % 8 == m.From % 8) ? Square(m.From)[..1] : !alts.Any(x => x.From / 8 == m.From / 8) ? Square(m.From)[1..] : Square(m.From); } if (capture) s += "x"; s += Square(m.To); if (m.Promotion != 0) s += "=" + Letters[m.Promotion]; }
        var next = Apply(m); if (next.InCheck) s += next.LegalMoves().Count == 0 ? "#" : "+"; return s;
    }
    public static string NormalizeSan(string text) { var s = text.TrimEnd('!', '?', '+', '#'); if (s.StartsWith("0-0") || s.StartsWith("o-o")) s = s.ToUpperInvariant().Replace('0', 'O'); return Regex.Replace(s, "([a-h][18])([QRBN])$", "$1=$2"); }
    public Move ParseMove(string token, bool allowUci = false)
    {
        var legal = LegalMoves(); string n = NormalizeSan(token); var matches = legal.Where(m => { if (allowUci && m.Uci == token.ToLowerInvariant()) return true; var s = NormalizeSan(San(m, legal)); if (s == n) return true; if (s.Length == 0 || !"KQRBN".Contains(s[0])) return false; string end = (s.Contains('x') ? "x" : "") + s[^2..], o = Square(m.From); return new[] { o[..1], o[1..], o }.Any(x => s[0] + x + end == n); }).ToList();
        if (matches.Count != 1) throw new FormatException($"Illegal or ambiguous move: {token}."); return matches[0];
    }
    public bool Insufficient { get { var rem = Enumerable.Range(0, 64).Where(i => Board[i] != 0 && Kind(Board[i]) != 1).ToArray(); if (rem.Length == 0) return true; if (rem.Length == 1) return Kind(Board[rem[0]]) is 4 or 5; return rem.All(i => Kind(Board[i]) == 5) && rem.All(i => (i % 8 + i / 8) % 2 == (rem[0] % 8 + rem[0] / 8) % 2); } }
    public (Move move, Position next, string notation)? ObservedTransfer(byte[] b)
    {
        if (b.Length != 64 || b.Any(x => x > 12)) return null;
        var changed = Enumerable.Range(0, 64).Where(i => Board[i] != b[i]).ToArray(); var arr = changed.Where(i => b[i] != 0).ToArray(); var dep = changed.Where(i => Board[i] != 0 && b[i] == 0).ToArray(); int from = -1, to = -1; bool castle = false;
        if (arr.Length == 2 && dep.Length == 2) { int kf = dep.FirstOrDefault(i => Kind(Board[i]) == 1, -1); if (kf >= 0) { int kt = arr.FirstOrDefault(i => b[i] == Board[kf], -1), rf = dep.FirstOrDefault(i => Board[i] == Board[kf] + 2, -1); int rt = rf < 0 ? -1 : arr.FirstOrDefault(i => b[i] == Board[rf], -1); if (kt >= 0 && rf >= 0 && rt >= 0 && Math.Abs(kt - kf) == 2 && rt == (kf + kt) / 2) { from = kf; to = kt; castle = true; } } }
        if (!castle) { if (arr.Length != 1) return null; to = arr[0]; var sources = dep.Where(i => Board[i] == b[to] || (Kind(Board[i]) == 6 && (Board[i] <= 6) == (b[to] <= 6) && Kind(b[to]) is 2 or 3 or 4 or 5)).ToArray(); if (sources.Length != 1) return null; from = sources[0]; if (dep.Length != 1 && !(dep.Length == 2 && Kind(Board[from]) == 6 && dep.Any(i => i != from && Board[i] == (Board[from] == 6 ? 12 : 6) && i == to + (Board[from] == 6 ? -8 : 8)))) return null; }
        byte piece = Board[from]; bool white = piece <= 6, capture = Board[to] != 0 || (!castle && dep.Length == 2); int promotion = b[to] != piece ? Kind(b[to]) : 0;
        string s = Kind(piece) == 6 ? (capture ? Square(from)[..1] : "") : char.ToUpperInvariant(Letters[piece]) + Square(from); s += (capture ? "x" : "") + Square(to); if (promotion != 0) s += "=" + char.ToUpperInvariant(Letters[b[to]]); if (castle) s = to > from ? "O-O" : "O-O-O";
        int rights = Rights; foreach (var (square, flag) in new[] { (4, 3), (60, 12), (0, 2), (7, 1), (56, 8), (63, 4) }) if (changed.Contains(square)) rights &= ~flag;
        int ep = Kind(piece) == 6 && from % 8 == to % 8 && from / 8 == (white ? 1 : 6) && to - from == (white ? 16 : -16) && b[(from + to) / 2] == 0 ? (from + to) / 2 : -1;
        return (new(from, to, promotion), new(b, !white, rights, ep, Kind(piece) == 6 || capture ? 0 : Half + 1, Full + (white ? 0 : 1)), s);
    }
    public static byte[]? DecodeHid(byte[] bytes) { if (bytes.Length != 32 || bytes[0] == 255) return null; byte[] board = new byte[64]; for (int i = 0; i < 32; i++) { byte a = (byte)(bytes[i] & 15), b = (byte)(bytes[i] >> 4); if (a > 12 || b > 12) return null; board[i * 2] = a; board[i * 2 + 1] = b; } return board; }
}

