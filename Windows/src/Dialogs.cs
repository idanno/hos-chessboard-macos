using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Collections.ObjectModel;
using System.Diagnostics;
using Microsoft.Win32;
namespace HOS;

public static class Dialogs
{
    public static string? Prompt(Window owner, string title, string description, string initial = "")
    {
        var window = new Window { Owner = owner, Title = title, Width = 560, SizeToContent = SizeToContent.Height, WindowStartupLocation = WindowStartupLocation.CenterOwner, ResizeMode = ResizeMode.NoResize };
        var panel = new StackPanel { Margin = new(20) }; window.Content = panel; panel.Children.Add(new TextBlock { Text = description, TextWrapping = TextWrapping.Wrap, Margin = new(0, 0, 0, 12) });
        var box = new TextBox { Text = initial, MinWidth = 460, Padding = new(8) }; panel.Children.Add(box); var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new(0, 15, 0, 0) }; panel.Children.Add(buttons); var cancel = new Button { Content = "Cancel", IsCancel = true, Padding = new(18, 6, 18, 6), Margin = new(0, 0, 8, 0) }; buttons.Children.Add(cancel); var ok = new Button { Content = "OK", IsDefault = true, Padding = new(18, 6, 18, 6) }; buttons.Children.Add(ok); ok.Click += (s, e) => window.DialogResult = true; window.Loaded += (s, e) => box.Focus(); return window.ShowDialog() == true ? box.Text : null;
    }
    public static string? Choose(Window owner, string title, string[] choices)
    {
        var w = new Window { Owner = owner, Title = title, Width = 330, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize, WindowStartupLocation = WindowStartupLocation.CenterOwner }; var p = new StackPanel { Margin = new(20) }; w.Content = p; string? result = null; foreach (var choice in choices) { var b = new Button { Content = choice, Padding = new(12), Margin = new(0, 0, 0, 6) }; b.Click += (s, e) => { result = choice; w.DialogResult = true; }; p.Children.Add(b); }
        w.ShowDialog(); return result;
    }
    public sealed class TagRow { public string Name { get; set; } = ""; public string Value { get; set; } = ""; }
    public static Dictionary<string, string>? Metadata(Window owner, Dictionary<string, string> original)
    {
        var w = new Window { Owner = owner, Title = "Game details", Width = 700, Height = 680, WindowStartupLocation = WindowStartupLocation.CenterOwner }; var dock = new DockPanel { Margin = new(18) }; w.Content = dock;
        var text = new TextBlock { Text = "Edit PGN details. Use YYYY.MM.DD for dates and ? for unknown digits. Position tags are managed by the game.", TextWrapping = TextWrapping.Wrap, Margin = new(0, 0, 0, 12) }; DockPanel.SetDock(text, Dock.Top); dock.Children.Add(text);
        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new(0, 12, 0, 0) }; DockPanel.SetDock(actions, Dock.Bottom); dock.Children.Add(actions);
        var rows = new ObservableCollection<TagRow>(); var names = Game.Roster.Concat(new[] { "Title", "WhiteElo", "BlackElo", "ECO", "Opening", "Variation", "TimeControl", "Annotator", "EventDate", "UTCDate", "UTCTime", "Termination", "Source" }).Concat(original.Keys).Distinct(); foreach (var k in names) if (!Game.Protected.Contains(k)) rows.Add(new() { Name = k, Value = original.GetValueOrDefault(k, "") });
        var grid = new DataGrid { ItemsSource = rows, AutoGenerateColumns = false, CanUserAddRows = true, CanUserDeleteRows = true }; grid.Columns.Add(new DataGridTextColumn { Header = "Tag", Binding = new Binding("Name"), Width = 200 }); grid.Columns.Add(new DataGridTextColumn { Header = "Value", Binding = new Binding("Value"), Width = new DataGridLength(1, DataGridLengthUnitType.Star) }); dock.Children.Add(grid);
        Button cancel = new Button { Content = "Cancel", IsCancel = true, Padding = new(16, 6, 16, 6), Margin = new(0, 0, 8, 0) }, save = new Button { Content = "Save", Padding = new(16, 6, 16, 6) }; actions.Children.Add(cancel); actions.Children.Add(save); Dictionary<string, string>? result = null;
        save.Click += (s, e) => { try { grid.CommitEdit(DataGridEditingUnit.Cell, true); grid.CommitEdit(DataGridEditingUnit.Row, true); var tags = new Dictionary<string, string>(); foreach (var row in rows) { if (row.Name.Length == 0 && row.Value.Length == 0) continue; if (Game.Protected.Contains(row.Name)) throw new FormatException("Position tags cannot be edited."); if (row.Value.Length == 0 && !Game.Roster.Contains(row.Name)) continue; if (!tags.TryAdd(row.Name, row.Value)) throw new FormatException("Duplicate tag: " + row.Name); } foreach (string k in Game.Roster) if (!tags.ContainsKey(k)) tags[k] = k == "Result" ? "*" : "?"; foreach (string k in Game.Protected) if (original.TryGetValue(k, out var value)) tags[k] = value; Game.ValidateTags(tags); result = tags; w.DialogResult = true; } catch (Exception ex) { MessageBox.Show(w, ex.Message, "Game details"); } }; w.ShowDialog(); return result;
    }
}
public sealed class LibraryWindow : Window
{
    readonly MainWindow main; readonly Library library; readonly ListBox games = new() { DisplayMemberPath = "Title" }; readonly TextBox search = new() { Padding = new(8) }; List<LibraryEntry> entries = [];
    public LibraryWindow(MainWindow owner, Library lib)
    {
        main = owner; library = lib; Owner = owner; Title = "Game library"; Width = 850; Height = 620; WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var dock = new DockPanel { Margin = new(18) }; Content = dock; var top = new StackPanel(); top.Children.Add(new TextBlock { Text = "Saved games", FontSize = 23, Margin = new(0, 0, 0, 10) }); top.Children.Add(search); DockPanel.SetDock(top, Dock.Top); dock.Children.Add(top);
        var actions = new WrapPanel { Margin = new(0, 12, 0, 0) }; DockPanel.SetDock(actions, Dock.Bottom); dock.Children.Add(actions);
        Button Add(string title, Action action) { var b = new Button { Content = title, Padding = new(12, 6, 12, 6), Margin = new(0, 0, 7, 7) }; b.Click += (s, e) => { try { action(); } catch (Exception ex) { MessageBox.Show(this, ex.Message, "Game library"); } }; actions.Children.Add(b); return b; }
        Add("Analyze", () => Open("Analysis")); Add("Perform", () => Open("Performance")); Add("Edit details…", () => { var e = Selected(); var g = Game.Parse(e.Pgn)[0]; var tags = Dialogs.Metadata(this, g.Tags); if (tags == null) return; g.Tags = tags; library.Update(e.Id, g); Reload(); });
        Add("New library game…", () => { var g = new Game(); var tags = Dialogs.Metadata(this, g.Tags); if (tags == null) return; g.Tags = tags; library.Add(g.Pgn, "New library game"); Reload(); });
        Add("Export PGN…", () => main.Export(Selected().Pgn, "HOS game.pgn"));
        Add("Export original import…", () => { var e = Selected(); if (e.ImportId == null) throw new IOException("No original import is attached."); main.Export(library.Original(e.ImportId), "original-games.pgn"); });
        var import = Add("Import games…", () => { }); import.Click += async (s, e) => { var picker = new OpenFileDialog { Filter = "Chess games|*.pgn;*.cbh" }; if (picker.ShowDialog(this) != true) return; import.IsEnabled = false; try { var text = await Importer.Read(picker.FileName); await Task.Run(() => library.Add(text, Path.GetFileName(picker.FileName))); Reload(); } catch (Exception ex) { MessageBox.Show(this, ex.Message, "Import games"); } finally { import.IsEnabled = true; } };
        games.Margin = new(0, 12, 0, 0); dock.Children.Add(games); games.MouseDoubleClick += (s, e) => { if (games.SelectedItem != null) Open("Analysis"); }; search.TextChanged += (s, e) => Filter(); Reload();
    }
    LibraryEntry Selected() => games.SelectedItem as LibraryEntry ?? throw new InvalidOperationException("Select a game first.");
    void Open(string mode) { var e = Selected(); main.LoadGame(Game.Parse(e.Pgn)[0], mode); Close(); }
    void Reload() { entries = library.Entries(); Filter(); }
    void Filter() { string term = search.Text.Trim(); games.ItemsSource = entries.Where(x => term.Length == 0 || x.Pgn.Contains(term, StringComparison.OrdinalIgnoreCase) || x.Source.Contains(term, StringComparison.OrdinalIgnoreCase)).ToList(); }
}
public sealed class DropboxWindow : Window
{
    readonly Dropbox dropbox = new(); readonly TextBlock status = new() { TextWrapping = TextWrapping.Wrap }; readonly TextBox key = new() { Padding = new(7) }, code = new() { Padding = new(7) };
    readonly Button authorize = new() { Content = "1. Open Dropbox authorization" }, complete = new() { Content = "2. Connect using code" }, merge = new() { Content = "Merge with Dropbox" }, disconnect = new() { Content = "Disconnect" };
    public DropboxWindow(Window owner, Library library)
    {
        Owner = owner; Title = "Dropbox game library"; Width = 600; SizeToContent = SizeToContent.Height; WindowStartupLocation = WindowStartupLocation.CenterOwner; ResizeMode = ResizeMode.NoResize; var panel = new StackPanel { Margin = new(22) }; Content = panel;
        panel.Children.Add(new TextBlock { Text = "Merge saved games across computers", FontSize = 21, Margin = new(0, 0, 0, 12) });
        panel.Children.Add(new TextBlock { Text = "Use the same Dropbox app-folder app key and account as on your Mac. Enable files.content.read and files.content.write. Merging preserves both libraries and never deletes games. Your current recording is included only after saving it to the library.", TextWrapping = TextWrapping.Wrap, Margin = new(0, 0, 0, 15) });
        panel.Children.Add(new TextBlock { Text = "Dropbox app key" }); panel.Children.Add(key); authorize.Margin = new(0, 10, 0, 10); panel.Children.Add(authorize); panel.Children.Add(new TextBlock { Text = "Authorization code shown by Dropbox" }); panel.Children.Add(code); complete.Margin = new(0, 10, 0, 14); panel.Children.Add(complete);
        var actions = new WrapPanel(); MainWindow.Add(actions, merge); MainWindow.Add(actions, disconnect); panel.Children.Add(actions); panel.Children.Add(status);
        authorize.Click += (s, e) => { try { var url = dropbox.Begin(key.Text.Trim()); Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); status.Text = "Complete authorization in your browser, then paste the displayed code here."; } catch (Exception ex) { status.Text = ex.Message; } };
        complete.Click += async (s, e) => { complete.IsEnabled = false; try { await dropbox.Complete(code.Text); code.Clear(); Update(); } catch (Exception ex) { status.Text = ex.Message; } finally { complete.IsEnabled = true; } };
        merge.Click += async (s, e) => { merge.IsEnabled = false; disconnect.IsEnabled = false; complete.IsEnabled = false; authorize.IsEnabled = false; try { status.Text = "Merging…"; int added = await dropbox.Merge(library); status.Text = $"Merge complete. Added {added} local game(s)."; } catch (Exception ex) { status.Text = ex.Message; } finally { merge.IsEnabled = dropbox.Connected; disconnect.IsEnabled = true; complete.IsEnabled = true; authorize.IsEnabled = true; } };
        disconnect.Click += (s, e) => { try { dropbox.Disconnect(); Update(); } catch (Exception ex) { status.Text = ex.Message; } }; Update();
    }
    void Update() { merge.IsEnabled = dropbox.Connected; status.Text = dropbox.Connected ? "Dropbox connected. Merge when you want to combine saved games." : "Dropbox is not connected."; }
}


