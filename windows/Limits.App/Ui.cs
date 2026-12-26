using Microsoft.Win32;
using System.Globalization;
using System.Windows.Automation;

namespace Limits.App;

internal static class Ui
{
    internal static bool Dark { get; private set; }
    internal static void SetTheme()
    {
        try
        {
            Dark = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                "AppsUseLightTheme", 1) is 0;
        }
        catch (Exception) { Dark = false; }
    }
    internal static SolidColorBrush Color(string hex)
    {
        var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));
        brush.Freeze();
        return brush;
    }
    internal static Brush Base => SystemParameters.HighContrast ? SystemColors.WindowBrush : Color(Dark ? "#181C23" : "#F3F5F8");
    internal static Brush Surface => SystemParameters.HighContrast ? SystemColors.WindowBrush : Color(Dark ? "#232932" : "#FFFFFF");
    internal static Brush Line => SystemParameters.HighContrast ? SystemColors.WindowTextBrush : Color(Dark ? "#363F4A" : "#E0E5EB");
    internal static Brush Ink => SystemParameters.HighContrast ? SystemColors.WindowTextBrush : Color(Dark ? "#EDF1F7" : "#15243A");
    internal static Brush Muted => SystemParameters.HighContrast ? Ink : Color(Dark ? "#ADB9C8" : "#57667B");
    internal static Brush Brand => SystemParameters.HighContrast ? SystemColors.HighlightBrush : Color(Dark ? "#68DEBE" : "#006C58");
    internal static Brush Tint => SystemParameters.HighContrast ? Surface : Color(Dark ? "#203D3A" : "#DFF4EC");
    internal static Brush Danger => SystemParameters.HighContrast ? Ink : Color(Dark ? "#FFACA5" : "#B63232");
    internal static Brush Amber => SystemParameters.HighContrast ? Ink : Color(Dark ? "#F5BF75" : "#955300");
    internal static Brush Gauge(int level) => level switch { 0 or 1 => Danger, 2 => Amber, _ => Brand };

    internal static TextBlock Text(string text, double size = 14, Brush? color = null, bool bold = false,
        double top = 0, double bottom = 0) => new()
    {
        Text = text, FontSize = size, FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal,
        Foreground = color ?? Ink, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center,
        Margin = new Thickness(0, top, 0, bottom)
    };
    internal static Button Button(string label, Action click, bool primary = false, string? hint = null)
    {
        var button = new Button
        {
            Content = label, Style = (Style)Application.Current.FindResource("ActionButton"),
            Background = primary ? Brand : Surface,
            Foreground = primary ? (SystemParameters.HighContrast ? SystemColors.HighlightTextBrush :
                Dark ? Color("#10241D") : Brushes.White) : Ink,
            BorderBrush = primary ? Brand : Line, BorderThickness = new Thickness(1),
            VerticalAlignment = VerticalAlignment.Center, ToolTip = hint
        };
        button.Click += (_, _) => click();
        AutomationProperties.SetName(button, hint ?? label);
        return button;
    }

    internal static Border Card(UIElement content, double bottom = 10) => new()
    {
        Child = content, Background = Surface, BorderBrush = Line, BorderThickness = new Thickness(1),
        Margin = new Thickness(0, 0, 0, bottom), Padding = new Thickness(16, 14, 16, 14), CornerRadius = new CornerRadius(12)
    };

    internal static DockPanel Split(UIElement left, UIElement right)
    {
        var row = new DockPanel();
        DockPanel.SetDock(right, Dock.Right);
        row.Children.Add(right);
        row.Children.Add(left);
        return row;
    }

    internal static Border Icon(Service service)
    {
        var text = Text(service.Icon, 15, Brushes.White, true);
        text.HorizontalAlignment = HorizontalAlignment.Center;
        return new Border
        {
            Background = Color(service.Color), Width = 34, Height = 34, CornerRadius = new CornerRadius(10),
            Margin = new Thickness(0, 0, 11, 0), Child = text, VerticalAlignment = VerticalAlignment.Center
        };
    }

    internal static DockPanel Identity(Service service, string title, string? subtitle = null)
    {
        var row = new DockPanel();
        var lines = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0,0,8,0) };
        lines.Children.Add(Text(title, 15, bold: true));
        if (!string.IsNullOrWhiteSpace(subtitle)) lines.Children.Add(Text(subtitle, 12, Muted, top: 1));
        row.Children.Add(Icon(service));
        row.Children.Add(lines);
        return row;
    }

    internal static string Reset(DateTimeOffset? reset, DateTimeOffset now)
    {
        if (reset == null) return "";
        var delta = reset.Value - now;
        if (delta <= TimeSpan.Zero) return "Срок сброса прошёл";
        if (delta.TotalMinutes < 1) return "Сброс менее чем через минуту";
        if (delta.TotalHours < 1) return $"Сброс через {Math.Ceiling(delta.TotalMinutes):0} мин";
        if (delta.TotalDays < 1) return $"Сброс через {delta.Hours} ч {delta.Minutes} мин";
        return $"Сброс {reset.Value.LocalDateTime:dd.MM в HH:mm}";
    }

    internal static string Stamp(DateTimeOffset time) => time.LocalDateTime.Date == DateTime.Today
        ? time.ToLocalTime().ToString("HH:mm", CultureInfo.InvariantCulture) : time.ToLocalTime().ToString("dd.MM HH:mm", CultureInfo.InvariantCulture);

    internal static void Notice(Window owner, string message) =>
        MessageBox.Show(owner, message, "Лимиты", MessageBoxButton.OK, MessageBoxImage.Information);
}
