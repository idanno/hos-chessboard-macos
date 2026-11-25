namespace HOS;

// HOS USB indexes physical squares. Keep chess coordinates independent of which
// end holds the white pieces; the display's Flip board option remains separate.
public sealed class BoardOrientation(bool? reversed = null)
{
    public bool? Reversed { get; private set; } = reversed;
    public byte[] Normalize(byte[] raw, byte[] expected)
    {
        if (raw.Length != 64 || expected.Length != 64) throw new ArgumentException("Expected 64 squares.");
        var rotated = raw.Reverse().ToArray();
        bool normal = raw.SequenceEqual(expected), reverse = rotated.SequenceEqual(expected);
        // A partial or rotationally symmetric position cannot establish orientation.
        if (normal != reverse) Reversed = reverse;
        return Reversed == true ? rotated : (byte[])raw.Clone();
    }
    public int ToHardwareSquare(int square)
    {
        if (square is < 0 or > 63) throw new ArgumentOutOfRangeException(nameof(square));
        return Reversed == true ? 63 - square : square;
    }
}
