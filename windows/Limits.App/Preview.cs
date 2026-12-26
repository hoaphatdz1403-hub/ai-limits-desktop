using System.Security.Cryptography;
using System.Text;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace Limits.App;

internal static class Preview
{
    internal static Preferences Sample()
    {
        var now = DateTimeOffset.UtcNow;
        var chat = new Snapshot { Plan = "Plus" };
        chat.Add("5 часов", .26, now.AddMinutes(145));
        chat.Add("Неделя", .69, now.AddDays(3));
        var nous = new Snapshot { Plan = "Pro" };
        nous.Add("День", .83, now.AddHours(7));
        nous.Add("Месяц", .34, now.AddDays(18));
        var router = new Snapshot();
        router.Amounts.Add(new Figure("Баланс", 23.70m, "USD"));
        router.Amounts.Add(new Figure("Расход за месяц", 8.35m, "USD", false));
        return new Preferences { Accounts =
        [
            new Account { ServiceId = "chatgpt", Kind = Method.Codex, Last = chat },
            new Account { ServiceId = "nous", Kind = Method.Hermes, Last = nous },
            new Account { ServiceId = "openrouter", Kind = Method.Api, Last = router }
        ] };
    }

    internal static async Task Check(Dashboard window, MonitorService service, bool capture)
    {
        if (!service.Demo || !window.IsVisible) throw new InvalidOperationException("demo");
        foreach (var page in Enum.GetValues<Dashboard.Page>())
        {
            window.Navigate(page);
            window.UpdateLayout();
            await Dispatcher.Yield(DispatcherPriority.ApplicationIdle);
            if (window.RowCount == 0) throw new InvalidOperationException("empty window");
            var element = (FrameworkElement)window.Content;
            var width = (int)Math.Ceiling(element.ActualWidth);
            var height = (int)Math.Ceiling(element.ActualHeight);
            if (width < 300 || height < 240) throw new InvalidOperationException("layout");
            var image = new RenderTargetBitmap(width, height, 96, 96, PixelFormats.Pbgra32);
            image.Render(element);
            var pixels = new int[width * height];
            image.CopyPixels(pixels, width * 4, 0);
            if (pixels.Distinct().Take(8).Count() < 8) throw new InvalidOperationException("blank");
            if (capture)
            {
                Directory.CreateDirectory("preview");
                using var file = File.Create(Path.Combine("preview", page + ".png"));
                var png = new PngBitmapEncoder();
                png.Frames.Add(BitmapFrame.Create(image));
                png.Save(file);
            }
        }
        foreach (var provider in Catalog.All)
        {
            var dialog = new ConnectDialog(window, service, provider);
            dialog.Show();
            dialog.UpdateLayout();
            if (dialog.ActualHeight < 80) throw new InvalidOperationException("connection");
            dialog.Close();
        }
        using var ring = TrayIcon.Render(null, false, false);
        using var digits = TrayIcon.Render(new Meter("Sample", .5), true, true);
        if (ring.Width < 16 || digits.Width < 16) throw new InvalidOperationException("icon");

        var temp = Directory.CreateTempSubdirectory("limits-test-").FullName;
        string webResult;
        try
        {
            var store = new SecureStore(temp);
            var id = Guid.NewGuid();
            try { webResult = await WebSession.CheckRuntime(window, store.Profile(id)); }
            finally { await store.RemoveProfile(id); }
            if (store.Load().Accounts.Count != 0) throw new InvalidOperationException("new profile");
            var sample = Sample();
            const string marker = "offline-only-marker";
            sample.Accounts.Last().Key = marker;
            store.Save(sample);
            store.Save(sample);
            var path = Path.Combine(temp, "accounts.dpapi");
            var encrypted = File.ReadAllBytes(path);
            if (encrypted.AsSpan().IndexOf(Encoding.UTF8.GetBytes(marker)) >= 0 ||
                store.Load().Accounts.Last().Key != marker) throw new InvalidOperationException("DPAPI");
            store.WriteStatus(sample.Accounts[0].Last!);
            if (store.ReadStatus().Limits.Count != 2) throw new InvalidOperationException("status");
            store.RemoveStatus();
            encrypted[0] ^= 1;
            File.WriteAllBytes(path, encrypted);
            try { store.Load(); throw new InvalidOperationException("corrupt store accepted"); }
            catch (CryptographicException) { }
            if (!File.ReadAllBytes(path).SequenceEqual(encrypted)) throw new InvalidOperationException("corrupt store overwritten");
            File.Delete(path);
            using var offline = new MonitorService(store, new Preferences(), false);
            var entry = new Account { ServiceId = "hark", Kind = Method.Manual,
                Entry = new ManualEntry(38, 100, DateTime.Today.AddDays(3), false, DateTimeOffset.Now) };
            offline.Update(entry, null);
            await offline.Refresh();
            if (store.Load().Accounts.Single().Last?.Limits.Single().Percent != "38%") throw new InvalidOperationException("refresh");
            await offline.Remove(entry);
            if (store.Load().Accounts.Count != 0) throw new InvalidOperationException("delete");
        }
        finally { Directory.Delete(temp, true); }
        if (capture) File.WriteAllText(Path.Combine("preview", "result.txt"), "UI, tray, dialogs, DPAPI, refresh and deletion passed. " + webResult);
    }

    internal static void Failed(Exception error)
    {
        // Report only exception types and method names, never messages, parameters or paths.
        try
        {
            var lines = new List<string>();
            for (Exception? e = error; e != null; e = e.InnerException)
            {
                lines.Add(e.GetType().Name);
                foreach (var frame in new System.Diagnostics.StackTrace(e, false).GetFrames().Take(8))
                    lines.Add(frame.GetMethod()?.Name ?? "");
            }
            File.WriteAllLines("smoke-error.txt", lines);
        }
        catch (Exception) { }
    }
}
