using System.ComponentModel;
using System.Globalization;
using System.Windows.Automation;
using static Limits.App.Ui;

namespace Limits.App;

internal sealed class ConnectDialog : Window
{
    private readonly MonitorService monitor;
    private readonly Service service;
    private readonly Account? existing;
    private readonly ComboBox ways = new() { DisplayMemberPath = nameof(Connection.Title), MinHeight = 34 };
    private readonly TextBox label = new() { MaxLength = 80, MinHeight = 34 };
    private readonly PasswordBox secret = new() { MaxLength = 16384, MinHeight = 34 };
    private readonly TextBox remaining = new() { MaxLength = 16, MinHeight = 34 };
    private readonly TextBox total = new() { Text = "100", MaxLength = 16, MinHeight = 34 };
    private readonly TextBox clock = new() { MaxLength = 5, Text = "00:00", MinHeight = 34 };
    private readonly DatePicker date = new() { SelectedDate = DateTime.Today.AddDays(7), MinHeight = 34 };
    private readonly ComboBox cycle = new() { ItemsSource = new[] { "Неделя", "Месяц" }, SelectedIndex = 0, MinHeight = 34 };
    private readonly StackPanel options = new();
    private readonly StackPanel form = new();
    private readonly TextBlock error = Text("", 13, Danger, top: 12);
    private readonly Button save;
    private readonly Button cancel;
    private bool busy;
    private CancellationTokenSource? inProgress;

    public ConnectDialog(Window owner, MonitorService monitor, Service service, Account? existing = null)
    {
        Owner = owner;
        this.monitor = monitor;
        this.service = service;
        this.existing = existing;
        Title = existing == null ? "Подключение" : "Настройки подключения";
        Background = Base;
        Foreground = Ink;
        FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI");
        Width = Math.Min(460, SystemParameters.WorkArea.Width * .95);
        MaxHeight = SystemParameters.WorkArea.Height * .93;
        SizeToContent = SizeToContent.Height;
        ShowInTaskbar = false;
        ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        var layout = new DockPanel { Margin = new Thickness(22) };
        save = Button("Подключить", async () => await Save(), true);
        save.IsDefault = true;
        cancel = Button("Отмена", () => { if (busy) inProgress?.Cancel(); else Close(); });
        cancel.IsCancel = true;
        var actions = Split(cancel, save);
        DockPanel.SetDock(actions, Dock.Bottom);
        actions.Margin = new Thickness(0,16,0,0);
        layout.Children.Add(actions);
        form.Children.Add(Identity(service, service.Name, service.IsApi ? "API" : "Подписка"));
        form.Children.Add(Text(service.Help, 13, Muted, top: 12));
        label.Text = existing?.Label ?? "";
        Field(form, "Название аккаунта (необязательно)", label);
        ways.ItemsSource = service.Ways;
        Field(form, "Способ подключения", ways);
        form.Children.Add(options);
        form.Children.Add(error);
        if (existing?.Entry is { } entry)
        {
            remaining.Text = entry.Remaining.ToString("G", CultureInfo.CurrentCulture);
            total.Text = entry.Total.ToString("G", CultureInfo.CurrentCulture);
            date.SelectedDate = existing.Last?.Limits.FirstOrDefault()?.Reset?.LocalDateTime.Date ?? entry.Reset.Date;
            clock.Text = entry.Reset.ToString("HH:mm", CultureInfo.InvariantCulture);
            cycle.SelectedIndex = entry.Monthly ? 1 : 0;
        }
        ways.SelectionChanged += (_, _) => ShowOptions();
        ways.SelectedItem = existing?.Connection ?? service.Ways[0];
        layout.Children.Add(new ScrollViewer { Content = form, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        Content = layout;
    }

    private static void Field(Panel panel, string title, Control input)
    {
        panel.Children.Add(Text(title, 13, bold: true, top: 14, bottom: 5));
        AutomationProperties.SetName(input, title);
        panel.Children.Add(input);
    }

    private void ShowOptions()
    {
        if (ways.SelectedItem is not Connection way) return;
        options.Children.Clear();
        error.Text = "";
        secret.Clear();
        save.Content = way.Kind switch
        {
            Method.Web => "Открыть вход",
            Method.Manual or Method.StatusLine => "Сохранить",
            _ => "Проверить и сохранить"
        };
        if (way.Kind == Method.Api)
        {
            var previous = existing?.Connection == way && !string.IsNullOrWhiteSpace(existing.Key);
            Field(options, previous ? "Новый ключ (оставьте пустым для прежнего)" : "Ключ API", secret);
            options.Children.Add(Text("Ключ шифруется для вашей учётной записи Windows. Используйте отдельный ключ с минимальными правами.", 12, Muted, top: 7));
        }
        else if (way.Kind == Method.Web)
        {
            options.Children.Add(Text("Войдите на сайте " + new Uri(way.Url!).Host +
                " в отдельном окне. После входа нажмите «Я вошёл · проверить». Для каждого аккаунта создаётся свой профиль WebView2.", 13, Muted, top: 12));
        }
        else if (way.Kind == Method.Manual)
        {
            Field(options, "Осталось", remaining);
            Field(options, "Всего (100 для процентов)", total);
            Field(options, "Период", cycle);
            Field(options, "Следующий сброс", date);
            Field(options, "Местное время (ЧЧ:ММ)", clock);
        }
        else if (way.Kind == Method.StatusLine)
        {
            options.Children.Add(Text("Укажите эту команду в statusLine Claude Code вручную. Приложение само не меняет его настройки.", 13, Muted, top: 12));
            var command = new TextBox { Text = "\"" + Environment.ProcessPath + "\" --status-line", IsReadOnly = true, TextWrapping = TextWrapping.Wrap };
            Field(options, "Команда для передачи лимитов", command);
        }
        else if (way.Kind != Method.Hermes)
        {
            var cmd = UsageCommand.For(new Account { ServiceId = service.Id, Kind = way.Kind, Variant = way.Variant });
            options.Children.Add(Text("Для проверки запускается локальная команда", 13, Muted, top: 12));
            var preview = Text(cmd.Tool + " " + string.Join(" ", cmd.Arguments), 13, top: 6);
            preview.FontFamily = new FontFamily("Consolas");
            options.Children.Add(preview);
        }
    }

    private ManualEntry Entry()
    {
        static double Amount(string input) => double.TryParse(input.Trim().Replace(',', '.'), NumberStyles.AllowDecimalPoint,
            CultureInfo.InvariantCulture, out var n) && double.IsFinite(n) ? n : throw new LimitsException("Укажите числа в полях остатка и лимита.");
        if (!TimeOnly.TryParseExact(clock.Text.Trim(), "HH:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out var time)
            || date.SelectedDate == null) throw new LimitsException("Проверьте дату и время сброса.");
        var reset = date.SelectedDate.Value.Date + time.ToTimeSpan();
        if (reset <= DateTime.Now || TimeZoneInfo.Local.IsInvalidTime(reset)) throw new LimitsException("Выберите будущее время сброса.");
        return new ManualEntry(Amount(remaining.Text), Amount(total.Text), reset, cycle.SelectedIndex == 1, DateTimeOffset.Now);
    }

    private async Task Save()
    {
        if (busy || ways.SelectedItem is not Connection way || monitor.Demo) return;
        busy = true;
        using var request = new CancellationTokenSource();
        inProgress = request;
        form.IsEnabled = save.IsEnabled = false;
        cancel.IsCancel = false;
        cancel.Content = "Прервать";
        error.Text = "";
        var title = save.Content;
        save.Content = "Проверяю…";
        var same = existing?.Connection == way;
        var account = new Account
        {
            Id = existing?.Id ?? Guid.NewGuid(), ServiceId = service.Id, Kind = way.Kind,
            WebProfile = way.Kind == Method.Web ? Guid.NewGuid() : null,
            Variant = way.Variant, Label = label.Text.Trim()
        };
        bool committed = false;
        try
        {
            if (way.Kind == Method.Manual) account.Entry = Entry();
            if (way.Kind == Method.Api)
            {
                account.Key = secret.Password.Trim();
                if (account.Key.Length == 0 && same) account.Key = existing?.Key;
                if (string.IsNullOrWhiteSpace(account.Key)) throw new LimitsException("Введите ключ.");
            }
            try { account.Last = await monitor.Get(account, this, request.Token); }
            catch (LimitsException e) when (way.Kind == Method.StatusLine) { account.Error = e.Message; }
            request.Token.ThrowIfCancellationRequested();
            monitor.Update(account, existing);
            committed = true;
            if (existing?.Kind == Method.Web)
                try { await monitor.CleanProfile(existing); } catch (LimitsException e) { Notice(this, e.Message); }
        }
        catch (Exception e)
        {
            error.Text = MonitorService.Error(e);
            if (account.Kind == Method.Web)
            {
                try { await monitor.CleanProfile(account); }
                catch (LimitsException cleanup) { error.Text += " " + cleanup.Message; }
            }
        }
        finally
        {
            busy = false;
            inProgress = null;
            cancel.Content = "Отмена";
            cancel.IsCancel = true;
            form.IsEnabled = cancel.IsEnabled = save.IsEnabled = true;
            save.Content = title;
        }
        if (committed) DialogResult = true;
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        if (busy) { inProgress?.Cancel(); e.Cancel = true; }
        else secret.Clear();
        base.OnClosing(e);
    }
}
