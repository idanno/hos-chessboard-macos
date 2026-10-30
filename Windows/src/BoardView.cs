using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Automation.Peers;
using System.Windows.Automation;
namespace HOS;

public sealed class BoardView : FrameworkElement
{
    public byte[] Board { get; set; } = Position.Initial.Board;
    public bool Flipped { get; set; }
    public bool Assistance { get; set; }
    public bool AllowMoves { get; set; } = true;
    public Position? Rules { get; set; }
    public int[] Guidance { get; set; } = [];
    public List<(int from, int to, bool red)> Arrows { get; } = [];
    public Move? Suggestion { get; set; }
    public EngineLine[] AnalysisMarks { get; set; } = [];
    public event Action<int, int>? MoveRequested;
    int selected = -1, down = -1, rightDown = -1; bool rightRed;
    static readonly Typeface Pieces = new("Segoe UI Symbol");
    static readonly Typeface Labels = new("Segoe UI");
    double Cell => Math.Min(ActualWidth, ActualHeight) / 8;
    public BoardView() { Focusable = true; Cursor = Cursors.Hand; MinWidth = 240; MinHeight = 240; }
    protected override AutomationPeer OnCreateAutomationPeer() => new FrameworkElementAutomationPeer(this);
    public void ResetMarks() { selected = -1; Arrows.Clear(); InvalidateVisual(); }
    Point Center(int square) { int x = square % 8, y = 7 - square / 8; if (Flipped) { x = 7 - x; y = 7 - y; } return new((x + .5) * Cell, (y + .5) * Cell); }
    int SquareAt(Point p) { double size = Cell; if (size <= 0 || p.X < 0 || p.Y < 0 || p.X >= size * 8 || p.Y >= size * 8) return -1; int x = (int)(p.X / size), y = (int)(p.Y / size); return Flipped ? y * 8 + 7 - x : (7 - y) * 8 + x; }
    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc); double c = Cell; if (c <= 0) return; double dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        for (int i = 0; i < 64; i++)
        {
            Point center = Center(i); var rect = new Rect(center.X - c / 2, center.Y - c / 2, c, c);
            var light = new SolidColorBrush(Color.FromRgb(237, 226, 203)); var dark = new SolidColorBrush(Color.FromRgb(113, 143, 115)); bool isLight = (i % 8 + i / 8) % 2 == 1; dc.DrawRectangle(isLight ? light : dark, null, rect);
            if (Assistance && Guidance.Contains(i)) dc.DrawRectangle(new SolidColorBrush(Color.FromArgb(130, 244, 185, 63)), null, rect);
            if (selected == i) dc.DrawRectangle(new SolidColorBrush(Color.FromArgb(80, 30, 70, 140)), new Pen(Brushes.SteelBlue, 3), rect);
            if (Assistance && selected >= 0 && Rules != null && Rules.LegalMoves().Any(m => m.From == selected && m.To == i)) dc.DrawEllipse(new SolidColorBrush(Color.FromArgb(110, 25, 55, 35)), null, center, c * .10, c * .10);
            byte piece = Board[i]; if (piece != 0) { string glyph = "♚♛♜♞♝♟"[(piece - 1) % 6].ToString(); var text = new FormattedText(glyph, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, Pieces, c * .76, Brushes.Black, dpi); var geo = text.BuildGeometry(new Point(center.X - text.Width / 2, center.Y - text.Height / 2 - c * .015)); dc.DrawGeometry(piece <= 6 ? Brushes.Ivory : new SolidColorBrush(Color.FromRgb(28, 36, 32)), new Pen(piece <= 6 ? Brushes.DarkSlateGray : Brushes.Ivory, c * .013), geo); }
            if (Assistance) foreach (var line in AnalysisMarks.Where(line => line.First.From == i || line.First.To == i))
            {
                double inset = line.Rank == 1 ? 2 : 7; var outline = rect; outline.Inflate(-inset, -inset); var ink = line.Rank == 1 ? Brushes.ForestGreen : Brushes.Crimson; dc.DrawRectangle(null, new Pen(ink, 3), outline);
                var badge = new Point(line.Rank == 1 ? rect.Left + 12 : rect.Right - 12, rect.Top + 12); dc.DrawEllipse(ink, null, badge, 9, 9); var label = new FormattedText(line.Rank.ToString(), CultureInfo.InvariantCulture, FlowDirection.LeftToRight, Labels, 11, Brushes.White, dpi); dc.DrawText(label, new Point(badge.X - label.Width / 2, badge.Y - label.Height / 2));
            }
            int displayX = (int)Math.Round(center.X / c - .5), displayY = (int)Math.Round(center.Y / c - .5);
            if (displayX == 0) DrawLabel((i / 8 + 1).ToString(), new Point(rect.X + 3, rect.Y + 1));
            if (displayY == 7) DrawLabel(((char)('a' + i % 8)).ToString(), new Point(rect.Right - c * .14, rect.Bottom - c * .22));
            void DrawLabel(string label, Point at) { var t = new FormattedText(label, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, Labels, Math.Max(10, c * .16), isLight ? Brushes.DarkSlateGray : Brushes.White, dpi); dc.DrawText(t, at); }
        }
        if (Assistance) { if (Suggestion is Move m) DrawArrow(m.From, m.To, false, .40); foreach (var a in Arrows) DrawArrow(a.from, a.to, a.red, .65); }
        AutomationProperties.SetName(this, "Chessboard " + new Position(Board).Placement);
        void DrawArrow(int from, int to, bool red, double alpha) { Point a = Center(from), b = Center(to); Vector v = b - a; if (v.Length < 1) return; v.Normalize(); Point end = b - v * c * .10; var brush = new SolidColorBrush(red ? Color.FromArgb((byte)(255 * alpha), 210, 45, 50) : Color.FromArgb((byte)(255 * alpha), 25, 130, 60)); dc.DrawLine(new Pen(brush, c * .13) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, a, end - v * c * .20); Vector side = new(-v.Y, v.X); var g = new StreamGeometry(); using (var ctx = g.Open()) { ctx.BeginFigure(end, true, true); ctx.LineTo(end - v * c * .38 + side * c * .22, true, false); ctx.LineTo(end - v * c * .38 - side * c * .22, true, false); } dc.DrawGeometry(brush, null, g); }
    }
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e) { Focus(); if (!AllowMoves) return; down = SquareAt(e.GetPosition(this)); CaptureMouse(); e.Handled = true; }
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        if (!AllowMoves) return; int to = SquareAt(e.GetPosition(this)); ReleaseMouseCapture(); if (down < 0 || to < 0) { down = -1; return; }
        if (down != to) { MoveRequested?.Invoke(down, to); selected = -1; }
        else if (selected >= 0 && selected != to) { MoveRequested?.Invoke(selected, to); selected = -1; }
        else selected = Board[to] != 0 ? to : -1; down = -1; InvalidateVisual(); e.Handled = true;
    }
    protected override void OnMouseRightButtonDown(MouseButtonEventArgs e) { if (!Assistance) return; rightDown = SquareAt(e.GetPosition(this)); rightRed = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift); CaptureMouse(); e.Handled = true; }
    protected override void OnMouseRightButtonUp(MouseButtonEventArgs e) { if (!Assistance) return; int to = SquareAt(e.GetPosition(this)); ReleaseMouseCapture(); if (rightDown >= 0 && to >= 0 && rightDown != to) { var arrow = (rightDown, to, rightRed); if (!Arrows.Remove(arrow)) Arrows.Add(arrow); } rightDown = -1; InvalidateVisual(); e.Handled = true; }
}

