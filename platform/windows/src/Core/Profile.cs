namespace CVScout.Core;

/// <summary>What the user is looking for.</summary>
public sealed record Profile
{
    public required int PayMin { get; init; }
    public required int PayMax { get; init; }
    public required int DesiredSalary { get; init; }
    public required int YearsMin { get; init; }
    public required int YearsMax { get; init; }
    public required Items<Workplace> Workplaces { get; init; }
    public required bool PreferRemote { get; init; }
    public required Items<string> PreferredPlaces { get; init; }
    public required bool AnywhereInUs { get; init; }
    public required string Notes { get; init; }

    /// <summary>Titles the finder looks for. Empty means its own rules for software and AI engineering.</summary>
    public required Items<string> JobTitles { get; init; }

    /// <summary>Companies in these industries are checked first and always added, and their jobs come a little earlier.</summary>
    public required Items<string> Industries { get; init; }

    /// <summary>Whether the finder may add companies by itself.</summary>
    public required bool FindCompanies { get; init; }

    internal static Profile From(Row row) => new()
    {
        PayMin = row.Number("pay_min"), PayMax = row.Number("pay_max"), DesiredSalary = row.Number("desired_salary"),
        YearsMin = row.Number("years_min"), YearsMax = row.Number("years_max"), Workplaces = row.List<Workplace>("workplaces"),
        PreferRemote = row.Flag("prefer_remote"), PreferredPlaces = row.List<string>("preferred_places"),
        AnywhereInUs = row.Flag("anywhere_in_us"), Notes = row.Text("notes"), JobTitles = row.List<string>("job_titles"),
        Industries = row.List<string>("industries"), FindCompanies = row.Flag("find_companies"),
    };

    /// <summary>Tidied up, or refused when it contradicts itself.</summary>
    internal Profile Checked()
    {
        static void Within(int value, int most, string name)
        {
            if (value < 0 || value > most) throw new Problem($"{name} has to be from 0 to {most}");
        }
        Within(PayMin, 10_000_000, "The lowest pay");
        Within(PayMax, 10_000_000, "The highest pay");
        Within(DesiredSalary, 10_000_000, "The desired salary");
        Within(YearsMin, 60, "The fewest years");
        Within(YearsMax, 60, "The most years");
        if (PayMax < PayMin) throw new Problem("The highest pay can't be below the lowest");
        if (YearsMax < YearsMin) throw new Problem("The most years can't be below the fewest");
        if (Workplaces.Count == 0) throw new Problem("Choose at least one of remote, hybrid and on-site");
        if (Notes.Length > 5000) throw new Problem("The notes can have at most 5000 characters");
        var profile = this with
        {
            Workplaces = Workplaces.Distinct().Order().ToItems(),
            JobTitles = Tidied(JobTitles, 100, 100, "job titles"),
            PreferredPlaces = Tidied(PreferredPlaces, 100, 100, "places"),
            Industries = Tidied(Industries.Select(name => name.ToLowerInvariant()), 50, 60, "industries").Order(StringComparer.Ordinal).ToItems(),
        };
        if (profile.PreferredPlaces.Count == 0 && !AnywhereInUs) throw new Problem("Add a preferred place, or accept jobs anywhere in the US");
        return profile;
    }

    /// <summary>Without empty ones, and with each only once.</summary>
    private static Items<string> Tidied(IEnumerable<string> given, int most, int longest, string what)
    {
        var names = given.Select(name => name.SingleSpaced()).Where(name => name != "").DistinctBy(name => name.ToLowerInvariant()).ToItems();
        if (names.Count > most) throw new Problem($"There can be at most {most} {what}");
        if (names.FirstOrDefault(name => name.Length > longest) is { } name) throw new Problem($"This is too long: {name[..40]}…");
        return names;
    }

    /// <summary>After a change to a setting that the finder filters with, its sites have to be read again.</summary>
    internal bool NeedsNewReading(Profile old) =>
        this != old with
        {
            PayMax = PayMax, DesiredSalary = DesiredSalary, YearsMin = YearsMin, YearsMax = YearsMax, Notes = Notes, FindCompanies = FindCompanies,
        };
}

public sealed partial class Store
{
    public Profile Profile() => Database.Read(Profile);

    public Profile Profile(Db db) => db.First("SELECT * FROM profile", Core.Profile.From)!;

    /// <summary>Change some settings, starting from what is saved now.</summary>
    public Profile ChangeProfile(Func<Profile, Profile> change) => Database.Write(db =>
    {
        SaveProfile(db, change(Profile(db)));
        return Profile(db);
    });

    private void SaveProfile(Db db, Profile given)
    {
        var old = Profile(db);
        var profile = given.Checked();
        db.Run(
            """
            UPDATE profile SET pay_min = $pay_min, pay_max = $pay_max, desired_salary = $desired_salary, years_min = $years_min,
              years_max = $years_max, workplaces = $workplaces, prefer_remote = $prefer_remote, preferred_places = $preferred_places,
              anywhere_in_us = $anywhere_in_us, notes = $notes, job_titles = $job_titles, industries = $industries,
              find_companies = $find_companies, updated_at = $now
            """,
            ("pay_min", profile.PayMin), ("pay_max", profile.PayMax), ("desired_salary", profile.DesiredSalary), ("years_min", profile.YearsMin),
            ("years_max", profile.YearsMax), ("workplaces", Json.Write(profile.Workplaces)), ("prefer_remote", profile.PreferRemote),
            ("preferred_places", Json.Write(profile.PreferredPlaces)), ("anywhere_in_us", profile.AnywhereInUs), ("notes", profile.Notes),
            ("job_titles", Json.Write(profile.JobTitles)), ("industries", Json.Write(profile.Industries)),
            ("find_companies", profile.FindCompanies), ("now", Now));
        // Companies without a matching job wait a month for their next look. They may well have one now.
        if (old.JobTitles != profile.JobTitles) db.Run("UPDATE candidates SET checked_at = NULL WHERE state = 'waiting'");
        if (profile.NeedsNewReading(old)) RequestCheck(db, reader: SourceReader.Finder);
    }
}
