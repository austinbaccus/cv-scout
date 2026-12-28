using System.Collections.Concurrent;
using System.Diagnostics;

namespace CVScout.JobFinder;

/// <summary>Time for the finder. Tests use a pretend one, so they don't have to wait.</summary>
/// <param name="Now">Seconds since some moment. It never goes back.</param>
internal sealed record Clock(Func<double> Now, Func<double, CancellationToken, Task> Sleep)
{
    public static readonly Clock Real = new(
        () => Stopwatch.GetElapsedTime(0).TotalSeconds, (seconds, stop) => Task.Delay(TimeSpan.FromSeconds(seconds), stop));
}

/// <summary>
/// Keeps requests to one server apart, whichever task makes them. Workday doesn't say how fast it may be asked, and refuses for a minute
/// after too much. In tests it allowed 5 to 8 requests a minute, counted over all companies on a server. So the finder slows down each time
/// it's refused, and only slowly speeds up again.
/// </summary>
internal sealed class Pace
{
    /// <summary>How long to leave a server alone after it said "too many requests".</summary>
    public const double Pause = 65;
    private const double Slowest = 30;

    private readonly Lock changing = new();
    private readonly double fastest;
    private readonly Clock clock;
    private double next;

    public Pace(double fastest, Clock clock) => (this.fastest, this.clock, Seconds) = (fastest, clock, fastest);

    public double Seconds { get; private set; }
    public double ClosedUntil { get; private set; }

    public async Task Wait(CancellationToken stop)
    {
        while (true)
        {
            double turn;
            lock (changing)
            {
                turn = Math.Max(Math.Max(next, ClosedUntil), clock.Now());
                next = turn + Seconds;
            }
            await clock.Sleep(Math.Max(0, turn - clock.Now()), stop).ConfigureAwait(false);
            // The server may have refused another request during the sleep. Then this one waits too.
            lock (changing)
                if (turn >= ClosedUntil) return;
        }
    }

    public void Allowed()
    {
        lock (changing) Seconds = Math.Max(fastest, Seconds * 0.998);
    }

    public void Refused()
    {
        lock (changing)
        {
            // Requests that were already on their way are refused too, and count once.
            if (ClosedUntil <= clock.Now()) Seconds = Math.Min(Slowest, Math.Max(Seconds, 0.1) * 2);
            next = ClosedUntil = clock.Now() + Pause;
        }
    }
}

/// <summary>The paces of all servers.</summary>
internal sealed class Paces(Clock clock)
{
    private readonly ConcurrentDictionary<string, Pace> workday = new();

    public Pace SmartRecruiters { get; } = new(0.25, clock);

    /// <summary>Of a Workday server, such as "wd1". Many companies share one.</summary>
    public Pace Workday(string server) => workday.GetOrAdd(server, _ => new(12, clock));
}
