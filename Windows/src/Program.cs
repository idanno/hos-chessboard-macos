using System.Windows;
using System.Windows.Controls;
using System.Text.Json;
namespace HOS;

public static class Program
{
    private const uint Continuous = 0x80000000;
    private const uint SystemRequired = 0x00000001;
    private const uint DisplayRequired = 0x00000002;

    [System.Runtime.InteropServices.DllImport("kernel32.dll", ExactSpelling = true)]
    private static extern uint SetThreadExecutionState(uint executionState);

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
            var window = new MainWindow();
            // The request belongs to this UI thread and spans the entire WPF message loop.
            uint previousState = SetThreadExecutionState(Continuous | SystemRequired | DisplayRequired);
            try
            {
                if (previousState == 0)
                {
                    MessageBox.Show("Windows could not keep the computer and display awake. The usual sleep timers will apply.",
                        "HOS Board", MessageBoxButton.OK, MessageBoxImage.Warning);
                }
                return app.Run(window);
            }
            finally
            {
                if (previousState != 0)
                    SetThreadExecutionState(Continuous | previousState);
            }
        }
        catch (Exception e) { string path = Path.Combine(AppContext.BaseDirectory, "startup-error.txt"); try { File.WriteAllText(path, e.ToString()); } catch { } if (!args.Contains("--test")) MessageBox.Show(e.Message, "HOS Board"); return 1; }
    }
}

