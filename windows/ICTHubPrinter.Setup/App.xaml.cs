using System.Threading;
using System.Windows;

namespace ICTHubPrinter.Setup;

public partial class App : Application
{
    private Mutex? instance;
    private PrintMonitorController? monitor;

    protected override void OnStartup(StartupEventArgs e)
    {
        var command = e.Args.FirstOrDefault();
        if (string.Equals(command, "monitor", StringComparison.OrdinalIgnoreCase))
        {
            instance = new Mutex(true, "Local\\AlgorithmLabPrinterMonitor", out var firstMonitor);
            if (!firstMonitor)
            {
                Shutdown();
                return;
            }
            ShutdownMode = ShutdownMode.OnExplicitShutdown;
            base.OnStartup(e);
            monitor = new PrintMonitorController(Dispatcher);
            monitor.Start();
            return;
        }

        instance = new Mutex(true, "Local\\AlgorithmLabPrinterSetup", out var first);
        if (!first)
        {
            MessageBox.Show("安装器已打开。", "算法与科研实验室");
            Shutdown();
            return;
        }
        Theme.Start();
        base.OnStartup(e);
        var main = new MainWindow();
        MainWindow = main;
        main.Show();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        monitor?.Dispose();
        Theme.Stop();
        instance?.Dispose();
        base.OnExit(e);
    }
}
