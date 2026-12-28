using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace CVScout.Core;

public enum ProfilePart { Experience, FormAnswers, JobPreferences }

/// <summary>
/// The user's profile as one file: their experience, their answers for forms and the jobs they want. It moves a profile to another
/// installation, or keeps a copy. The other versions of CV Scout read and write the same files.
/// </summary>
public sealed record ProfileFile
{
    /// <param name="Given">What the user answered in the app, for questions the document doesn't cover.</param>
    internal sealed record Answers(string? Document = null, Items<SavedAnswer>? Given = null);

    internal sealed record Preferences(string? Document = null, Settings? Settings = null);

    /// <summary>All of them are optional, because a file from an older version may not have them.</summary>
    internal sealed record Settings
    {
        public int? PayMin { get; init; }
        public int? PayMax { get; init; }
        public int? DesiredSalary { get; init; }
        public int? YearsMin { get; init; }
        public int? YearsMax { get; init; }
        public Items<Workplace>? Workplaces { get; init; }
        public bool? PreferRemote { get; init; }
        public Items<string>? PreferredPlaces { get; init; }
        public bool? AnywhereInUs { get; init; }
        public string? Notes { get; init; }
        public Items<string>? JobTitles { get; init; }
        public Items<string>? Industries { get; init; }
        public bool? FindCompanies { get; init; }

        public static Settings Of(Profile profile) => new()
        {
            PayMin = profile.PayMin, PayMax = profile.PayMax, DesiredSalary = profile.DesiredSalary, YearsMin = profile.YearsMin,
            YearsMax = profile.YearsMax, Workplaces = profile.Workplaces, PreferRemote = profile.PreferRemote,
            PreferredPlaces = profile.PreferredPlaces, AnywhereInUs = profile.AnywhereInUs, Notes = profile.Notes, JobTitles = profile.JobTitles,
            Industries = profile.Industries, FindCompanies = profile.FindCompanies,
        };

        public Profile Over(Profile profile) => profile with
        {
            PayMin = PayMin ?? profile.PayMin, PayMax = PayMax ?? profile.PayMax, DesiredSalary = DesiredSalary ?? profile.DesiredSalary,
            YearsMin = YearsMin ?? profile.YearsMin, YearsMax = YearsMax ?? profile.YearsMax, Workplaces = Workplaces ?? profile.Workplaces,
            PreferRemote = PreferRemote ?? profile.PreferRemote, PreferredPlaces = PreferredPlaces ?? profile.PreferredPlaces,
            AnywhereInUs = AnywhereInUs ?? profile.AnywhereInUs, Notes = Notes ?? profile.Notes, JobTitles = JobTitles ?? profile.JobTitles,
            Industries = Industries ?? profile.Industries, FindCompanies = FindCompanies ?? profile.FindCompanies,
        };
    }

    internal const string CurrentFormat = "cv-scout-profile";

    /// <summary>What it was before the app got its new name. Files from then still work.</summary>
    private const string OldFormat = "career-blops-profile";
    internal const int CurrentVersion = 1;

    public required string Format { get; init; }
    public required int Version { get; init; }
    public DateTimeOffset? ExportedAt { get; init; }
    [JsonInclude] internal string? Experience { get; init; }
    [JsonInclude] internal Answers? FormAnswers { get; init; }
    [JsonInclude] internal Preferences? JobPreferences { get; init; }

    [JsonIgnore]
    public Items<ProfilePart> Parts => Enum.GetValues<ProfilePart>().Where(part => part switch
    {
        ProfilePart.Experience => Experience is not null,
        ProfilePart.FormAnswers => FormAnswers is not null,
        _ => JobPreferences is not null,
    }).ToItems();

    private sealed record Header(string Format);

    public static ProfileFile Read(byte[] data)
    {
        var text = data.AsSpan();
        // Some editors put a mark in front.
        if (text.StartsWith(Encoding.UTF8.Preamble)) text = text[Encoding.UTF8.Preamble.Length..];
        try
        {
            if (JsonSerializer.Deserialize<Header>(text, Json.Options)?.Format is not (CurrentFormat or OldFormat)) throw new JsonException();
        }
        catch (JsonException)
        {
            throw new Problem("This isn't a profile that was exported from CV Scout");
        }
        ProfileFile file;
        try
        {
            file = JsonSerializer.Deserialize<ProfileFile>(text, Json.Options)!;
        }
        catch (JsonException error)
        {
            throw new Problem($"The file has a mistake in {Place(error)}");
        }
        return file.Version <= CurrentVersion ? file : throw new Problem("This file is from a newer version of CV Scout. Update this one first");
    }

    /// <summary>"$.job_preferences.settings.pay_min" as "job_preferences → settings → pay_min".</summary>
    private static string Place(JsonException error) =>
        (error.Path ?? "$").TrimStart('$', '.').Replace("[", ".").Replace("]", "").Replace(".", " → ").OrNull() ?? "its first level";
}

public sealed partial class Store
{
    /// <summary>Everything the user has written. A part they haven't written yet is left out.</summary>
    public byte[] ExportProfile() => JsonSerializer.SerializeToUtf8Bytes(Database.Read(db =>
    {
        var given = SavedAnswers(db, limit: null);
        var answers = FindDocument(db, PersonalDocument.ApplicationAnswers);
        return new ProfileFile
        {
            Format = ProfileFile.CurrentFormat, Version = ProfileFile.CurrentVersion, ExportedAt = Now,
            Experience = FindDocument(db, PersonalDocument.Experience),
            FormAnswers = answers is null && given.Count == 0 ? null : new(answers, given),
            JobPreferences = new(FindDocument(db, PersonalDocument.RelevantJobs), ProfileFile.Settings.Of(Profile(db))),
        };
    }), Json.Readable);

    /// <summary>Replace the chosen parts with those in the file. All of them, or none.</summary>
    public void ImportProfile(ProfileFile file, IReadOnlyCollection<ProfilePart>? parts = null)
    {
        parts ??= Enum.GetValues<ProfilePart>();
        var absent = parts.Except(file.Parts).Order().Select(part => part.Name().Replace('_', ' ')).ToList();
        if (absent.Count > 0) throw new Problem($"The file doesn't have this part: {string.Join(", ", absent)}");
        Database.Write(db =>
        {
            void Replace(PersonalDocument document, string? text)
            {
                if (text is not null) ReplaceDocument(db, document, text, "Imported from a file");
            }
            if (parts.Contains(ProfilePart.Experience)) Replace(PersonalDocument.Experience, file.Experience);
            if (parts.Contains(ProfilePart.FormAnswers))
            {
                Replace(PersonalDocument.ApplicationAnswers, file.FormAnswers!.Document);
                AddSavedAnswers(db, file.FormAnswers.Given ?? []);
            }
            if (parts.Contains(ProfilePart.JobPreferences))
            {
                if (file.JobPreferences!.Settings is { } settings) SaveProfile(db, settings.Over(Profile(db)));
                Replace(PersonalDocument.RelevantJobs, file.JobPreferences.Document);
            }
        });
    }
}
