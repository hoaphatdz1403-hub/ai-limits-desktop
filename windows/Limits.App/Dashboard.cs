using System.ComponentModel;
using System.Windows.Automation;
using System.Windows.Input;
using static Limits.App.Ui;

namespace Limits.App;

internal sealed class Dashboard : Window
{
    internal enum Page { Overview, Catalog, Settings }
    private readonly MonitorService monitor;
    private readonly StackPanel content = new();
    private readonly ScrollViewer scroll;
    private readonly TextBlock subtitle = Text("", 12, Muted, top: 3);
    private readonly Button refresh;
    private readonly Dictionary<Page, Button> tabs = [];
    private readonly TextBox filter = new() { MinHeight = 34, Margin = new Thickness(0,0,0,10) };
    private readonly StackPanel list = new();
    private Page page;
    private readonly DockPanel layout = new();
    internal bool Exiting { get; set; }
    internal int RowCount => content.Children.Count;
    internal bool DialogOpen { get; private set; }

    internal Dashboard(MonitorService service)
    {
        monitor = service;
        Title = "Лимиты";
        FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI");
        FontSize = 14;
        Background = Base;
        Foreground = Ink;
        Width = 486;
        Height = Math.Min(744, SystemParameters.WorkArea.Height - 20);
        MinWidth = 402;
        MinHeight = 360;
        ShowInTaskbar = true;
        UseLayoutRounding = true;
        var head = new StackPanel { Margin = new Thickness(20,16,20,12) };
        var title = new StackPanel();
        title.Children.Add(Text("Лимиты", 25, bold: true));
        title.Children.Add(subtitle);
        refresh = Button("Обновить", async () => await monitor.Refresh(), true, "Обновить все аккаунты (F5)");
        head.Children.Add(Split(title, refresh));
        var nav = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, Columns = 3, Margin = new Thickness(0,16,0,0) };
        foreach (var (target, name) in new[] { (Page.Overview, "Обзор"), (Page.Catalog,"Сервисы"), (Page.Settings,"Настройки") })
        {
            var tab = Button(name, () => Navigate(target));
            tab.Margin = new Thickness(2,0,2,0);
            tabs[target] = tab;
            nav.Children.Add(tab);
        }
        head.Children.Add(nav);
        DockPanel.SetDock(head, Dock.Top);
        layout.Children.Add(head);
        var footer = Split(Text("Закрытие окна оставляет значок в трее", 12, Muted),
            Button("Выйти", () => Application.Current.Shutdown(), hint: "Закрыть приложение"));
        footer.Margin = new Thickness(20,10,20,12);
        DockPanel.SetDock(footer, Dock.Bottom);
        layout.Children.Add(footer);
        content.Margin = new Thickness(20,4,20,2);
        scroll = new ScrollViewer { Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, PanningMode = PanningMode.VerticalOnly };
        layout.Children.Add(scroll);
        Content = layout;
        AutomationProperties.SetName(filter, "Поиск по сервисам");
        filter.TextChanged += (_, _) => BuildCatalog();
        PreviewKeyDown += async (_, e) =>
        {
            if (e.Key == Key.Escape) Hide();
            if (e.Key == Key.F5) await monitor.Refresh();
        };
        monitor.Changed += Update;
        Navigate(monitor.Settings.Accounts.Count == 0 ? Page.Catalog : Page.Overview);
    }

    internal void Open(Page? target = null)
    {
        if (DialogOpen) { OwnedWindows.Cast<Window>().LastOrDefault()?.Activate(); return; }
        if (target != null) Navigate(target.Value);
        else Update();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        if (!IsVisible)
        {
            var area = SystemParameters.WorkArea;
            Left = Math.Max(area.Left, area.Right - Width - 12);
            Top = Math.Max(area.Top, area.Bottom - Height - 12);
            Show();
        }
        Activate();
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        if (!Exiting && !Application.Current.Dispatcher.HasShutdownStarted)
        {
            e.Cancel = true;
            Hide();
        }
        base.OnClosing(e);
    }

    internal void Navigate(Page next)
    {
        page = next;
        foreach (var (key, button) in tabs)
        {
            button.Background = key == page ? Tint : Surface;
            button.Foreground = key == page ? Brand : Ink;
            button.BorderBrush = key == page ? Brand : Line;
        }
        scroll.ScrollToTop();
        Render();
    }

    internal void Update()
    {
        Header();
        if (page == Page.Overview) Render();
    }

    private void Header()
    {
        var count = monitor.Settings.Accounts.Count;
        subtitle.Text = monitor.Demo ? "Демонстрационные данные" :
            monitor.Refreshing ? "Получаю данные…" : count == 0 ? "Подключите первый сервис" :
            $"Аккаунтов {count}   ·   интервал {monitor.Settings.Interval} мин";
        refresh.IsEnabled = !monitor.Refreshing && count > 0 && !monitor.Demo;
    }

    private void Render()
    {
        Header();
        content.Children.Clear();
        if (monitor.StorageError is { } warning) content.Children.Add(Text(warning, 13, Danger, bottom: 8));
        if (page == Page.Catalog)
        {
            content.Children.Add(Text("Поиск по сервисам", 13, Muted, bottom: 5));
            content.Children.Add(filter);
            BuildCatalog();
            content.Children.Add(list);
        }
        else if (page == Page.Settings) BuildSettings();
        else
        {
            if (monitor.Settings.Accounts.Count == 0)
            {
                var panel = new StackPanel();
                panel.Children.Add(Text("Лимиты в одном месте", 18, bold: true));
                panel.Children.Add(Text("Выберите сервис, чтобы видеть остаток, время сброса и баланс API.", 14, Muted, top: 8, bottom: 16));
                panel.Children.Add(Button("Выбрать сервис", () => Navigate(Page.Catalog), true));
                content.Children.Add(Card(panel));
            }
            else
            {
                foreach (var account in monitor.Settings.Accounts) content.Children.Add(AccountCard(account));
                content.Children.Add(Button("＋  Добавить аккаунт", () => Navigate(Page.Catalog)));
            }
        }
    }

    private UIElement AccountCard(Account account)
    {
        var panel = new StackPanel();
        var data = account.Last;
        var detail = new[] { data?.Plan, account.Kind == Method.Manual ? "Вручную" : account.Connection.Title }
            .Where(s => !string.IsNullOrEmpty(s));
        var menu = Button("•••", () => { }, hint: "Действия с аккаунтом " + account.Name);
        menu.IsEnabled = !monitor.Demo && !monitor.Busy(account);
        menu.Padding = new Thickness(10,5,10,5);
        menu.Click += (_, _) => Actions(account, menu);
        panel.Children.Add(Split(Identity(account.Service, account.Name, string.Join("  ·  ",detail)), menu));

        if (data != null)
        {
            var now = DateTimeOffset.UtcNow;
            foreach (var m in data.Limits)
            {
                var expired = m.Expired(now);
                var brush = expired ? Muted : Gauge(m.Level);
                var line = Split(Text(m.Name, 14, m.Extra ? Muted : Ink), Text(expired ? "—" : m.Percent, 15, brush, true));
                line.Margin = new Thickness(0,12,0,5);
                panel.Children.Add(line);
                var track = new Grid { Height = 7, Background = Brushes.Transparent };
                track.Children.Add(new Border { Background = Line, CornerRadius = new CornerRadius(3.5) });
                var fill = new Border { Background = brush, CornerRadius = new CornerRadius(3.5),
                    HorizontalAlignment = HorizontalAlignment.Left };
                track.Children.Add(fill);
                track.SizeChanged += (_, _) => fill.Width = expired ? 0 : track.ActualWidth * Math.Clamp(m.Left, 0, 1);
                panel.Children.Add(track);
                var info = string.Join("  ·  ", new[] { expired ? null : m.Detail, Reset(m.Reset, now) }.Where(t => !string.IsNullOrWhiteSpace(t)));
                if (info.Length > 0) panel.Children.Add(Text(info, 12, Muted, top: 5));
            }
            foreach (var figure in data.Amounts)
            {
                var row = Split(Text(figure.Title, 13, Muted), Text(figure.Format(), figure.IsBalance ? 17 : 14,
                    figure.Value < 0 ? Danger : Ink, true));
                row.Margin = new Thickness(0,10,0,0);
                panel.Children.Add(row);
            }
            if (data.Note is { } note) panel.Children.Add(Text(note, 12, Muted, top: 8));
        }
        if (account.Error is { } error)
        {
            var retry = account.NextAttempt is { } retryAt && retryAt > DateTimeOffset.UtcNow ? " Повтор после " + Stamp(retryAt) + "." : "";
            panel.Children.Add(Text(error + retry, 13, Danger, top: 10));
        }
        var updated = monitor.Busy(account) ? "Проверяю…" : data == null ? "Нет данных" :
            (account.Error != null ? "Последние данные · " : "Обновлено · ") + Stamp(data.Fetched);
        if (monitor.Settings.Pinned == account.Id) updated += "   ·   В трее";
        panel.Children.Add(Text(updated, 12, account.Error == null ? Muted : Amber, top: 10));
        return Card(panel);
    }

    private void Actions(Account account, Button button)
    {
        var menu = new ContextMenu { PlacementTarget = button, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        void Item(string name, Action click)
        {
            var item = new MenuItem { Header = name };
            item.Click += (_, _) => click();
            menu.Items.Add(item);
        }
        var settings = monitor.Settings;
        var index = settings.Accounts.IndexOf(account);
        if (index < 0) return;
        Item("Изменить подключение", () => Connect(account.Service, account));
        Item(settings.Pinned == account.Id ? "Снять закрепление" : "Закрепить в трее", () =>
        {
            settings.Pinned = settings.Pinned == account.Id ? null : account.Id;
            Persist();
        });
        void Move(int shift)
        {
            settings.Accounts.Remove(account);
            settings.Accounts.Insert(index + shift, account);
            Persist();
        }
        if (index > 0) Item("Выше", () => Move(-1));
        if (index < settings.Accounts.Count - 1) Item("Ниже", () => Move(1));
        menu.Items.Add(new Separator());
        Item("Отключить", async () =>
        {
            if (MessageBox.Show(this, $"Удалить подключение «{account.Name}» и его локальные данные?",
                "Отключение", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes) return;
            try { await monitor.Remove(account); }
            catch (Exception e) { Notice(this, MonitorService.Error(e)); }
        });
        menu.IsOpen = true;
    }

    private void Persist()
    {
        if (!monitor.Save() && monitor.StorageError is { } error) Notice(this, error);
        Render();
        ((LimitsApplication)Application.Current).DrawIcon();
    }

    private void BuildCatalog()
    {
        list.Children.Clear();
        var search = filter.Text.Trim();
        var matches = Limits.Core.Catalog.All.Where(s => s.Name.Contains(search, StringComparison.OrdinalIgnoreCase)
            || s.Id.Contains(search, StringComparison.OrdinalIgnoreCase)
            || s.Ways.Any(w => w.Title.Contains(search, StringComparison.OrdinalIgnoreCase))).ToArray();
        if (matches.Length == 0) list.Children.Add(Text("Сервис не найден", color: Muted, top: 12));
        foreach (var group in matches.GroupBy(s => s.IsApi))
        {
            list.Children.Add(Text(group.Key ? "Балансы и расходы API" : "Подписки и лимиты", 15, bold: true, top: 6, bottom: 9));
            foreach (var service in group)
            {
                var count = monitor.Settings.Accounts.Count(a => a.ServiceId == service.Id);
                var action = Button(count > 0 ? "Ещё" : "Добавить", () => Connect(service), hint: "Добавить " + service.Name);
                action.IsEnabled = !monitor.Demo;
                var info = service.Ways[0].Title + (count > 0 ? "  ·  " + count + " подкл." : "");
                list.Children.Add(Card(Split(Identity(service, service.Name, info), action), 7));
            }
        }
    }

    private void Connect(Service service, Account? old = null)
    {
        if (monitor.Demo || DialogOpen || (old != null && monitor.Busy(old))) return;
        DialogOpen = true;
        if (old != null) monitor.BeginEdit(old);
        var saved = false;
        try { saved = new ConnectDialog(this, monitor, service, old).ShowDialog() == true; }
        finally
        {
            if (old != null) monitor.EndEdit(old);
            DialogOpen = false;
        }
        if (saved) Navigate(Page.Overview); else Update();
    }

    private void BuildSettings()
    {
        var s = monitor.Settings;
        var pane = new StackPanel { IsEnabled = !monitor.Demo };
        pane.Children.Add(Text("Значок в трее", 16, bold: true, bottom: 9));
        var pin = new ComboBox { MinHeight = 35 };
        pin.Items.Add("Наименьший остаток");
        foreach (var account in s.Accounts) pin.Items.Add(account);
        pin.SelectedIndex = s.Accounts.FindIndex(a => a.Id == s.Pinned) + 1;
        pin.SelectionChanged += (_, _) => { s.Pinned = (pin.SelectedItem as Account)?.Id; Persist(); };
        AutomationProperties.SetName(pin, "Аккаунт для значка в трее");
        pane.Children.Add(pin);
        CheckBox Option(string title, bool value, Action<bool> set)
        {
            var control = new CheckBox { Content = title, IsChecked = value, Margin = new Thickness(0,12,0,0), Foreground = Ink };
            control.Click += (_, _) => set(control.IsChecked == true);
            return control;
        }
        pane.Children.Add(Option("Показывать остаток цифрами", s.Digits, v => { s.Digits = v; Persist(); }));
        pane.Children.Add(Option("Предупреждать при остатке ниже 10%", s.Notify, v => { s.Notify = v; Persist(); }));
        content.Children.Add(Card(pane));
        var polling = new StackPanel { IsEnabled = !monitor.Demo };
        polling.Children.Add(Text("Обновление и запуск", 16, bold: true, bottom: 9));
        int[] options = [2,5,15,30,60];
        var interval = new ComboBox { ItemsSource = options.Select(i => $"Каждые {i} мин").ToArray(), SelectedIndex = Array.IndexOf(options, s.Interval) };
        AutomationProperties.SetName(interval, "Интервал обновления");
        interval.SelectionChanged += (_, _) => { if (interval.SelectedIndex >= 0) { s.Interval = options[interval.SelectedIndex]; Persist(); } };
        polling.Children.Add(interval);
        try
        {
            var start = Option("Запускать при входе в Windows", !monitor.Demo && LoginItem.Enabled, enabled =>
            {
                try { LoginItem.Enabled = enabled; }
                catch (Exception) { Notice(this, "Windows не разрешила изменить автозагрузку."); Render(); }
            });
            polling.Children.Add(start);
        }
        catch (Exception) { polling.Children.Add(Text("Автозагрузка недоступна.", 13, Danger, top: 8)); }
        content.Children.Add(Card(polling));
        content.Children.Add(Card(Text("Ключи и настройки хранятся в профиле Windows. Приложение запрашивает данные только после добавления аккаунта. Чтобы отключить его, откройте меню ••• в обзоре.", 13, Muted)));
        content.Children.Add(Text("Лимиты  ·  1.1.0", 12, Muted, top: 6));
    }
}
