using System.Net.Http;

namespace Limits.App;

internal sealed class MonitorService(SecureStore store, Preferences settings, bool demo) : IDisposable
{
    private readonly CancellationTokenSource lifetime = new();
    private readonly SemaphoreSlim slots = new(3);
    private readonly ApiClient client = new();
    private readonly HashSet<Guid> pending = [];
    private readonly HashSet<Guid> editing = [];
    private readonly Dictionary<Guid, CancellationTokenSource> running = [];
    public readonly Preferences Settings = settings;
    public bool Demo => demo;
    public bool Refreshing { get; private set; }
    public string? StorageError { get; private set; }
    public DateTimeOffset LastRefresh { get; private set; } = DateTimeOffset.MinValue;
    public event Action? Changed;
    public event Action<string,string>? Alert;
    public bool Busy(Account account) => pending.Contains(account.Id) || editing.Contains(account.Id);

    public void BeginEdit(Account account)
    {
        editing.Add(account.Id);
        if (running.TryGetValue(account.Id, out var active)) active.Cancel();
    }
    public void EndEdit(Account account) => editing.Remove(account.Id);

    public bool Save()
    {
        if (demo) return false;
        try { store.Save(Settings); StorageError = null; return true; }
        catch (Exception)
        {
            StorageError = "Не удалось записать настройки. Проверьте место на диске и доступ к профилю.";
            return false;
        }
    }

    public void Update(Account candidate, Account? old)
    {
        if (demo) return;
        var i = old == null ? Settings.Accounts.Count : Settings.Accounts.IndexOf(old);
        if (i < 0) throw LimitsException.Invalid();
        if (old == null) Settings.Accounts.Add(candidate); else Settings.Accounts[i] = candidate;
        if (!Save())
        {
            if (old == null) Settings.Accounts.Remove(candidate); else Settings.Accounts[i] = old;
            throw new LimitsException(StorageError!);
        }
        Changed?.Invoke();
    }

    public async Task Remove(Account account)
    {
        if (demo || Busy(account)) return;
        var i = Settings.Accounts.IndexOf(account);
        if (i < 0) return;
        var pin = Settings.Pinned;
        Settings.Accounts.RemoveAt(i);
        if (pin == account.Id) Settings.Pinned = null;
        if (!Save())
        {
            Settings.Pinned = pin;
            Settings.Accounts.Insert(i, account);
            throw new LimitsException(StorageError!);
        }
        Changed?.Invoke();
        if (account.Kind == Method.Web) await CleanProfile(account);
        if (account.Kind == Method.StatusLine && Settings.Accounts.All(a => a.Kind != Method.StatusLine)) store.RemoveStatus();
    }

    public async Task CleanProfile(Account account)
    {
        if (!demo && account.Kind == Method.Web && !await store.RemoveProfile(account.ProfileId))
            throw new LimitsException("Закройте приложение и удалите папку веб-профиля в %LOCALAPPDATA%\\AI Limits\\Web\\" + account.ProfileId.ToString("N"));
    }

    public async Task<Snapshot> Get(Account account, Window? owner = null, CancellationToken cancellation = default)
    {
        if (demo) throw new LimitsException("Демонстрационный режим.");
        var now = DateTimeOffset.UtcNow;
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token, cancellation);
        limit.CancelAfter(owner != null && account.Kind == Method.Web ? TimeSpan.FromMinutes(10) : TimeSpan.FromSeconds(55));
        var token = limit.Token;
        running[account.Id] = limit;
        try
        {
            var snapshot = account.Connection.Kind switch
            {
                Method.Manual => account.Entry?.Read(now) ?? throw LimitsException.Invalid(),
                Method.StatusLine => store.ReadStatus(),
                Method.Web => await WebSession.Read(account, store.Profile(account.ProfileId), owner, token),
                Method.Api or Method.Hermes => await Task.Run(() => client.Fetch(account, now, token), token),
                _ => await Task.Run(() => CommandLine.Fetch(account, token), token)
            };
            token.ThrowIfCancellationRequested();
            return snapshot.Checked();
        }
        finally { if (running.GetValueOrDefault(account.Id) == limit) running.Remove(account.Id); }
    }

    public static string Error(Exception error) => error switch
    {
        LimitsException e => e.Message,
        OperationCanceledException => "Проверка отменена или истекло время ожидания.",
        HttpRequestException => "Не удалось получить ответ. Проверьте сеть.",
        _ => "Не удалось прочитать данные. Проверьте подключение и версию приложения."
    };

    public async Task Refresh()
    {
        if (Refreshing || demo || lifetime.IsCancellationRequested) return;
        LastRefresh = DateTimeOffset.UtcNow;
        Refreshing = true;
        Changed?.Invoke();
        try { await Task.WhenAll(Settings.Accounts.ToArray().Select(RefreshAccount)); }
        finally
        {
            Refreshing = false;
            if (!lifetime.IsCancellationRequested)
            {
                if (Settings.Accounts.Count > 0) Save();
                Changed?.Invoke();
            }
        }
    }

    private async Task RefreshAccount(Account account)
    {
        if (account.NextAttempt > DateTimeOffset.UtcNow || Busy(account) || !pending.Add(account.Id)) return;
        bool acquired = false;
        try
        {
            await slots.WaitAsync(lifetime.Token);
            acquired = true;
            if (!Settings.Accounts.Contains(account) || editing.Contains(account.Id)) return;
            var next = await Get(account);
            if (!Settings.Accounts.Contains(account) || editing.Contains(account.Id)) return;
            var previous = account.Last;
            account.Last = next;
            account.Error = null;
            account.NextAttempt = null;
            if (Settings.Notify && previous != null && account.Kind != Method.Manual)
            {
                var low = next.Limits.FirstOrDefault(m => !m.Extra && !m.Expired(DateTimeOffset.UtcNow) && m.Level <= 1 &&
                    previous.Limits.Any(old => old.Name == m.Name && old.Level > m.Level));
                if (low != null) Alert?.Invoke(account.Name, $"{low.Name} · осталось {low.Percent}");
            }
        }
        catch (Exception error)
        {
            if (lifetime.IsCancellationRequested || editing.Contains(account.Id) || !Settings.Accounts.Contains(account)) return;
            account.Error = Error(error);
            account.NextAttempt = error is LimitsException { Retry: { } delay } ? DateTimeOffset.UtcNow.Add(delay) : null;
        }
        finally
        {
            if (acquired) slots.Release();
            pending.Remove(account.Id);
            if (!lifetime.IsCancellationRequested) Changed?.Invoke();
        }
    }

    public void Dispose()
    {
        lifetime.Cancel();
        client.Dispose();
    }
}
