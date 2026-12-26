using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using Drawing = System.Drawing;
using Forms = System.Windows.Forms;

namespace Limits.App;

internal sealed class TrayIcon : IDisposable
{
    private readonly Forms.NotifyIcon icon;
    private readonly Forms.ContextMenuStrip menu = new();
    private Drawing.Icon? current;
    private string? drawingKey;

    internal TrayIcon(Dashboard window, MonitorService monitor)
    {
        menu.Items.Add("Обзор", null, (_, _) => window.Open(Dashboard.Page.Overview));
        menu.Items.Add("Обновить", null, async (_, _) => await monitor.Refresh());
        menu.Items.Add("Добавить аккаунт", null, (_, _) => window.Open(Dashboard.Page.Catalog));
        menu.Items.Add("Настройки", null, (_, _) => window.Open(Dashboard.Page.Settings));
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("Выйти", null, (_, _) => Application.Current.Shutdown());
        icon = new Forms.NotifyIcon { Text = "Лимиты", ContextMenuStrip = menu };
        icon.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) window.Open(); };
        monitor.Alert += ShowAlert;
        Draw(monitor.Settings);
        icon.Visible = true;
    }

    internal void Draw(Preferences options)
    {
        var (account, meter) = options.Headline(DateTimeOffset.UtcNow);
        var amount = account?.Last?.Amounts.FirstOrDefault()?.Format();
        var status = meter?.Percent ?? amount ?? "";
        var hint = account == null ? "Лимиты · открыть" :
            string.Join(" · ", new[] { account.Name, meter?.Name, status, account.Error != null ? "старые данные" : null }
                .Where(s => !string.IsNullOrEmpty(s)));
        icon.Text = hint.Length > 62 ? hint[..61] + "…" : hint;
        var key = $"{meter?.Percent}-{meter?.Level}-{options.Digits}-{account?.Error != null}";
        if (drawingKey == key) return;
        var next = Render(meter, options.Digits, account?.Error != null);
        icon.Icon = next;
        current?.Dispose();
        current = next;
        drawingKey = key;
    }

    private void ShowAlert(string title, string message)
    {
        if (!icon.Visible) return;
        try { icon.ShowBalloonTip(6000, title, message, Forms.ToolTipIcon.Warning); }
        catch (InvalidOperationException) { }
    }

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DestroyIcon(IntPtr handle);

    internal static Drawing.Icon Render(Meter? meter, bool digits, bool stale)
    {
        using var canvas = new Drawing.Bitmap(64, 64, Drawing.Imaging.PixelFormat.Format32bppArgb);
        using var g = Drawing.Graphics.FromImage(canvas);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
        var color = stale ? "#626F80" : meter?.Level switch
        {
            0 or 1 => "#B22431", 2 => "#995000", _ => "#00735F"
        };
        using var paint = new Drawing.SolidBrush(Drawing.ColorTranslator.FromHtml(color));
        if (digits && meter != null)
        {
            g.FillEllipse(paint, 0, 0, 64, 64);
            var text = meter.Percent.TrimEnd('%');
            using var font = new Drawing.Font("Segoe UI", text.Length == 3 ? 31 : 39, Drawing.FontStyle.Bold, Drawing.GraphicsUnit.Pixel);
            using var format = new Drawing.StringFormat { Alignment = Drawing.StringAlignment.Center, LineAlignment = Drawing.StringAlignment.Center };
            g.DrawString(text, font, Drawing.Brushes.White, 32, 31, format);
        }
        else
        {
            using var track = new Drawing.Pen(Drawing.Color.FromArgb(205, 178, 184, 197), 11);
            using var pen = new Drawing.Pen(paint, 11) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            g.DrawEllipse(track, 7, 7, 50, 50);
            g.DrawArc(pen, 7, 7, 50, 50, -90, (float)(360 * (meter?.Left ?? .76)));
            g.FillEllipse(paint, 23, 23, 18, 18);
        }
        var handle = canvas.GetHicon();
        try { using var icon = Drawing.Icon.FromHandle(handle); return (Drawing.Icon)icon.Clone(); }
        finally { DestroyIcon(handle); }
    }

    public void Dispose()
    {
        icon.Visible = false;
        icon.Dispose();
        current?.Dispose();
        menu.Dispose();
    }
}
