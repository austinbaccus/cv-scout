namespace CVScout.Core;

/// <summary>
/// Where the user is in the jobs: which circle, which of its jobs, which page of them and which job. The page asks for <see cref="Query"/> and hands over
/// what it gets.
/// </summary>
public sealed class JobBrowser
{
    /// <summary>The first job on the page. It's not a page number, so that a window of another size stays at the same jobs.</summary>
    private int position;
    private JobPage? page;
    private long? picked;

    /// <summary>The user stepped onto a page that isn't here yet, to its first or last job.</summary>
    private Edge? enters;
    private enum Edge { First, Last }

    /// <summary>null while no circle is open.</summary>
    public JobStage? Stage { get; private set; }
    public JobList List { get; private set; } = JobList.All;

    public string Search { get; set { if (field != value) { field = value; GoToTop(); } } } = "";

    public bool? Remote { get; set { if (field != value) { field = value; GoToTop(); } } }

    /// <summary>What the user has to do. It only means something for applications that need attention.</summary>
    public Attention? Attention { get; set { if (field != value) { field = value; GoToTop(); } } }

    /// <summary>Without a column to sort by, the best matches come first.</summary>
    public JobSort Sort { get; private set; }
    public bool IsDescending { get; private set; }

    /// <summary>How many fit in the window.</summary>
    public int Rows { get; private set; } = 20;

    public JobQuery Query => new(List)
    {
        Search = Search, Remote = Remote, Sort = Sort, Descending = IsDescending, Stage = Stage, Attention = Attention,
        // One more than fits, to know which job slides in when the last one is decided.
        Limit = Rows + 1, Offset = PageNumber * Rows,
    };

    /// <summary>null until the first page is here.</summary>
    public Items<Job>? Jobs => page?.Items.Take(Rows).ToItems();
    public Job? Current => page?.Items.FirstOrDefault(job => job.Id == picked) ?? page?.Items.FirstOrDefault();
    public int Total => page?.Total ?? 0;

    /// <summary>Counted from 0.</summary>
    public int PageNumber => position / Rows;
    public int PageCount => Math.Max(1, (Total + Rows - 1) / Rows);

    public void Show(JobPage shown)
    {
        page = shown;
        // The last page can empty out while the user decides on its jobs.
        if (position > 0 && position >= shown.Total) position = Math.Max(0, shown.Total - 1);
        if (enters is not { } edge || shown.Offset != PageNumber * Rows) return;
        enters = null;
        picked = (edge == Edge.First ? shown.Items.FirstOrDefault() : shown.Items.Take(Rows).LastOrDefault())?.Id;
    }

    public void Fit(int rows) => Rows = Math.Clamp(rows, 1, 199);

    /// <summary>Opens a circle with all of its jobs, or closes the one that's open.</summary>
    public void Open(JobStage? stage)
    {
        (Stage, List, Attention, page) = (stage, JobList.All, null, null);
        if (Sort == JobSort.Progress && stage?.IsUnderway != true) (Sort, IsDescending) = (JobSort.Best, false);
        GoToTop();
    }

    /// <summary>Shows only the jobs of the circle that are on this list too.</summary>
    public void NarrowTo(JobList list)
    {
        List = list;
        GoToTop();
    }

    /// <summary>
    /// A third time on the same column goes back to the best matches first. Pay, dates and fit start from the highest, newest and best.
    /// </summary>
    public void SortBy(JobSort column)
    {
        var startsDown = column is JobSort.Pay or JobSort.Posted or JobSort.Fit;
        (Sort, IsDescending) = Sort != column ? (column, startsDown) : IsDescending == startsDown ? (column, !startsDown) : (JobSort.Best, false);
        GoToTop();
    }

    public void Pick(long id) => (picked, enters) = (id, null);

    public void TurnPage(int by)
    {
        var next = PageNumber + by;
        if (next >= 0 && next < PageCount) (position, enters) = (next * Rows, Edge.First);
    }

    public void Step(int by)
    {
        // Until the new page is here, there is nothing to step through.
        if (page is null || Current is not { } current || page.Offset != PageNumber * Rows) return;
        var next = IndexOf(current.Id) + by;
        if (next < 0)
        {
            if (PageNumber == 0) return;
            TurnPage(-1);
            enters = Edge.Last;
        }
        else if (next >= Rows)
        {
            TurnPage(1);
        }
        else if (next < page.Items.Count)
        {
            picked = page.Items[next].Id;
        }
    }

    /// <summary>Call it when a job is about to leave the list. If it's the open one, the one below opens.</summary>
    public void Leave(long id)
    {
        if (page is null || Current is not { } current || IndexOf(id) is not (>= 0 and var index)) return;
        picked = current.Id != id ? current.Id : (page.Items.ElementAtOrDefault(index + 1) ?? page.Items.ElementAtOrDefault(index - 1))?.Id;
    }

    private int IndexOf(long id) => page!.Items.Index().FirstOrDefault(job => job.Item.Id == id, (-1, null!)).Index;

    private void GoToTop() => (position, picked, enters) = (0, null, null);
}
