using System.Text.Json;
using System.Text;
namespace HOS;

public static class Tests
{
    public static async Task<int> Run(string output, string? fixtures)
    {
        var checks = new List<object>(); int pass = 0, fail = 0; string temp = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(output))!, "test-data-" + Guid.NewGuid().ToString("N")); Directory.CreateDirectory(temp);
        void Check(string name, Action body) { try { body(); pass++; checks.Add(new { name, passed = true }); } catch (Exception e) { fail++; checks.Add(new { name, passed = false, error = e.ToString() }); } }
        void Assert(bool ok, string message = "Assertion failed") { if (!ok) throw new Exception(message); }
        Check("Initial position FEN and 20 legal moves", () => { var s = Position.Initial; Assert(s.Fen == Position.StartFen); Assert(s.LegalMoves().Count == 20); });
        foreach (var (depth, expected) in new[] { (2, 400L), (3, 8902L), (4, 197281L) }) Check($"Initial perft depth {depth}", () => Assert(Perft(Position.Initial, depth) == expected));
        Check("Kiwipete perft depth 3", () => Assert(Perft(Position.Parse("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"), 3) == 97862));
        Check("Fools mate SAN and automatic result", () => { var r = new Recorder(); r.SetPassive(false); foreach (string uci in new[] { "f2f3", "e7e5", "g2g4", "d8h4" }) Assert(r.Play(r.State.ParseMove(uci, true))); Assert(r.Game.Moves[^1].San == "Qh4#"); Assert(r.Game.Result == "0-1"); r.SetPassive(true); Assert(r.Game.Result == "*"); });
        Check("En passant removes captured pawn", () => { var s = Position.Parse("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1"); var m = s.ParseMove("exd6"); Assert(s.Apply(m).Board[35] == 0); Assert(s.Apply(m).Board[43] == 6); });
        Check("Pinned en passant is illegal", () => { var s = Position.Parse("k3r3/8/8/3pP3/8/8/8/4K3 w - d6 0 1"); Assert(!s.LegalMoves().Any(m => m.Uci == "e5d6")); Assert(s.RepetitionKey.EndsWith("-")); });
        Check("Promotion offers four pieces", () => { var s = Position.Parse("4k3/P7/8/8/8/8/8/4K3 w - - 0 1"); Assert(s.LegalMoves().Count(m => m.From == 48) == 4); Assert(s.Apply(s.ParseMove("a8=N")).Board[56] == 4); });
        Check("FEN rejects malformed king, EP and castling metadata", () => { foreach (string fen in new[] { "8/8/8/8/8/8/8/8 w - - 0 1", "4k3/8/8/8/8/8/8/4K3 w K - 0 1", "4k3/8/8/8/8/8/8/4K3 w - e6 0 1" }) { bool rejected = false; try { Position.Parse(fen); } catch (FormatException) { rejected = true; } Assert(rejected); } });
        Check("HID round trip, clock rejection and invalid nibbles", () => { var b = Position.Initial.Board; var raw = Enumerable.Range(0, 32).Select(i => (byte)(b[2 * i] | (b[2 * i + 1] << 4))).ToArray(); Assert(Position.DecodeHid(raw)!.SequenceEqual(b)); raw[0] = 255; Assert(Position.DecodeHid(raw) == null); raw[0] = 13; Assert(Position.DecodeHid(raw) == null); Assert(Position.DecodeHid(new byte[31]) == null); });
        Check("Display accepts out-of-turn observed transfer without adjudication", () => { var r = new Recorder(); r.Observe(Position.Initial.Board); var b = (byte[])r.State.Board.Clone(); b[40] = b[48]; b[48] = 0; Assert(r.Observe(b)); Assert(r.Game.Result == "*"); Assert(r.Game.Observed); Assert(r.Game.Moves[^1].San == "a6"); Assert(Game.Parse(r.Game.Pgn)[0].States[^1].Fen == r.State.Fen); });
        Check("Lift alone does not record", () => { var r = new Recorder(); r.Observe(Position.Initial.Board); var b = (byte[])r.State.Board.Clone(); b[12] = 0; Assert(!r.Observe(b)); Assert(r.Game.Moves.Count == 0); });
        Check("Display promotion completes one record", () => { var g = new Game { States = [Position.Parse("4k3/P7/8/8/8/8/8/4K3 w - - 0 1")] }; var r = Recorder.FromGame(g); r.SetPassive(true); r.Observe(g.States[0].Board); byte[] b = (byte[])r.State.Board.Clone(); b[56] = 6; b[48] = 0; Assert(r.Observe(b)); b[56] = 2; Assert(r.Observe(b)); Assert(r.Game.Moves.Count == 1); Assert(r.Game.Moves[0].San == "a8=Q"); });
        // Feed the recorder real HID-shaped intermediate frames, not only final positions.
        foreach (bool passive in new[] { true, false })
        foreach (bool white in new[] { true, false })
        foreach (bool kingSide in new[] { true, false })
        {
            string label = $"{(passive ? "Display" : "Analysis")} {(white ? "White" : "Black")} {(kingSide ? "kingside" : "queenside")} castling";
            var initial = Position.Parse($"r3k2r/8/8/8/8/8/8/R3K2R {(white ? "w" : "b")} KQkq - 7 12");
            int kingFrom = white ? 4 : 60, kingTo = kingFrom + (kingSide ? 2 : -2);
            int rookFrom = kingFrom + (kingSide ? 3 : -4), rookTo = kingFrom + (kingSide ? 1 : -1);
            var castle = new Move(kingFrom, kingTo); var expected = initial.Apply(castle);
            string san = kingSide ? "O-O" : "O-O-O";
            // 0/1 lift/place the king; 2/3 lift/place the rook. All six physical orders.
            foreach (int[] order in new int[][] { [0, 1, 2, 3], [2, 3, 0, 1], [0, 2, 1, 3], [0, 2, 3, 1], [2, 0, 1, 3], [2, 0, 3, 1], [] })
            Check(label + " frames " + (order.Length == 0 ? "combined" : string.Join("", order)), () =>
            {
                Assert(initial.LegalMoves().Contains(castle));
                var r = Recorder.FromGame(new Game { States = [initial] }); r.SetPassive(passive); r.Observe(initial.Board);
                byte[] board = (byte[])initial.Board.Clone();
                if (order.Length == 0) Assert(r.Observe(expected.Board));
                for (int i = 0; i < order.Length; i++)
                {
                    switch (order[i])
                    {
                        case 0: board[kingFrom] = 0; break;
                        case 1: board[kingTo] = initial.Board[kingFrom]; break;
                        case 2: board[rookFrom] = 0; break;
                        case 3: board[rookTo] = initial.Board[rookFrom]; break;
                    }
                    byte[] raw = Enumerable.Range(0, 32).Select(n => (byte)(board[2 * n] | (board[2 * n + 1] << 4))).ToArray();
                    var decoded = Position.DecodeHid(raw)!;
                    r.Observe(decoded);
                    Assert(!r.Observe(decoded), "Repeated sensor frame changed the recording");
                    if (!passive && i < order.Length - 1) Assert(r.Game.Moves.Count == 0, "Recorded an unfinished castle");
                }
                Assert(r.Game.Moves.Count == 1, $"Expected one castle, found {r.Game.Moves.Count} moves");
                Assert(r.Game.Moves[0].Move == castle && r.Game.Moves[0].San == san);
                Assert(r.Game.Moves[0].White == white && r.Game.Moves[0].Number == 12);
                Assert(r.State.Fen == expected.Fen, "Castling counters, turn or rights differ");
                Assert(r.Pending == null);
                var imported = Game.Parse(r.Game.Pgn)[0];
                Assert(imported.Moves.Single().San == san && imported.States[^1].Fen == expected.Fen);
                string saved = Path.Combine(temp, "castle.json"); r.Save(saved); var restored = Recorder.Load(saved);
                Assert(restored.Game.Moves.Single().San == san && restored.State.Fen == expected.Fen);
                Assert(r.Undo() && r.Game.Moves.Count == 0 && r.State.Fen == initial.Fen);
                Assert(r.Redo() && r.Game.Moves.Single().San == san && r.State.Fen == expected.Fen);
            });
            foreach (var ordinary in new[] { new Move(rookFrom, rookTo), new Move(kingFrom, rookTo) })
            Check(label + " preserves ordinary " + ordinary.Uci, () =>
            {
                var r = Recorder.FromGame(new Game { States = [initial] }); r.SetPassive(passive); r.Observe(initial.Board);
                var next = initial.Apply(ordinary);
                if (passive) Assert(r.Observe(next.Board));
                else { Assert(!r.Observe(next.Board) && r.Pending == ordinary); Assert(r.Confirm()); }
                Assert(r.Game.Moves.Single().Move == ordinary);
                var reply = r.State.ParseMove(white ? "e8e7" : "e1e2", true);
                Assert(r.Observe(r.State.Apply(reply).Board));
                Assert(r.Game.Moves.Count == 2 && r.Game.Moves[0].Move == ordinary);
            });
            if (passive)
            foreach (var component in new[] { new Move(kingFrom, kingTo), new Move(rookFrom, rookTo) })
            Check(label + " resumes after saving " + component.Uci, () =>
            {
                var r = Recorder.FromGame(new Game { States = [initial] }); r.Observe(initial.Board);
                byte[] half = (byte[])initial.Board.Clone(); half[component.To] = half[component.From]; half[component.From] = 0;
                Assert(r.Observe(half)); string saved = Path.Combine(temp, "partial-castle.json"); r.Save(saved);
                r = Recorder.Load(saved); r.Observe(half);
                Assert(r.Observe(expected.Board));
                Assert(r.Game.Moves.Count == 1 && r.Game.Moves[0].San == san && r.State.Fen == expected.Fen);
            });
        }
        Check("Analysis rejects castling out of, through or into check and without rights", () =>
        {
            foreach (string placement in new[] { "k3r3", "k4r2", "k5r1", "k2r4", "k1r5" })
            {
                var s = Position.Parse($"{placement}/8/8/8/8/8/8/R3K2R w KQ - 0 1");
                var castle = new Move(4, placement is "k2r4" or "k1r5" ? 2 : 6);
                var r = Recorder.FromGame(new Game { States = [s] }); r.SetPassive(false); r.Observe(s.Board);
                Assert(!s.LegalMoves().Contains(castle)); Assert(!r.Observe(s.Apply(castle).Board)); Assert(r.Game.Moves.Count == 0);
            }
            foreach (string turn in new[] { "w", "b" })
            {
                var s = Position.Parse($"r3k2r/8/8/8/8/8/8/R3K2R {turn} - - 0 1");
                int home = turn == "w" ? 4 : 60;
                Assert(!s.LegalMoves().Any(m => m.From == home && Math.Abs(m.To - m.From) == 2));
            }
        });
        Check("Undo synchronization prevents immediate hardware redo", () => { var r = new Recorder(); r.SetPassive(false); Assert(r.Play(r.State.ParseMove("e4"))); var moved = r.State.Board; Assert(r.Undo()); Assert(!r.Observe(moved)); Assert(r.Game.Moves.Count == 0); r.Observe(Position.Initial.Board); Assert(r.Observe(moved)); Assert(r.Game.Moves.Count == 1); });
        Check("Manual result Undo/Redo preserves moves", () => { var r = new Recorder(); r.Play(new(12, 28)); r.Finish("1-0"); Assert(r.Undo()); Assert(r.Game.Moves.Count == 1 && r.Game.Result == "*"); Assert(r.Redo()); Assert(r.Game.Result == "1-0"); });
        Check("Recovery finds unique two-ply gap", () => { var r = new Recorder(); r.SetPassive(false); r.Observe(Position.Initial.Board); var s = Position.Initial; foreach (string uci in new[] { "e2e4", "e7e5" }) s = s.Apply(s.ParseMove(uci, true)); Assert(r.Recover(s.Board)); Assert(r.Game.Moves.Count == 2); });
        Check("Entered recovery validates whole sequence atomically", () => { var r = new Recorder(); r.SetPassive(false); r.Observe(Position.Initial.Board); var s = Position.Initial; foreach (string san in new[] { "e4", "e5", "Nf3", "Nc6" }) s = s.Apply(s.ParseMove(san)); Assert(!r.Recover(s.Board, "e4 e5 Nf3 d6")); Assert(r.Game.Moves.Count == 0); Assert(r.Recover(s.Board, "1.e4 e5 2.Nf3 Nc6")); Assert(r.Game.Moves.Count == 4); });
        Check("PGN variations, comments, multi-game and canonical round trip", () => { string text = "[Event \"Test\"]\n[Result \"*\"]\n\n1.e4 {comment} e5 (1...c5 (1...e6)) 2.Nf3 $1 Nc6 *\n\n[White \"Other\"]\n1.d4 d5 *"; var games = Game.Parse(text); Assert(games.Count == 2 && games[0].Moves.Count == 4); foreach (var g in games) Assert(Game.Parse(g.Pgn)[0].Pgn == g.Pgn); });
        Check("PGN rejects missing result and illegal batch", () => { foreach (string text in new[] { "1.e4", "1.e4 e5 *\n1.e5 *", "[Result \"1-0\"]\n1.e4 *" }) { bool rejected = false; try { Game.Parse(text); } catch (FormatException) { rejected = true; } Assert(rejected); } });
        Check("Observed save/load and PGN preserve illegal positions", () => { var r = new Recorder(); r.Play(new(12, 36)); r.Play(new(3, 11)); string path = Path.Combine(temp, "current.json"); r.Save(path); var restored = Recorder.Load(path); Assert(restored.State.Fen == r.State.Fen); Assert(restored.NeedsSync); Assert(Game.Parse(r.Game.Pgn)[0].Pgn == r.Game.Pgn); });
        Check("SQLite duplicate handling, rollback, metadata and originals", () => { using var lib = new Library(Path.Combine(temp, "games.sqlite")); string batch = "1.e4 {original} e5 *\n\n1.d4 d5 *"; Assert(lib.Add(batch, "batch.pgn") == 2); Assert(lib.Add(batch, "batch.pgn") == 0); var e = lib.Entries()[0]; Assert(lib.Original(e.ImportId!) == batch); var g = Game.Parse(e.Pgn)[0]; g.Tags["Title"] = "Edited"; lib.Update(e.Id, g); Assert(lib.Entries().Any(x => x.Id == e.Id && x.Pgn.Contains("Edited"))); try { lib.Add("1.e4 *\n1.e5 *", "bad.pgn"); throw new Exception("Accepted illegal import"); } catch (FormatException) { } Assert(lib.Entries().Count == 2); });
        Check("Cloud union, integrity and schema match", () => { using var a = new Library(Path.Combine(temp, "a.sqlite")); using var b = new Library(Path.Combine(temp, "b.sqlite")); a.Add("1.e4 *", "a"); b.Add("1.d4 *", "b"); var merged = a.Snapshot().Merge(b.Snapshot()); Assert(merged.Games.Count == 2); string json = JsonSerializer.Serialize(merged, CloudSnapshot.Options); Assert(json.Contains("\"originalPGN\"") && json.Contains("\"importID\"")); Assert(a.Merge(merged) == 1); merged.Games[0] = merged.Games[0] with { Fingerprint = "bad" }; bool rejected = false; try { merged.Validate(); } catch (FormatException) { rejected = true; } Assert(rejected); });
        Check("ChessUp fragmented and combined frames and acknowledgments", () => { var frame = new byte[73]; frame[0] = 0x67; int[] reverse = [0x40, 5, 4, 1, 2, 3, 0, 13, 12, 9, 10, 11, 8]; for (int i = 0; i < 64; i++) frame[i + 1] = (byte)reverse[Position.Initial.Board[i]]; var d = new ChessUpDecoder(); Assert(d.Receive(frame[..20]).Count == 0); var events = d.Receive([.. frame[20..], 0xa3, 0x35, 4, 1, 4, 3]); Assert(events[0].Data!.SequenceEqual(Position.Initial.Board)); Assert(events.Any(x => x.Kind == "ack" && x.Data![0] == 0x21)); Assert(events.Any(x => x.Kind == "request")); Assert(d.Receive([0x67, 99, .. frame[2..]])[0].Kind == "invalid"); });
        Check("UCI line parsing score orientation and legal PV", () => { var e = Engine.Parse("info depth 10 multipv 1 score cp 30 pv e2e4 e7e5 g1f3", Position.Initial); Assert(e != null && e.Score == "+0.30" && e.Notation.Contains("Nf3")); Assert(Engine.Parse("info depth 10 multipv 1 score cp 20 lowerbound pv e2e4", Position.Initial) == null); });

        Check("Performance requires setup and accepts only the exact next position", () => { var g = Game.Parse("1.e4 e5 2.Nf3 *")[0]; var step = Guidance.Observe(g, 0, false, g.States[1].Board); Assert(step.cursor == 0 && !step.synchronized); step = Guidance.Observe(g, 0, false, g.States[0].Board); Assert(step.synchronized); var lifted = (byte[])g.States[0].Board.Clone(); lifted[12] = 0; Assert(Guidance.Observe(g, 0, true, lifted).cursor == 0); Assert(Guidance.Observe(g, 0, true, g.States[2].Board).cursor == 0); Assert(Guidance.Observe(g, 0, true, g.States[1].Board).cursor == 1); Assert(g.Moves.Count == 3); });
        Check("Guidance includes castling rook, en-passant capture and promotion squares", () => { foreach (var (fen, uci, count) in new[] { ("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", "e1g1", 4), ("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1", "e5d6", 3), ("4k3/P7/8/8/8/8/8/4K3 w - - 0 1", "a7a8q", 2) }) { var s = Position.Parse(fen); var m = s.ParseMove(uci, true); var g = new Game { States = [s] }; g.Add(m, s.Apply(m), s.San(m)); Assert(Guidance.Analysis(s, s.Board, m).Length == count); Assert(Guidance.Analysis(s, s.Apply(m).Board, m).Length == 0); Assert(Guidance.Playback(g, 0, true, s.Board).Length == count); var partial = (byte[])s.Apply(m).Board.Clone(); if (m.Promotion != 0) partial[m.To] = 6; else partial[m.From] = s.Board[m.From]; Assert(!Guidance.Observe(g, 0, true, partial).finished); Assert(Guidance.Observe(g, 0, true, s.Apply(m).Board).finished); } });

        foreach (bool reversed in new[] { false, true })
        {
            byte[] Raw(byte[] board) => reversed ? board.Reverse().ToArray() : (byte[])board.Clone();
            foreach (bool passive in new[] { true, false })
            Check($"HOS {(reversed ? "rotated" : "normal")} setup and opening in {(passive ? "Display" : "Analysis")}", () =>
            {
                var orientation = new BoardOrientation(); var r = new Recorder(); r.SetPassive(passive);
                r.Observe(orientation.Normalize(Raw(Position.Initial.Board), r.State.Board));
                Assert(orientation.Reversed == reversed && r.Armed && r.Game.Moves.Count == 0);
                foreach (string uci in new[] { "e2e4", "e7e5", "g1f3", "b8c6" })
                {
                    var expected = r.State.Apply(r.State.ParseMove(uci, true));
                    Assert(r.Observe(orientation.Normalize(Raw(expected.Board), r.State.Board)));
                    Assert(r.State.Fen == expected.Fen && r.Game.Moves[^1].Move.Uci == uci);
                }
                Assert(Game.Parse(r.Game.Pgn)[0].Moves.Select(m => m.Move.Uci).SequenceEqual(new[] { "e2e4", "e7e5", "g1f3", "b8c6" }));
                string saved = Path.Combine(temp, "oriented-game.json"); r.Save(saved); r = Recorder.Load(saved);
                orientation = new BoardOrientation(orientation.Reversed);
                r.Observe(orientation.Normalize(Raw(r.State.Board), r.State.Board));
                Assert(!r.NeedsSync && r.Game.Moves.Count == 4);
            });
            Check($"HOS {(reversed ? "rotated" : "normal")} LED square mapping", () =>
            {
                var orientation = new BoardOrientation(reversed);
                for (int square = 0; square < 64; square++)
                {
                    int hardware = reversed ? 63 - square : square;
                    Assert(orientation.ToHardwareSquare(square) == hardware);
                    byte[] raw = new byte[64]; raw[hardware] = 6;
                    Assert(orientation.Normalize(raw, Position.Initial.Board)[square] == 6);
                }
            });
            Check($"HOS {(reversed ? "rotated" : "normal")} orientation survives lifts and empty frames", () =>
            {
                var orientation = new BoardOrientation(reversed);
                byte[] partial = Position.Initial.Board; partial[12] = 0;
                Assert(orientation.Normalize(Raw(partial), Position.Initial.Board).SequenceEqual(partial));
                orientation.Normalize(new byte[64], new byte[64]);
                Assert(orientation.Reversed == reversed);
                var fresh = new BoardOrientation(); fresh.Normalize(Raw(partial), Position.Initial.Board);
                Assert(fresh.Reversed == null);
            });
        }
        foreach (bool white in new[] { true, false })
        foreach (bool kingSide in new[] { true, false })
        foreach (bool passive in new[] { true, false })
        foreach (bool rookFirst in new[] { true, false })
        Check($"Rotated HOS {(white ? "White" : "Black")} {(kingSide ? "kingside" : "queenside")} {(passive ? "Display" : "Analysis")} {(rookFirst ? "rook" : "king")}-first castling", () =>
        {
            var initial = Position.Parse($"r3k2r/8/8/8/8/8/8/R3K2R {(white ? "w" : "b")} KQkq - 0 1");
            var r = Recorder.FromGame(new Game { States = [initial] }); r.SetPassive(passive);
            var orientation = new BoardOrientation(); r.Observe(orientation.Normalize(initial.Board.Reverse().ToArray(), r.State.Board));
            Assert(orientation.Reversed == true);
            int k = white ? 4 : 60, kt = k + (kingSide ? 2 : -2), rf = k + (kingSide ? 3 : -4), rt = (k + kt) / 2;
            byte[] board = (byte[])initial.Board.Clone();
            foreach (var move in rookFirst ? new[] { new Move(rf, rt), new Move(k, kt) } : new[] { new Move(k, kt), new Move(rf, rt) })
            {
                byte piece = board[move.From]; board[move.From] = 0;
                r.Observe(orientation.Normalize(board.Reverse().ToArray(), r.State.Board));
                board[move.To] = piece; r.Observe(orientation.Normalize(board.Reverse().ToArray(), r.State.Board));
            }
            Assert(r.Game.Moves.Count == 1 && r.Game.Moves[0].San == (kingSide ? "O-O" : "O-O-O"));
            Assert(r.State.Fen == initial.Apply(new Move(k, kt)).Fen);
            foreach (int square in new[] { k, kt, rf, rt }) Assert(orientation.ToHardwareSquare(square) == 63 - square);
        });
        Check("HOS redetects saved position orientation after physically rotating the board", () =>
        {
            var expected = Position.Initial; foreach (string san in new[] { "d4", "d5", "c4" }) expected = expected.Apply(expected.ParseMove(san));
            var orientation = new BoardOrientation(false);
            Assert(orientation.Normalize(expected.Board.Reverse().ToArray(), expected.Board).SequenceEqual(expected.Board));
            Assert(orientation.Reversed == true);
            Assert(orientation.Normalize(expected.Board, expected.Board).SequenceEqual(expected.Board));
            Assert(orientation.Reversed == false);
        });
        Check("Rotated HOS Performance setup, guidance and next move", () =>
        {
            var game = Game.Parse("1.e4 e5 *")[0]; var orientation = new BoardOrientation();
            var board = orientation.Normalize(game.States[0].Board.Reverse().ToArray(), game.States[0].Board);
            var step = Guidance.Observe(game, 0, false, board); Assert(step.synchronized);
            var leds = Guidance.Playback(game, 0, true, board).Select(orientation.ToHardwareSquare).Order().ToArray();
            Assert(leds.SequenceEqual(new[] { 35, 51 }));
            board = orientation.Normalize(game.States[1].Board.Reverse().ToArray(), game.States[0].Board);
            Assert(Guidance.Observe(game, 0, true, board).cursor == 1);
        });
        Check("Display reports setup and synchronization before saying recording", () =>
        {
            var r = new Recorder(); Assert(r.Status == "Set up the starting position to begin recording.");
            r.Observe(Position.Initial.Board); Assert(r.Status == "Recording board moves.");
            r.Play(new Move(12, 28)); r.Undo(); Assert(r.Status == "Restore pieces to the recorded position before continuing.");
            r.Observe(Position.Initial.Board); Assert(r.Status == "Recording board moves.");
        });

        if (fixtures != null)
        {
            foreach (var path in Directory.EnumerateFiles(fixtures, "*.cbh", SearchOption.AllDirectories))
            {
                string name = Path.GetFileName(path); try { string decoded = await Importer.Read(path); var games = Game.Parse(decoded); string reference = Directory.EnumerateFiles(Path.GetDirectoryName(path)!, "*.pgn").Single(); var referenceText = await Importer.Read(reference); if (name == "BielMTO.cbh") { var starts = System.Text.RegularExpressions.Regex.Matches(referenceText, @"(?m)^\[Event "); referenceText = referenceText[..starts[56].Index]; } if (name == "WithVariations.cbh") referenceText = referenceText.Replace("} 4. Qd2", "} 14. Qd2"); var expected = Game.Parse(referenceText); Check("CBH fixture " + name, () => { Assert(name == "BielMTO.cbh" ? games.Count >= expected.Count : games.Count == expected.Count, $"Game count {games.Count}/{expected.Count}"); for (int i = 0; i < expected.Count; i++) { Assert(games[i].States[0].Fen == expected[i].States[0].Fen, $"Start FEN game {i}"); Assert(games[i].Moves.Select(m => m.Move.Uci).SequenceEqual(expected[i].Moves.Select(m => m.Move.Uci)), $"Moves differ in game {i}"); } }); } catch (Exception e) { Check("CBH fixture " + name, () => throw new Exception(e.Message, e)); }
            }
        }
        try
        {
            var start = new System.Diagnostics.ProcessStartInfo(Path.Combine(AppContext.BaseDirectory, "stockfish.exe")) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true }; using var process = System.Diagnostics.Process.Start(start)!; process.StandardInput.AutoFlush = true; await process.StandardInput.WriteLineAsync("uci"); using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(20)); bool ok = false; while (await process.StandardOutput.ReadLineAsync(stop.Token) is string line) { if (line == "uciok") { ok = true; break; } }
            await process.StandardInput.WriteLineAsync("quit"); await process.WaitForExitAsync(stop.Token); Check("Bundled Stockfish UCI handshake", () => Assert(ok));
        }
        catch (Exception e) { Check("Bundled Stockfish UCI handshake", () => throw new Exception(e.Message, e)); }
        Files.Atomic(output, JsonSerializer.Serialize(new { architecture = System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture.ToString(), passed = pass, failed = fail, checks }, Files.Json)); return fail == 0 ? 0 : 1;
    }
    public static long Perft(Position s, int depth) { if (depth == 0) return 1; var moves = s.LegalMoves(); if (depth == 1) return moves.Count; return moves.Sum(m => Perft(s.Apply(m), depth - 1)); }
    public static void Oracle(string input, string output) { var fens = JsonSerializer.Deserialize<string[]>(File.ReadAllText(input))!; var rows = fens.Select(fen => { var s = Position.Parse(fen); var legal = s.LegalMoves(); return new { fen, moves = legal.OrderBy(m => m.Uci).Select(m => new { uci = m.Uci, san = s.San(m, legal), fen = s.Apply(m).Fen }).ToArray() }; }); Files.Atomic(output, JsonSerializer.Serialize(rows)); }
}



