using System.Globalization;
using System.Windows.Threading;

namespace Limits.App;

public sealed partial class LimitsApplication : Application, IDisposable
{
    private Mutex? instance;
    private EventWaitHandle? bringToFront;
    private RegisteredWaitHandle? waiter;
    private Dashboard? dashboard;
    private TrayIcon? tray;
    private MonitorService? monitor;
    private DispatcherTimer? timer;

    protected override async void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("ru-RU");
        var args = e.Args;
        var smoke = args.Contains("--smoke-test");
        var demo = smoke || args.Contains("--demo");
        if (args.Contains("--status-line"))
        {
            if (!demo)
            {
                try
                {
                    using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                    using var input = new StreamReader(Console.OpenStandardInput());
                    var line = await CommandLine.ReadBounded(input, timeout.Token);
                    var limits = Readings.StatusLine(J.Parse(line), DateTimeOffset.UtcNow);
                    new SecureStore(SecureStore.Location).WriteStatus(limits);
                }
                catch (Exception) { /* A status command must never echo input or interrupt the terminal. */ }
            }
            Shutdown();
            return;
        }
        try
        {
            Ui.SetTheme();
            if (!demo)
            {
                instance = new Mutex(false, @"Local\AILimitsDesktop", out var first);
                bringToFront = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\AILimitsDesktop.Show");
                if (!first) { bringToFront.Set(); Shutdown(); return; }
                waiter = ThreadPool.RegisterWaitForSingleObject(bringToFront,
                    (_, _) => Dispatcher.BeginInvoke(() => dashboard?.Open()), null, Timeout.Infinite, false);
            }
            var store = new SecureStore(demo ? Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N")) : SecureStore.Location);
            var preferences = demo ? Preview.Sample() : store.Load();
            monitor = new MonitorService(store, preferences, demo);
            dashboard = new Dashboard(monitor);
            MainWindow = dashboard;
            tray = new TrayIcon(dashboard, monitor);
            monitor.Changed += DrawIcon;
            if (demo || !args.Contains("--background") || preferences.Accounts.Count == 0) dashboard.Open();
            if (smoke)
            {
                await Preview.Check(dashboard, monitor, args.Contains("--capture-demo"));
                Shutdown(0);
                return;
            }
            timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
            timer.Tick += async (_, _) =>
            {
                dashboard.Update();
                DrawIcon();
                if (!demo && DateTimeOffset.UtcNow - monitor.LastRefresh >= TimeSpan.FromMinutes(preferences.Interval))
                    await monitor.Refresh();
            };
            timer.Start();
            if (!demo) await monitor.Refresh();
        }
        catch (Exception error)
        {
            if (smoke) Preview.Failed(error);
            else MessageBox.Show("Не удалось открыть «Лимиты». Проверьте доступ к локальным настройкам Windows. " +
                "При ошибке чтения файл не перезаписывается.", "Лимиты", MessageBoxButton.OK, MessageBoxImage.Warning);
            Shutdown(1);
        }
    }

    internal void DrawIcon()
    {
        if (monitor != null) tray?.Draw(monitor.Settings);
    }

    protected override void OnExit(ExitEventArgs e)
    {
        Dispose();
        base.OnExit(e);
    }

    private bool disposed;
    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        if (dashboard != null) dashboard.Exiting = true;
        timer?.Stop();
        waiter?.Unregister(null);
        bringToFront?.Dispose();
        instance?.Dispose();
        monitor?.Dispose();
        tray?.Dispose();
        GC.SuppressFinalize(this);
    }
}
