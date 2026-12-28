using System.Collections.Concurrent;
using System.Text.Json;
using CVScout.JobFinder;

namespace CVScout.Tests.JobFinder;

/// <summary>A pretend web that remembers what it was asked.</summary>
internal sealed class PretendWeb
{
    private readonly ConcurrentQueue<string> asked = new();

    public PretendWeb(Func<HttpRequestMessage, WebAnswer> answer) => Web = new((request, _) =>
    {
        asked.Enqueue(request.RequestUri!.AbsoluteUri);
        return Task.FromResult(answer(request));
    });

    public Web Web { get; }
    public string[] Requests => [.. asked];

    public static WebAnswer Json(object value, int status = 200) => new(status, JsonSerializer.SerializeToUtf8Bytes(value));
}

/// <summary>Time that only passes when someone sleeps.</summary>
internal sealed class PretendClock
{
    private readonly Lock changing = new();

    public PretendClock() => Clock = new(() => Seconds, async (seconds, stop) =>
    {
        stop.ThrowIfCancellationRequested();
        lock (changing) Seconds += seconds;
        var once = OnSleep;
        OnSleep = null;
        once?.Invoke();
        await Task.Yield();
    });

    public Clock Clock { get; }
    public double Seconds { get; private set; } = 100;

    /// <summary>Done once, during the next sleep.</summary>
    public Action? OnSleep { get; set; }
}

internal static class Wanted
{
    public static readonly Profile Profile = new()
    {
        PayMin = 100_000, PayMax = 200_000, DesiredSalary = 150_000, YearsMin = 0, YearsMax = 10, Workplaces = [Workplace.Remote, Workplace.Hybrid, Workplace.Onsite],
        PreferRemote = true, PreferredPlaces = ["Seattle, WA"], AnywhereInUs = true, Notes = "", JobTitles = [], Industries = [], FindCompanies = true,
    };

    public static readonly Filter Filter = new(Profile);

    public static async Task Problem(string words, Func<Task> work) => Assert.Contains(words, (await Assert.ThrowsAnyAsync<SiteProblem>(work)).Message);
}
