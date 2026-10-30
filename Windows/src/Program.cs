using System.Windows;
using System.Windows.Controls;
using System.Text.Json;
namespace HOS;

public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        try
        {
            if (args.Length == 2 && args[0] == "--probe") { HidBoard.Probe(args[1]).GetAwaiter().GetResult(); return 0; }
            if (args.Length >= 2 && args[0] == "--test") { return Tests.Run(args[1], args.Length > 2 ? args[2] : null).GetAwaiter().GetResult(); }
            if (args.Length == 3 && args[0] == "--oracle") { Tests.Oracle(args[1], args[2]); return 0; }
            if (File.Exists(Path.Combine(AppContext.BaseDirectory, "portable.txt"))) Files.DataDirectory = Path.Combine(AppContext.BaseDirectory, "Data");
            int data = Array.IndexOf(args, "--data-dir"); if (data >= 0 && data + 1 < args.Length) Files.DataDirectory = Path.GetFullPath(args[data + 1]);
            Directory.CreateDirectory(Files.DataDirectory);
            var app = new Application(); app.DispatcherUnhandledException += (s, e) => { File.AppendAllText(Path.Combine(Files.DataDirectory, "errors.log"), DateTime.Now + " " + e.Exception + "\n"); MessageBox.Show(e.Exception.Message, "HOS Board"); e.Handled = true; };
            var window = new MainWindow(); app.Run(window); return 0;
        }
        catch (Exception e) { string path = Path.Combine(AppContext.BaseDirectory, "startup-error.txt"); try { File.WriteAllText(path, e.ToString()); } catch { } if (!args.Contains("--test")) MessageBox.Show(e.Message, "HOS Board"); return 1; }
    }
}

