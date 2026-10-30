namespace HOS;

// Pure playback reconciliation shared by UI and physical-move regression checks.
// Call Observe only after the transport's settling interval.
public static class Guidance
{
    public static (int cursor, bool synchronized, bool finished) Observe(Game game, int cursor, bool synchronized, byte[] physical)
    {
        if (cursor >= game.Moves.Count) return (cursor, synchronized, true);
        if (!synchronized) return (cursor, physical.SequenceEqual(game.States[cursor].Board), false);
        if (physical.SequenceEqual(game.States[cursor + 1].Board)) cursor++;
        return (cursor, true, cursor >= game.Moves.Count);
    }
    public static int[] Playback(Game game, int cursor, bool synchronized, byte[] physical)
    {
        if (cursor >= game.Moves.Count) return [];
        var expected = game.States[synchronized ? cursor + 1 : cursor].Board;
        return Enumerable.Range(0, 64).Where(i => physical[i] != expected[i] || (synchronized && game.States[cursor].Board[i] != expected[i])).ToArray();
    }
    public static int[] Analysis(Position state, byte[]? physical, Move? move)
    {
        if (physical == null || !physical.SequenceEqual(state.Board) || move == null || !state.LegalMoves().Contains(move.Value)) return [];
        var next = state.Apply(move.Value); return Enumerable.Range(0, 64).Where(i => state.Board[i] != next.Board[i]).ToArray();
    }
}

