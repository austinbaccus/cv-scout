using System.Globalization;

namespace CVScout.Core;

/// <summary>The profile while the user types in it. Numbers and lists are the text as typed, so an empty field or a new line stays as it is.</summary>
public sealed record ProfileForm
{
    public string PayMin { get; init; }
    public string PayMax { get; init; }
    public string DesiredSalary { get; init; }
    public string YearsMin { get; init; }
    public string YearsMax { get; init; }

    /// <summary>One per line.</summary>
    public string JobTitles { get; init; }

    /// <summary>One per line.</summary>
    public string Industries { get; init; }
    public Items<Workplace> Workplaces { get; init; }
    public bool PreferRemote { get; init; }
    public bool AnywhereInUs { get; init; }
    public bool FindCompanies { get; init; }
    public Items<string> Places { get; init; }

    /// <summary>Typed, but not added yet.</summary>
    public string NewPlace { get; init; } = "";
    public string Notes { get; init; }

    public ProfileForm(Profile profile)
    {
        static string Number(int number) => number.ToString(CultureInfo.InvariantCulture);
        (PayMin, PayMax, DesiredSalary) = (Number(profile.PayMin), Number(profile.PayMax), Number(profile.DesiredSalary));
        (YearsMin, YearsMax) = (Number(profile.YearsMin), Number(profile.YearsMax));
        (JobTitles, Industries) = (string.Join('\n', profile.JobTitles), string.Join('\n', profile.Industries));
        (Workplaces, Places, Notes) = (profile.Workplaces, profile.PreferredPlaces, profile.Notes);
        (PreferRemote, AnywhereInUs, FindCompanies) = (profile.PreferRemote, profile.AnywhereInUs, profile.FindCompanies);
    }

    public ProfileForm With(Workplace workplace, bool isWanted) =>
        this with { Workplaces = (isWanted ? Workplaces.Append(workplace).Distinct() : Workplaces.Where(other => other != workplace)).Order().ToItems() };

    public ProfileForm AddPlace()
    {
        var name = NewPlace.Trim();
        var isNew = name != "" && !Places.Any(place => string.Equals(place, name, StringComparison.OrdinalIgnoreCase));
        return this with { NewPlace = "", Places = isNew ? [.. Places, name] : Places };
    }

    public ProfileForm RemovePlace(string name) => this with { Places = Places.Where(place => place != name).ToItems() };

    public Profile Profile()
    {
        // People also write "$120,000".
        static int Number(string text, string name) =>
            int.TryParse(text.Replace("$", "").Replace(",", "").Replace(" ", ""), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var number)
                ? number : throw new Problem($"{name} has to be a whole number");
        static Items<string> Lines(string text) =>
            text.Split(['\n', '\r'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToItems();
        return new()
        {
            PayMin = Number(PayMin, "The lowest pay"), PayMax = Number(PayMax, "The highest pay"),
            DesiredSalary = Number(DesiredSalary, "The desired salary"), YearsMin = Number(YearsMin, "The fewest years"),
            YearsMax = Number(YearsMax, "The most years"), Workplaces = Workplaces, PreferRemote = PreferRemote,
            // A place that was typed but not added yet counts too.
            PreferredPlaces = AddPlace().Places,
            AnywhereInUs = AnywhereInUs, Notes = Notes, JobTitles = Lines(JobTitles), Industries = Lines(Industries), FindCompanies = FindCompanies,
        };
    }
}
