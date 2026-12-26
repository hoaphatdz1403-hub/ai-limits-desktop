using System.Reflection;
using System.Text.Json;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace Limits.App;

internal static class WebSession
{
    private static string ReadScript()
    {
        using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("ReadUsage.js")
            ?? throw LimitsException.Invalid();
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd();
    }

    private static readonly Lazy<string> Script = new(ReadScript);
    private static bool Https(string address) => Uri.TryCreate(address, UriKind.Absolute, out var url)
        && url.Scheme == "https" && url.UserInfo == "";
    private static bool SameSite(string address, string origin) =>
        Https(address) && new Uri(address).GetLeftPart(UriPartial.Authority) == origin;

    internal static async Task<string> CheckRuntime(Window owner, string folder)
    {
        if (Script.Value.Length == 0) throw new InvalidOperationException();
        string version;
        try { version = CoreWebView2Environment.GetAvailableBrowserVersionString(); }
        catch (WebView2RuntimeNotFoundException) { return "WebView2 Runtime unavailable on this machine"; }
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(35));
        using var view = new WebView2 { CreationProperties = new CoreWebView2CreationProperties { UserDataFolder = folder } };
        var test = new Window { Owner = owner, Content = view, Width = 460, Height = 320, ShowInTaskbar = false, ShowActivated = false };
        try
        {
            test.Show();
            await view.EnsureCoreWebView2Async().WaitAsync(timeout.Token);
            var page = view.CoreWebView2;
            page.Settings.AreDevToolsEnabled = false;
            page.Settings.IsWebMessageEnabled = false;
            var ready = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            page.NavigationCompleted += (_, e) => ready.TrySetResult(e.IsSuccess);
            page.NavigateToString("<!doctype html><title>Offline preview</title>");
            if (!await ready.Task.WaitAsync(timeout.Token)) throw new InvalidOperationException();
            // Calling the same embedded script from a blank document must stop before network access.
            var script = "(" + Script.Value + ")(\"chatgpt\",\"https://chatgpt.com\")";
            var response = await Evaluate(page, script, timeout.Token);
            if (response["failure"].Text != "login") throw new InvalidOperationException();
            return "WebView2 " + version + " passed the offline origin check";
        }
        finally { test.Close(); }
    }

    internal static async Task<Snapshot> Read(Account account, string folder, Window? owner, CancellationToken cancel)
    {
        var target = new Uri(account.Connection.Url ?? throw LimitsException.Invalid());
        var origin = target.GetLeftPart(UriPartial.Authority);
        bool interactive = owner != null;
        var completed = new TaskCompletionSource<Snapshot>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var lifetime = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        var token = lifetime.Token;
        using var view = new WebView2
        {
            CreationProperties = new CoreWebView2CreationProperties { UserDataFolder = folder }
        };
        var layout = new DockPanel();
        var address = new TextBlock { Text = origin, FontSize = 14, VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(12,0,8,0) };
        var check = new Button { Content = "Я вошёл · проверить", IsEnabled = false, Padding = new Thickness(14,7,14,7), Margin = new Thickness(6) };
        var bar = new DockPanel();
        DockPanel.SetDock(bar, Dock.Top);
        DockPanel.SetDock(check, Dock.Right);
        bar.Children.Add(check);
        bar.Children.Add(address);
        layout.Children.Add(bar);
        layout.Children.Add(view);
        var popup = new Window
        {
            Title = account.Service.Name + " · вход в отдельном профиле", Content = layout,
            Width = Math.Min(1000, SystemParameters.WorkArea.Width * .95),
            Height = Math.Min(780, SystemParameters.WorkArea.Height * .95),
            WindowStartupLocation = WindowStartupLocation.CenterScreen, ShowActivated = interactive,
            ShowInTaskbar = interactive, Owner = owner, Opacity = interactive ? 1 : 0
        };
        if (!interactive)
        {
            popup.WindowStyle = WindowStyle.None;
            popup.IsHitTestVisible = false;
            popup.Left = -32000;
            popup.Top = -32000;
            popup.WindowStartupLocation = WindowStartupLocation.Manual;
        }
        popup.Closed += (_, _) => { lifetime.Cancel(); completed.TrySetCanceled(); };
        try
        {
            popup.Show();
            await view.EnsureCoreWebView2Async().WaitAsync(token);
            var page = view.CoreWebView2;
            page.Settings.IsPasswordAutosaveEnabled = false;
            page.Settings.IsGeneralAutofillEnabled = false;
            page.Settings.AreHostObjectsAllowed = false;
            page.Settings.AreDevToolsEnabled = false;
            page.Settings.AreDefaultContextMenusEnabled = false;
            page.Settings.AreDefaultScriptDialogsEnabled = false;
            page.Settings.IsWebMessageEnabled = false;
            page.PermissionRequested += (_, e) => e.State = CoreWebView2PermissionState.Deny;
            page.DownloadStarting += (_, e) => e.Cancel = true;
            page.LaunchingExternalUriScheme += (_, e) => e.Cancel = true;
            page.NewWindowRequested += (_, e) =>
            {
                e.Handled = true;
                if (interactive && e.IsUserInitiated && Https(e.Uri)) page.Navigate(e.Uri);
            };
            page.ProcessFailed += (_, _) => completed.TrySetException(new LimitsException("Закрылся веб-процесс. Повторите вход."));
            bool busy = false;
            async Task Fetch()
            {
                if (busy || completed.Task.IsCompleted || token.IsCancellationRequested) return;
                busy = true;
                check.IsEnabled = false;
                try
                {
                    if (!SameSite(page.Source, origin)) throw LimitsException.Login();
                    var result = await ReadPage(page, origin, account, token);
                    if (!SameSite(page.Source, origin)) throw LimitsException.Login();
                    completed.TrySetResult(result);
                }
                catch (Exception e)
                {
                    if (!interactive || token.IsCancellationRequested || e is LimitsException { Retry: not null })
                        completed.TrySetException(e);
                    else
                    {
                        MessageBox.Show(popup, MonitorService.Error(e), "Лимиты", MessageBoxButton.OK, MessageBoxImage.Information);
                        check.IsEnabled = SameSite(page.Source, origin);
                    }
                }
                finally { busy = false; }
            }
            check.Click += async (_, _) => await Fetch();
            page.NavigationStarting += (_, e) =>
            {
                check.IsEnabled = false;
                if (!Https(e.Uri) || (!interactive && !SameSite(e.Uri, origin)))
                {
                    e.Cancel = true;
                    if (!interactive) completed.TrySetException(LimitsException.Login());
                    return;
                }
                address.Text = new Uri(e.Uri).GetLeftPart(UriPartial.Authority);
            };
            page.NavigationCompleted += async (_, e) =>
            {
                if (completed.Task.IsCompleted || token.IsCancellationRequested) return;
                var ok = e.IsSuccess && SameSite(page.Source, origin);
                if (interactive) check.IsEnabled = ok && !busy;
                else if (ok) await Fetch();
                else completed.TrySetException(LimitsException.Login());
            };
            page.Navigate(!interactive && account.ServiceId == "chatgpt" ? origin + "/" : target.AbsoluteUri);
            return await completed.Task.WaitAsync(token);
        }
        catch (WebView2RuntimeNotFoundException) { throw new LimitsException("Для входа с сайта установите Microsoft Edge WebView2 Runtime."); }
        finally { if (popup.IsVisible) popup.Close(); }
    }

    private static async Task<Snapshot> ReadPage(CoreWebView2 page, string origin, Account account, CancellationToken token)
    {
        // Runtime.evaluate awaits asynchronous fetches without exposing host objects or a page-to-host message channel.
        var expression = "(" + Script.Value + ")(" + JsonSerializer.Serialize(account.ServiceId) + "," + JsonSerializer.Serialize(origin) + ")";
        var value = await Evaluate(page, expression, token);
        if (value["failure"].Text == "login") throw LimitsException.Login();
        if (value["failure"].Text == "rate") throw new LimitsException("Сайт просит подождать.", TimeSpan.FromMinutes(5));
        if (!value["usage"].IsObject) throw new LimitsException("Сайт не показал лимиты. Завершите вход или подключитесь через CLI.");
        var data = value["usage"];
        return account.ServiceId switch
        {
            "chatgpt" => Readings.ChatGpt(data, true, DateTimeOffset.UtcNow),
            "muse" => Readings.Muse(data, true),
            "qwen-token-plan" or "alibaba-token-plan" => Readings.Alibaba(data, false, true),
            "alibaba-coding-plan" => Readings.Alibaba(data, true, true),
            _ => throw LimitsException.Invalid()
        };
    }

    private static async Task<J> Evaluate(CoreWebView2 page, string expression, CancellationToken token)
    {
        var args = JsonSerializer.Serialize(new { expression, awaitPromise = true, returnByValue = true });
        var response = await page.CallDevToolsProtocolMethodAsync("Runtime.evaluate", args).WaitAsync(token);
        return J.Parse(response)["result"]["value"];
    }
}
