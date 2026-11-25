using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using System.Windows.Data;
using Microsoft.Win32;
using System.Text.Json;
using System.Diagnostics;
using System.Runtime.InteropServices;
namespace HOS;

public sealed class MainWindow : Window
{
    readonly BoardView board = new() { Width = 600, Height = 600 };
    readonly ComboBox modes = new() { ItemsSource = new[] { "Display", "Analysis", "Performance" }, SelectedIndex = 0, MinWidth = 130 };
    readonly ComboBox connections = new() { ItemsSource = new[] { "HOS USB", "ChessUp Bluetooth" }, MinWidth = 160, SelectedIndex = 0 };
    readonly ComboBox sources = new() { MinWidth = 200, MaxWidth = 420 };
    readonly TextBlock connectionLabel = new(), status = new(), heading = new(), engineLabel = new();
    readonly TextBox pgn = new() { IsReadOnly = true, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, FontFamily = new FontFamily("Consolas"), FontSize = 13, BorderThickness = new(0), Padding = new(12) };
    readonly DataGrid scores = new() { AutoGenerateColumns = false, IsReadOnly = true, CanUserAddRows = false, CanUserDeleteRows = false, HeadersVisibility = DataGridHeadersVisibility.Column, SelectionMode = DataGridSelectionMode.Single, GridLinesVisibility = DataGridGridLinesVisibility.Horizontal, RowHeight = 31 };
    readonly ListBox engineLines = new() { BorderThickness = new(0), MinHeight = 65, MaxHeight = 110 };
    readonly WrapPanel annotationControls = new();
    readonly StackPanel enginePane = new(), studyControls = new();
    readonly Button guide = new() { Content = "Start guidance" }, undo = new() { Content = "Undo" }, redo = new() { Content = "Redo" }, confirm = new() { Content = "Confirm move" };
    readonly Button recover = new() { Content = "Recover missed moves" }, enterMissing = new() { Content = "Enter missing moves…" };
    readonly List<Game> studies = [];
    readonly Engine engine = new(); readonly ComboBox ledChoice = new() { ItemsSource = new[] { "LEDs off", "Best move LEDs", "Second move LEDs" }, SelectedIndex = 1 }; List<EngineLine> analysisLines = []; string lightKey = ""; readonly HashSet<Game> variations = [];
    readonly DispatcherTimer settling = new() { Interval = TimeSpan.FromMilliseconds(450) };
    readonly Library library;
    Recorder recorder = new();
    BoardOrientation hosOrientation = new();
    IBoard? transport; CancellationTokenSource? boardStop, ledStop; Task? boardTask;
    byte[]? physical, pending;
    int boardGeneration, cursor;
    bool connected, initializing = true, refreshing, closing, running, synchronized;
    bool saveBlocked;
    readonly string sessionFile = Path.Combine(Files.DataDirectory, "current-game.json");
    readonly string prefsFile = Path.Combine(Files.DataDirectory, "preferences.json");
    string mode => "Display Analysis Performance".Split(' ')[modes.SelectedIndex];
    bool IsStudy => mode != "Display" && sources.SelectedIndex > 0 && sources.SelectedIndex <= studies.Count;
    Game? Study => IsStudy ? studies[sources.SelectedIndex - 1] : null;
    Position Shown => Study is Game g ? g.States[Math.Clamp(cursor, 0, g.Moves.Count)] : recorder.State;
    Game Current => Study ?? recorder.Game;
    public MainWindow()
    {
        Title = "HOS Board for Windows"; Width = 1220; Height = 850; MinWidth = 950; MinHeight = 720; WindowStartupLocation = WindowStartupLocation.CenterScreen; FontFamily = new FontFamily("Segoe UI"); FontSize = 14; Background = new SolidColorBrush(Color.FromRgb(247, 246, 242));
        Directory.CreateDirectory(Files.DataDirectory); library = new(Path.Combine(Files.DataDirectory, "games.sqlite"));
        string? loadError = null; try { if (File.Exists(sessionFile)) recorder = Recorder.Load(sessionFile); } catch (Exception e) { saveBlocked = true; loadError = "Your saved recording could not be opened. It has been preserved. " + e.Message; }
        recorder.SetPassive(true); try { if (File.Exists(prefsFile)) { using var doc = JsonDocument.Parse(File.ReadAllText(prefsFile)); board.Flipped = doc.RootElement.GetProperty("flipped").GetBoolean(); connections.SelectedIndex = doc.RootElement.GetProperty("connection").GetInt32() == 1 ? 1 : 0; if (doc.RootElement.TryGetProperty("hosReversed", out var orientation) && orientation.ValueKind is JsonValueKind.True or JsonValueKind.False) hosOrientation = new(orientation.GetBoolean()); } } catch { }
        BuildLayout(); sources.Items.Add("Live recording"); sources.SelectedIndex = 0;
        settling.Tick += (s, e) => { settling.Stop(); if (pending != null) Settled(pending); pending = null; };
        modes.SelectionChanged += (s, e) => { if (initializing) return; Pause(); settling.Stop(); pending = null; board.ResetMarks(); recorder.SetPassive(mode == "Display"); if (physical != null && !IsStudy && mode != "Performance") recorder.Observe(physical); Refresh(); };
        sources.SelectionChanged += (s, e) => { if (initializing) return; Pause(); cursor = 0; recorder.Synchronize(); settling.Stop(); pending = null; board.ResetMarks(); Refresh(); };
        connections.SelectionChanged += async (s, e) => { if (!initializing) { SavePrefs(); await Connect(); } };
        board.MoveRequested += OnMove; ledChoice.SelectionChanged += (s, e) => { if (!initializing) UpdateLights(); };
        scores.PreviewMouseLeftButtonUp += (s, e) => { if (!refreshing && IsStudy && scores.SelectedItem is ScoreRow row) { int ply = scores.CurrentColumn?.DisplayIndex == 2 ? row.BlackPly : row.WhitePly; if (ply > 0) Seek(ply); } };
        engine.Updated += (updateGeneration, message, lines) => { Dispatcher.BeginInvoke(() => { if (mode != "Analysis" || updateGeneration != engine.Generation) return; engineLabel.Text = message; engineLines.ItemsSource = lines; analysisLines = lines; board.AnalysisMarks = lines.ToArray(); UpdateLights(); board.Suggestion = lines.FirstOrDefault()?.First; board.InvalidateVisual(); }); };
        engineLines.SelectionChanged += (s, e) => { if (mode == "Analysis" && engineLines.SelectedItem is EngineLine line) { board.Suggestion = line.First; board.InvalidateVisual(); } };
        PreviewKeyDown += (s, e) => { if (Keyboard.FocusedElement is TextBox || OwnedWindows.Cast<Window>().Any(w => w.IsVisible)) return; if (e.Key == Key.N && Keyboard.Modifiers == ModifierKeys.Control) { NewGame(); e.Handled = true; } else if (mode != "Display" && e.Key == Key.Left) { Back(); e.Handled = true; } else if (mode != "Display" && e.Key == Key.Right) { Forward(); e.Handled = true; } };
        Loaded += async (s, e) => { if (loadError != null) MessageBox.Show(this, loadError, "Saved recording", MessageBoxButton.OK, MessageBoxImage.Warning); try { library.ImportArchives(Path.Combine(Files.DataDirectory, "Games")); } catch (Exception ex) { Error(ex); } await Connect(); };
        Closing += async (s, e) => { if (closing) return; e.Cancel = true; closing = true; try { Save(); Pause(); await Disconnect(); engine.Dispose(); library.Dispose(); } catch (Exception ex) { Error(ex); } Close(); };
        initializing = false; Refresh();
    }
    void BuildLayout()
    {
        var root = new DockPanel { Margin = new(20) }; Content = root;
        var top = new StackPanel { Margin = new(0, 0, 0, 12) }; DockPanel.SetDock(top, Dock.Top); root.Children.Add(top);
        var brand = new DockPanel(); var title = new TextBlock { Text = "HOS  /  BOARD", FontSize = 25, FontWeight = FontWeights.SemiBold, Foreground = new SolidColorBrush(Color.FromRgb(35, 63, 53)), Margin = new(0, 0, 20, 10) }; brand.Children.Add(title);
        connectionLabel.VerticalAlignment = VerticalAlignment.Center; connectionLabel.HorizontalAlignment = HorizontalAlignment.Right; connectionLabel.TextWrapping = TextWrapping.Wrap; brand.Children.Add(connectionLabel); top.Children.Add(brand);
        var toolbar = new WrapPanel(); top.Children.Add(toolbar); Add(toolbar, modes); Add(toolbar, connections); toolbar.Children.Add(Btn("Reconnect", async () => await Connect())); toolbar.Children.Add(Btn("Flip board", () => { board.Flipped = !board.Flipped; SavePrefs(); Refresh(); })); toolbar.Children.Add(Btn("Game library…", OpenLibrary)); toolbar.Children.Add(Btn("Import games…", async () => await Import())); toolbar.Children.Add(Btn("Dropbox…", () => new DropboxWindow(this, library).ShowDialog()));
        var bottom = new StackPanel { Margin = new(0, 12, 0, 0) }; DockPanel.SetDock(bottom, Dock.Bottom); root.Children.Add(bottom);
        var actions = new WrapPanel(); bottom.Children.Add(actions); foreach (var b in new[] { undo, redo }) Add(actions, b); undo.Click += (s, e) => Back(); redo.Click += (s, e) => Forward();
        actions.Children.Add(Btn("New game", NewGame)); actions.Children.Add(Btn("Game details…", EditDetails)); actions.Children.Add(Btn("Enter result…", EnterResult)); actions.Children.Add(Btn("Save to library", () => { library.Add(Current.Pgn, IsStudy ? "Saved analysis" : "Saved recording"); status.Text = "Game saved to library."; }));
        actions.Children.Add(Btn("Copy PGN", () => { Clipboard.SetText(Current.Pgn); status.Text = "PGN copied."; })); actions.Children.Add(Btn("Export PGN…", () => Export(Current.Pgn, "HOS game.pgn", true)));
        status.Margin = new(4, 8, 0, 0); status.TextWrapping = TextWrapping.Wrap; bottom.Children.Add(status);
        var content = new Grid(); content.ColumnDefinitions.Add(new() { Width = new GridLength(1.4, GridUnitType.Star) }); content.ColumnDefinitions.Add(new() { Width = new GridLength(18) }); content.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star), MinWidth = 330 }); root.Children.Add(content);
        var left = new DockPanel(); content.Children.Add(left);
        var nav = new StackPanel(); DockPanel.SetDock(nav, Dock.Bottom); left.Children.Add(nav);
        var sourceRow = new WrapPanel { Margin = new(0, 0, 0, 8) }; sourceRow.Children.Add(new TextBlock { Text = "Open", VerticalAlignment = VerticalAlignment.Center, Margin = new(0, 0, 8, 0) }); Add(sourceRow, sources); sourceRow.Children.Add(Btn("Study recording", () => LoadGame(Game.Parse(recorder.Game.Pgn)[0], "Analysis"))); nav.Children.Add(sourceRow);
        studyControls.Orientation = Orientation.Horizontal; nav.Children.Add(studyControls); studyControls.Children.Add(Btn("|◀", () => Seek(0))); studyControls.Children.Add(Btn("◀", Back)); studyControls.Children.Add(Btn("▶", Forward)); studyControls.Children.Add(Btn("▶|", () => Seek(Study?.Moves.Count ?? 0))); Add(studyControls, guide); guide.Click += (s, e) => Guard(() => { if (running) Pause(); else StartGuidance(); Refresh(); });
        var annotations = annotationControls; annotations.Children.Add(Btn("Clear arrows", () => { board.Arrows.Clear(); board.InvalidateVisual(); })); Add(annotations, confirm); confirm.Click += (s, e) => Guard(() => { if (recorder.Confirm()) { Save(); board.ResetMarks(); } Refresh(); }); nav.Children.Add(annotations); annotations.Tag = "assistance";
        var viewbox = new Viewbox { Child = board, Stretch = Stretch.Uniform, Margin = new(0, 0, 0, 14), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center }; left.Children.Add(viewbox);
        var right = new DockPanel { Background = Brushes.White }; Grid.SetColumn(right, 2); content.Children.Add(right);
        heading.Margin = new(14); heading.FontSize = 17; heading.FontWeight = FontWeights.SemiBold; heading.TextWrapping = TextWrapping.Wrap; DockPanel.SetDock(heading, Dock.Top); right.Children.Add(heading);
        enginePane.Margin = new(12); DockPanel.SetDock(enginePane, Dock.Bottom); right.Children.Add(enginePane); engineLabel.TextWrapping = TextWrapping.Wrap; enginePane.Children.Add(engineLabel); var pvTemplate = new DataTemplate(typeof(EngineLine)); var pvText = new FrameworkElementFactory(typeof(TextBlock)); pvText.SetBinding(TextBlock.TextProperty, new Binding()); pvText.SetBinding(TextBlock.ToolTipProperty, new Binding()); pvText.SetValue(TextBlock.TextTrimmingProperty, TextTrimming.CharacterEllipsis); pvTemplate.VisualTree = pvText; engineLines.ItemTemplate = pvTemplate; ScrollViewer.SetHorizontalScrollBarVisibility(engineLines, ScrollBarVisibility.Disabled); engineLines.HorizontalContentAlignment = HorizontalAlignment.Stretch; enginePane.Children.Add(engineLines); enginePane.Children.Add(ledChoice);
        var recovery = new WrapPanel(); Add(recovery, recover); Add(recovery, enterMissing); enginePane.Children.Add(recovery); recover.Click += (s, e) => Guard(() => Recover(null)); enterMissing.Click += (s, e) => { var text = Dialogs.Prompt(this, "Enter missing moves", "Enter the actual played sequence, up to 16 half-moves (for example c3 e6 Nf3 Nf6)."); if (text != null) Guard(() => Recover(text)); };
        scores.Columns.Add(new DataGridTextColumn { Header = "#", Binding = new Binding("Number"), Width = 45 }); scores.Columns.Add(new DataGridTextColumn { Header = "White", Binding = new Binding("White"), Width = new DataGridLength(1, DataGridLengthUnitType.Star) }); scores.Columns.Add(new DataGridTextColumn { Header = "Black", Binding = new Binding("Black"), Width = new DataGridLength(1, DataGridLengthUnitType.Star) });
        var tabs = new TabControl { BorderThickness = new(0) }; tabs.Items.Add(new TabItem { Header = "Scoresheet", Content = scores }); tabs.Items.Add(new TabItem { Header = "PGN", Content = pgn }); right.Children.Add(tabs);
    }
    public static void Add(Panel panel, FrameworkElement child) { child.Margin = new(0, 0, 7, 6); if (child is Control c) { c.Padding = new(8, 5, 8, 5); c.VerticalContentAlignment = VerticalAlignment.Center; } panel.Children.Add(child); }
    Button Btn(string title, Action action) { var b = new Button { Content = title, Margin = new(0, 0, 7, 6), Padding = new(11, 6, 11, 6) }; b.Click += (s, e) => Guard(action); return b; }
    Button Btn(string title, Func<Task> action) { var b = new Button { Content = title, Margin = new(0, 0, 7, 6), Padding = new(11, 6, 11, 6) }; b.Click += async (s, e) => { b.IsEnabled = false; try { await action(); } catch (Exception ex) { Error(ex); } finally { b.IsEnabled = true; } }; return b; }
    void Guard(Action action) { try { action(); } catch (Exception e) { Error(e); } }
    void Error(Exception error) { status.Text = error.Message; MessageBox.Show(this, error.Message, "HOS Board", MessageBoxButton.OK, MessageBoxImage.Warning); }
    void SavePrefs() => Guard(() => Files.Atomic(prefsFile, JsonSerializer.Serialize(new { flipped = board.Flipped, connection = connections.SelectedIndex, hosReversed = hosOrientation.Reversed })));
    void Save() { if (saveBlocked) return; recorder.Save(sessionFile); }
    async Task Disconnect()
    {
        Pause(); settling.Stop(); pending = null; boardGeneration++; if (transport != null) try { await transport.LedAsync(null); } catch { }
        boardStop?.Cancel(); if (boardTask != null) try { await boardTask.WaitAsync(TimeSpan.FromSeconds(3)); } catch { }
        if (transport != null) await transport.DisposeAsync(); transport = null; boardStop?.Dispose(); boardStop = null; connected = false; physical = null;
    }
    async Task Connect()
    {
        await Disconnect(); int gen = ++boardGeneration; transport = connections.SelectedIndex == 0 ? new HidBoard() : new ChessUpBoard(); boardStop = new(); var boardSource = transport;
        boardSource.Status += (message, ready) => Dispatcher.BeginInvoke(async () =>
        {
            if (gen != boardGeneration) return; connectionLabel.Text = message; bool was = connected; connected = ready; if (!ready) { physical = null; pending = null; settling.Stop(); Pause(); } else if (!was) try { await boardSource.LedAsync(null); } catch (Exception e) { connectionLabel.Text = e.Message; }
            Refresh();
        });
        boardSource.PositionReceived += raw => Dispatcher.BeginInvoke(() =>
        {
            if (gen != boardGeneration || closing) return;
            var codes = raw;
            if (boardSource is HidBoard)
            {
                bool? previousOrientation = hosOrientation.Reversed;
                codes = hosOrientation.Normalize(raw, Shown.Board);
                if (hosOrientation.Reversed != previousOrientation) SavePrefs();
            }
            var old = physical; physical = codes;
            if (old != null && old.SequenceEqual(codes)) return;
            board.InvalidateVisual(); pending = codes; settling.Stop();
            if (boardSource.HasLeds) settling.Start(); else { pending = null; Settled(codes); }
            Refresh();
        });
        boardTask = Task.Run(() => boardSource.RunAsync(boardStop.Token)); Refresh();
    }
    void Settled(byte[] codes)
    {
        try
        {
            if (mode == "Performance" && IsStudy && running) { var g = Study!; var next = Guidance.Observe(g, cursor, synchronized, codes); if (next.cursor != cursor) board.ResetMarks(); cursor = next.cursor; synchronized = next.synchronized; if (next.finished) Pause(); Refresh(); return; }
            if (IsStudy || mode == "Performance") return;
            bool wasArmed = recorder.Armed;
            bool changed = recorder.Observe(codes); if (!changed && mode == "Analysis" && transport is ChessUpBoard) changed = recorder.Recover(codes, explicitly: false); if (changed || recorder.Armed != wasArmed) { Save(); board.ResetMarks(); }
            Refresh();
        }
        catch (Exception e) { Error(e); }
    }
    void Refresh()
    {
        if (initializing) return; refreshing = true; try
        {
            var game = Current; var pos = Shown; board.Board = mode == "Display" && physical != null ? physical : pos.Board; board.Assistance = mode != "Display"; board.AllowMoves = !connected; board.Rules = mode == "Analysis" ? pos : null;
            int previousEngineGeneration = engine.Generation;
            if (mode != "Analysis") engine.Stop(); else { int count = IsStudy ? cursor : game.Moves.Count; engine.Analyze(pos, game.Observed ? null : "position fen " + game.States[0].Fen + " moves " + string.Join(" ", game.Moves.Take(count).Select(m => m.Move.Uci))); }
            if (engine.Generation != previousEngineGeneration) { board.Suggestion = null; board.AnalysisMarks = []; analysisLines = []; engineLines.ItemsSource = null; if (mode == "Analysis") engineLabel.Text = "Analyzing position…"; }
            board.Guidance = mode == "Performance" ? GuidanceSquares() : []; board.InvalidateVisual(); UpdateLights(); ledChoice.IsEnabled = transport?.HasLeds == true;
            heading.Text = $"{game.Tags.GetValueOrDefault("White", "White")}  {game.Tags.GetValueOrDefault("WhiteElo", "")}  —  {game.Tags.GetValueOrDefault("Black", "Black")}  {game.Tags.GetValueOrDefault("BlackElo", "")}\n{game.Tags.GetValueOrDefault("Event", "")}";
            pgn.Text = game.Pgn; pgn.ScrollToEnd(); var rows = new List<ScoreRow>(); for (int i = 0; i < game.Moves.Count; i++) { var m = game.Moves[i]; var row = rows.LastOrDefault(); if (row == null || row.Number != m.Number) { row = new() { Number = m.Number }; rows.Add(row); } if (m.White) { row.White = m.San; row.WhitePly = i + 1; } else { row.Black = m.San; row.BlackPly = i + 1; } }
            scores.ItemsSource = rows; if (rows.Count > 0) { var selected = IsStudy ? rows.FirstOrDefault(r => r.WhitePly == cursor || r.BlackPly == cursor) : rows[^1]; scores.SelectedItem = selected; if (selected != null) scores.ScrollIntoView(selected); }
            undo.IsEnabled = IsStudy ? cursor > 0 : recorder.CanUndo; redo.IsEnabled = IsStudy ? cursor < game.Moves.Count : recorder.CanRedo;
            studyControls.Visibility = IsStudy ? Visibility.Visible : Visibility.Collapsed; guide.Visibility = mode == "Performance" ? Visibility.Visible : Visibility.Collapsed; guide.Content = running ? "Pause guidance" : "Start guidance"; guide.IsEnabled = connected && cursor < game.Moves.Count;
            sources.IsEnabled = mode != "Display"; enginePane.Visibility = mode == "Analysis" ? Visibility.Visible : Visibility.Collapsed;
            confirm.Visibility = mode == "Analysis" && !IsStudy && recorder.Pending != null ? Visibility.Visible : Visibility.Collapsed;
            recover.Visibility = enterMissing.Visibility = mode == "Analysis" && !IsStudy && physical != null ? Visibility.Visible : Visibility.Collapsed;
            annotationControls.Visibility = mode == "Display" ? Visibility.Collapsed : Visibility.Visible;
            status.Text = saveBlocked ? "Saved recording is protected. Start a new game to create a separate recording." : IsStudy ? (mode == "Performance" ? (!connected ? $"Offline practice: play {(cursor < game.Moves.Count ? game.Moves[cursor].San : "complete")}." : !running ? "Guidance paused. Match the displayed position, then start guidance." : !synchronized ? "Match the physical pieces to the displayed position." : $"Play {(cursor < game.Moves.Count ? game.Moves[cursor].San : "complete")}.") : $"Position {cursor} of {game.Moves.Count} · {game.Result}") : recorder.Status;
        }
        finally { refreshing = false; }
    }
    int[] GuidanceSquares()
    {
        if (mode == "Analysis") { var state = Shown; var line = analysisLines.FirstOrDefault(l => l.Rank == ledChoice.SelectedIndex); if (ledChoice.SelectedIndex == 0 || !connected || physical == null || !physical.SequenceEqual(state.Board) || line == null || !state.LegalMoves().Contains(line.First)) return []; return Guidance.Analysis(state, physical, line.First); }
        if (mode != "Performance" || !running || Study is not Game g || physical == null || cursor >= g.Moves.Count) return [];
        return Guidance.Playback(g, cursor, synchronized, physical);
    }
    void StartGuidance()
    {
        if (!connected || Study is not Game g || cursor >= g.Moves.Count) return;
        running = true; synchronized = physical != null && physical.SequenceEqual(g.States[cursor].Board); UpdateLights();
    }
    void UpdateLights() { var squares = connected && transport?.HasLeds == true ? GuidanceSquares() : []; string next = string.Join(",", squares); if (next == lightKey) return; lightKey = next; ledStop?.Cancel(); ledStop?.Dispose(); ledStop = null; if (squares.Length == 0) { if (transport != null) _ = ClearLeds(); return; } ledStop = new(); _ = Flash(ledStop.Token, transport!); }
    async Task Flash(CancellationToken token, IBoard device)
    {
        int index = 0; try { while (!token.IsCancellationRequested) { var squares = GuidanceSquares(); if (squares.Length > 0 && device.HasLeds) { int square = squares[index++ % squares.Length]; await device.LedAsync(device is HidBoard ? hosOrientation.ToHardwareSquare(square) : square, token); await Task.Delay(350, token); await device.LedAsync(null, token); await Task.Delay(150, token); } else await Task.Delay(150, token); } }
        catch (OperationCanceledException) { }
        catch (Exception e) { connectionLabel.Text = e.Message; Pause(); }
        finally { try { await device.LedAsync(null); } catch { } }
    }
    void Pause() { lightKey = ""; running = false; synchronized = false; ledStop?.Cancel(); ledStop?.Dispose(); ledStop = null; board.Guidance = []; if (transport != null) _ = ClearLeds(); }
    async Task ClearLeds() { try { if (transport != null) await transport.LedAsync(null); } catch (Exception e) { connectionLabel.Text = e.Message; } }
    void Seek(int ply) { if (Study is not Game g) return; Pause(); settling.Stop(); pending = null; cursor = Math.Clamp(ply, 0, g.Moves.Count); board.ResetMarks(); Refresh(); }
    void Back() { Guard(() => { if (IsStudy) Seek(cursor - 1); else if (recorder.Undo()) { Save(); board.ResetMarks(); Refresh(); } }); }
    void Forward() { Guard(() => { if (IsStudy) Seek(cursor + 1); else if (recorder.Redo()) { Save(); board.ResetMarks(); Refresh(); } }); }
    void OnMove(int from, int to)
    {
        Guard(() =>
        {
            if (connected) return; int promotion = 0; var s = Shown; if (Position.Kind(s.Board[from]) == 6 && to / 8 is 0 or 7) { string? choice = Dialogs.Choose(this, "Promotion", new[] { "Queen", "Rook", "Bishop", "Knight" }); if (choice == null) return; promotion = choice switch { "Queen" => 2, "Rook" => 3, "Bishop" => 5, _ => 4 }; }
            var m = new Move(from, to, promotion);
            if (IsStudy)
            {
                var g = Study!; if (!s.LegalMoves().Contains(m)) return; if (cursor < g.Moves.Count && g.Moves[cursor].Move == m) { Seek(cursor + 1); return; }
                if (mode == "Analysis")
                {
                    var replay = Recorder.FromGame(new Game { States = [g.States[0]] }, false); replay.SetPassive(false); foreach (var prior in g.Moves.Take(cursor)) if (!replay.Play(prior.Move)) throw new InvalidOperationException("This observed game cannot be continued as a legal variation."); if (!replay.Play(m)) return;
                    var variation = replay.Game; string variationResult = variation.Result; variation.Tags = new(g.Tags); variation.Tags.Remove("HOSPositions"); variation.Tags["Result"] = variationResult; int nextCursor = cursor + 1; bool continuing = variations.Contains(g); if (!continuing) variation.Tags["Event"] = variation.Tags.GetValueOrDefault("Event", "Analysis") + " (variation)"; Pause(); initializing = true; try { if (continuing) { int idx = sources.SelectedIndex - 1; studies[idx] = variation; sources.Items[idx + 1] = variation.Title; variations.Remove(g); } else { studies.Add(variation); sources.Items.Add(variation.Title); sources.SelectedIndex = studies.Count; } variations.Add(variation); cursor = nextCursor; } finally { initializing = false; }
                    board.ResetMarks(); Refresh();
                }
                return;
            }
            if (recorder.Play(m)) { Save(); board.ResetMarks(); Refresh(); }
        });
    }
    void Recover(string? entered) { if (physical == null || !recorder.Recover(physical, entered)) throw new InvalidOperationException("The supplied sequence does not uniquely reach the current board position. No moves were changed."); Save(); board.ResetMarks(); Refresh(); }
    void NewGame()
    {
        Guard(() =>
        {
            if (saveBlocked) { if (File.Exists(sessionFile)) File.Copy(sessionFile, sessionFile + ".preserved-" + DateTime.Now.ToString("yyyyMMdd-HHmmss")); saveBlocked = false; }
            if (recorder.Game.Moves.Count > 0 || recorder.Game.Result != "*") { var text = recorder.Game.Pgn; library.Add(text, "Archived recording"); Files.Atomic(Path.Combine(Files.DataDirectory, "Games", DateTime.Now.ToString("yyyy-MM-dd-HHmmss") + "-" + Guid.NewGuid().ToString("N")[..6] + ".pgn"), text); }
            Pause(); var tags = new Dictionary<string, string>(recorder.Game.Tags); foreach (var k in Game.Protected) tags.Remove(k); tags["Date"] = DateTime.Now.ToString("yyyy.MM.dd"); tags["Result"] = "*"; recorder = Recorder.FromGame(new Game { Tags = tags }, false); if (mode == "Performance") modes.SelectedIndex = 0; sources.SelectedIndex = 0; recorder.SetPassive(mode == "Display"); if (physical != null) recorder.Observe(physical); Save(); board.ResetMarks(); Refresh();
        });
    }
    public void LoadGame(Game g, string targetMode) { recorder.Synchronize(); studies.Add(g); sources.Items.Add(g.Title); modes.SelectedIndex = targetMode == "Performance" ? 2 : 1; sources.SelectedIndex = studies.Count; cursor = 0; recorder.Synchronize(); Refresh(); }
    async Task Import()
    {
        var dialog = new OpenFileDialog { Filter = "Chess games (*.pgn;*.cbh)|*.pgn;*.cbh|All files|*.*", Title = "Import games" }; if (dialog.ShowDialog(this) != true) return; status.Text = "Importing games…"; string text = await Importer.Read(dialog.FileName); int count = await Task.Run(() => library.Add(text, Path.GetFileName(dialog.FileName))); status.Text = $"Imported {count} new game(s)."; OpenLibrary();
    }
    void OpenLibrary() => new LibraryWindow(this, library).ShowDialog();
    void EditDetails() { Guard(() => { var tags = Dialogs.Metadata(this, Current.Tags); if (tags == null) return; if (IsStudy) { Study!.Tags = tags; Refresh(); } else { recorder.UpdateTags(tags); Save(); Refresh(); } }); }
    void EnterResult() { if (IsStudy) { EditDetails(); return; } string? result = Dialogs.Choose(this, "Enter result", new[] { "1-0", "0-1", "1/2-1/2", "*" }); if (result != null) Guard(() => { recorder.Finish(result); Save(); Refresh(); }); }
    public void Export(string text, string filename, bool saveLibrary = false) { Guard(() => { var dialog = new SaveFileDialog { Filter = "PGN games (*.pgn)|*.pgn", FileName = filename, DefaultExt = ".pgn" }; if (dialog.ShowDialog(this) != true) return; Files.Atomic(dialog.FileName, text); if (saveLibrary) library.Add(text, "Exported recording"); status.Text = "PGN exported."; }); }
    public sealed class ScoreRow { public int Number { get; set; } public string White { get; set; } = ""; public string Black { get; set; } = ""; public int WhitePly { get; set; } public int BlackPly { get; set; } }
}






