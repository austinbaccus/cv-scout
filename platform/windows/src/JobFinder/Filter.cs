using System.Text.RegularExpressions;

namespace CVScout.JobFinder;

/// <summary>
/// The cheap first pass over postings, following the person's profile. It only drops clear mismatches on title, place and stated pay.
/// Whatever is unknown passes, and an agent or the user makes the real decision. The filters of the other versions give the same results:
/// shared/cases/filter.json has examples.
/// </summary>
public sealed class Filter(Profile profile)
{
    private readonly Regex[] places = [.. profile.PreferredPlaces.SelectMany(PatternsFor)];

    /// <summary>Why this posting is a clear mismatch, or null when it needs a proper look.</summary>
    public string? Rejection(Posting posting)
    {
        if (profile.JobTitles.Count > 0)
        {
            // The rules below are about software jobs, so the person's own titles replace all of them.
            if (!profile.JobTitles.Any(wanted => HasWords(posting.Title, wanted))) return "Not one of the job titles you're looking for";
        }
        else if (TitleMismatch(posting.Title, posting.Description) is { } reason)
        {
            return reason;
        }
        if (IsAbroad(posting.Location)) return "Outside the US";
        if (posting.Workplace is { } workplace && !profile.Workplaces.Contains(workplace)) return $"{workplace.Label} work";
        if (!profile.AnywhereInUs && NamesAPlace(posting.Location) && !IsRemote(posting) && !IsInPreferredPlace(posting.Location))
            return "Not in a preferred place";
        return posting.PayMax < profile.PayMin ? $"Pays less than ${profile.PayMin.Grouped()}" : null;
    }

    /// <summary>Whether a posting gets past the filter and isn't too old, as far as it says.</summary>
    internal bool Fits(Posting posting, DateTimeOffset? oldest = null) => !(posting.PostedAt < oldest) && Rejection(posting) is null;

    /// <summary>The posting with this filter's judgment on it.</summary>
    public Posting Judged(Posting posting, string? industry = null) => posting with
    {
        Preferred = (profile.PreferRemote && IsRemote(posting)) || IsInPreferredPlace(posting.Location),
        Rejection = Rejection(posting),
        Score = Score(posting.Title) + (industry is not null && profile.Industries.Contains(industry) ? 1 : 0),
    };

    /// <summary>How early a posting should come up for review: AI work first, then software, then the titles that could be either.</summary>
    private int Score(string title)
    {
        if (profile.JobTitles.Count > 0) return 2;
        return aiTitle.IsMatch(title) ? 3 : clearlySoftware.IsMatch(title) ? 2 : 0;
    }

    // Titles

    private const string Engineer = "(engineers?|developer|programmer|architect|sde|swe)";
    private const string Field =
        @"(software|back[- ]?end|front[- ]?end|full[- ]?stack|mobile|ios|android|web|platform|infrastructure|cloud"
        + @"|devops|devex|site reliability|reliability|sre|data|embedded|firmware|systems?|distributed|database|storage"
        + @"|api|integrations?|automation|security|network(ing)?|product|python|typescript|javascript|react|java|c\+\+|golang"
        + @"|\.net|c#|rust|node)";
    private const string Ai =
        @"(ai|a\.i\.|artificial intelligence|gen ?ai|ml|machine learning|llms?|agents?|agentic|applied ai|mcp)";
    private const string AiRole =
        "(engineers?|developer|architect|consultant|specialist|solutions|automation|integrations?|deployment|builder)";

    private static readonly Regex[] relevant =
    [
        Pattern.Loose($@"\b{Engineer}\b.*(?<!\w){Field}(?!\w)"),
        Pattern.Loose($@"(?<!\w){Field}(?!\w).*\b{Engineer}\b"),
        Pattern.Loose($@"\b{Ai}\b.*\b{AiRole}\b"),
        Pattern.Loose($@"\b{AiRole}\b.*\b{Ai}\b"),
        Pattern.Loose(@"\bforward[- ]deployed\b.*\b(engineer|developer|architect)"),
        Pattern.Loose(@"\bmembers? of (the )?technical staff\b|\b(sde|swe|sre)\b|\bsoftware engineer"),
    ];

    // These fields are software work whatever the description says. The others, such as "Systems Engineer" or "Network Engineer",
    // are often about hardware, so the description has to show it.
    private static readonly Regex clearlySoftware = Pattern.Loose(
        @"software|full[- ]?stack|back[- ]?end|front[- ]?end|\bdevelopers?\b|programmer|\bdev(sec)? ?ops\b|\b(sre|swe|sde)\b|site reliability"
            + @"|\bdata (engineer|platform|infrastructure)|\bmobile\b|\bios\b|android|\bweb\b|firmware|embedded|cloud|distributed|database"
            + @"|python|typescript|javascript|\breact\b|\bjava\b|golang|\.net\b|\brust\b|\bapi\b|devex|platform engineer"
            + $@"|technical staff|forward[- ]deployed|(?<!\w){Ai}(?!\w)");
    private static readonly Regex aiTitle = Pattern.Loose($@"(?<!\w){Ai}(?!\w)|\bforward[- ]deployed\b");
    private static readonly Regex[] signsOfSoftware =
    [
        Pattern.Loose(@"\b(python|java|typescript|javascript|golang|rust|kotlin|scala)\b|c\+\+|c#"),
        Pattern.Loose(@"software (engineer|develop)|\b(writ|ship|develop)\w* (\w+ ){0,3}(code|software)"),
        Pattern.Loose(@"\bcod(ing|ebase)s?\b|programming"),
        Pattern.Loose(@"\bapis?\b|microservice|back[- ]?end|full[- ]?stack|\bservices\b"),
        Pattern.Loose(@"kubernetes|docker|terraform|ci/cd|\bgit\b|infrastructure as code"),
    ];
    // Checked on 721 such postings of 9 companies: 4 of the 5 kept the security and infrastructure jobs that involve code, and
    // dropped nearly all the mechanical, electrical and test jobs.
    private const int SignsNeeded = 4;

    private static readonly (Regex Title, string Reason)[] level =
    [
        (Pattern.Loose(@"\b(intern|interns|internship|co-?op|apprentice(ship)?|working student)\b"), "Internship"),
        (
            Pattern.Loose(
                @"\b(junior|jr\.?|new[- ]?grad(uate)?s?|university grad(uate)?s?|graduate|entry[- ]level|early[- ]career"
                    + @"|campus|recent grads?)\b|\b(engineer|developer|sde|swe) (I|1)\b(?!\s*/)"), "Too junior"
        ),
        (Pattern.Loose(@"\b(staff|principal|distinguished|fellow)\b"), "Too senior"),
        (
            Pattern.Loose(
                @"\b(director|vp|vice president|head of|chief|cto)\b"
                    + @"|^((senior|sr\.?|group|lead) )?manager\b|\bmanager\s*($|[,(/|:–—-])"
                    + @"|^[^,(]*\b(engineering|development|product|program|project|account|success|marketing|partner) managers?\b"),
            "Management role"
        ),
    ];

    private static readonly (Regex Title, string Reason)[] notRelevant =
    [
        (
            Pattern.Loose(
                @"\b(account executive|sales (?!engineer)|sales$|recruiter|recruiting|sourcer|marketing|counsel|public relations"
                    + @"|pr specialist|trust (&|and) safety)"), "Sales or business role"
        ),
        (Pattern.Loose(@"\b(help ?desk|it support|desktop support|support engineer|support specialist|technical support)\b"), "Support role"),
        (Pattern.Loose(@"\b(manual (qa|test)|qa tester|quality assurance tester)"), "Manual QA role"),
        (Pattern.Loose(@"\b(research scientist|ph\.?d|postdoc)"), "Research role"),
        (Pattern.Loose(@"\b(data (label|annotat)\w*|ai (trainer|tutor)|annotator|prompt rat)"), "Data labeling role"),
        (
            Pattern.Loose(@"\b(mechanical|electrical|civil|chemical|manufacturing|hvac|structural|hardware|facilities|biomedical) engineer"),
            "Not a software role"
        ),
    ];
    private static readonly Regex technicalStaff = Pattern.Loose("technical staff");
    private static readonly Regex word = Pattern.Loose(@"\w+");

    /// <summary>Why this isn't a software or AI engineering job at the right level.</summary>
    private static string? TitleMismatch(string title, string? description)
    {
        // "Member of Technical Staff" is an ordinary engineering title at many AI companies.
        var levelTitle = technicalStaff.Replace(title, "");
        foreach (var (pattern, reason) in level)
            if (pattern.IsMatch(levelTitle)) return reason;
        foreach (var (pattern, reason) in notRelevant)
            if (pattern.IsMatch(title)) return reason;
        if (!relevant.Any(pattern => pattern.IsMatch(title))) return "Not a software or AI engineering title";
        return !string.IsNullOrEmpty(description) && !clearlySoftware.IsMatch(title) && signsOfSoftware.Count(sign => sign.IsMatch(description)) < SignsNeeded
            ? "The description doesn't show software work" : null;
    }

    /// <summary>Whether a title has every word of the wanted one, in any order. A plural counts as the same word.</summary>
    private static bool HasWords(string title, string wanted) => Words(wanted).IsSubsetOf(Words(title));

    private static HashSet<string> Words(string text) => word.Matches(text.Plain().ToLowerInvariant()).Select(found => found.Value)
        .Select(word => word.Length > 3 && word.EndsWith('s') && !word.EndsWith("ss", StringComparison.Ordinal) ? word[..^1] : word).ToHashSet();

    // Places

    private const string States =
        @"Alabama|Alaska|Arizona|Arkansas|California|Colorado|Connecticut|Delaware|Florida|Georgia|Hawaii|Idaho|Illinois"
        + @"|Indiana|Iowa|Kansas|Kentucky|Louisiana|Maine|Maryland|Massachusetts|Michigan|Minnesota|Mississippi|Missouri"
        + @"|Montana|Nebraska|Nevada|New Hampshire|New Jersey|New Mexico|New York|North Carolina|North Dakota|Ohio|Oklahoma"
        + @"|Oregon|Pennsylvania|Rhode Island|South Carolina|South Dakota|Tennessee|Texas|Utah|Vermont|Virginia|Washington"
        + @"|West Virginia|Wisconsin|Wyoming|District of Columbia";
    private const string Codes =
        @"AL|AK|AZ|AR|CA|CO|CT|DE|FL|GA|HI|ID|IL|IN|IA|KS|KY|LA|ME|MD|MA|MI|MN|MS|MO|MT|NE|NV|NH|NJ|NM|NY|NC|ND|OH|OK"
        + @"|OR|PA|RI|SC|SD|TN|TX|UT|VT|VA|WA|WV|WI|WY|DC";
    private const string Cities =
        @"San Francisco|Bay Area|NYC|Seattle|Bellevue|Redmond|Kirkland|Los Angeles|San Diego|San Jose|San Mateo|Palo Alto"
        + @"|Menlo Park|Mountain View|Sunnyvale|Santa Clara|Cupertino|Oakland|Chicago|Boston|Austin|Dallas|Houston|Denver"
        + @"|Boulder|Atlanta|Miami|Philadelphia|Pittsburgh|Phoenix|Portland|Salt Lake City|Nashville|Raleigh|Charlotte"
        + @"|Detroit|Minneapolis|Honolulu|Brooklyn|Manhattan";
    private static readonly Regex us = Pattern.Loose($@"\b(United States|USA|U\.S\.A?\.?|{States}|{Cities})\b");
    // Codes are matched in capitals only: "or", "in" and "me" are also words.
    private static readonly Regex usCodes = Pattern.Exact(
        $@"(?:(?:,|-|–)\s*(?:{Codes})\b(?!,?\s*(?:Canada|CAN)\b)|\bUS\b|\bSF\b|^\s*(?:NY|SF|DC)\b)");

    private const string AbroadNames =
        @"\b(Canada|Toronto|Vancouver|Montr[eé]al|Ottawa|Calgary|Waterloo|Ontario|Quebec|Alberta|British Columbia|(?<!New )Mexico|CDMX|MX|Guadalajara|Brazil|Brasil|S[aã]o Paulo"
        + @"|Argentina|Buenos Aires|Chile|Santiago|Colombia|Bogot[aá]|Medell[ií]n|Peru|Lima|Costa Rica|Uruguay|LATAM"
        + @"|United Kingdom|UK|England|Scotland|London|Manchester|Edinburgh|Cambridge, UK|Ireland|Dublin|France|Paris|Germany|Berlin|Munich"
        + @"|Hamburg|Frankfurt|Netherlands|Amsterdam|Belgium|Brussels|Luxembourg|Switzerland|Zurich|Z[uü]rich|Geneva|Austria|Vienna"
        + @"|Spain|Madrid|Barcelona|Portugal|Lisbon|Porto|Italy|Milan|Rome|Greece|Athens|Sweden|Stockholm|Norway|Oslo|Denmark"
        + @"|Copenhagen|Finland|Helsinki|Iceland|Poland|Warsaw|Krak[oó]w|Wroc[lł]aw|Gda[nń]sk|Czech\w*|Prague|Brno|Slovakia|Hungary|Budapest"
        + @"|Romania|Bucharest|Bulgaria|Sofia|Serbia|Belgrade|Croatia|Zagreb|Slovenia|Estonia|Tallinn|Latvia|Lithuania|Vilnius"
        + @"|Ukraine|Kyiv|Armenia|Yerevan|Turkey|T[uü]rkiye|Istanbul|Israel|Tel[- ]Aviv|Cyprus|Malta|Egypt|Cairo|UAE|United Arab Emirates|Dubai|Abu Dhabi"
        + @"|Saudi Arabia|Riyadh|Qatar|Doha|South Africa|Cape Town|Johannesburg|Nigeria|Lagos|Kenya|Nairobi|India|Bangalore|Bengaluru"
        + @"|Hyderabad|Mumbai|Pune|Delhi|Gurgaon|Gurugram|Noida|Chennai|Pakistan|Bangladesh|Sri Lanka|Singapore|Malaysia|Kuala Lumpur"
        + @"|Indonesia|Jakarta|Philippines|Manila|Thailand|Bangkok|Vietnam|Hanoi|Ho Chi Minh|China|Beijing|Shanghai|Shenzhen|Hong Kong"
        + @"|Taiwan|Taipei|Japan|Tokyo|Osaka|Korea|Seoul|Australia|Sydney|Melbourne|Brisbane|Canberra|New Zealand|Auckland|Wellington"
        + @"|EMEA|APAC|Europe|European Union|EU)\b";
    private static readonly Regex abroad = Pattern.Loose(AbroadNames);
    // "Toronto, CA" is in Canada, not California.
    private static readonly Regex canadian = Pattern.Exact(
        @"\b(Toronto|Vancouver|Montr[eé]al|Ottawa|Calgary|Waterloo|Ontario|Quebec|Alberta|BC|ON|QC),? CA\b");
    private static readonly Regex remote = Pattern.Loose(@"\bremote\b");
    // Locations like "Hybrid" or "United States" say too little to reject on.
    private static readonly Regex notAPlace = Pattern.Loose(
        @"\b(hybrid|remote|distributed|on-?site|in-?office|n/a|multiple|various|locations?|united states|usa?)\b");

    // Places close enough to count as the city itself.
    private static readonly Dictionary<string, string[]> nearby = new()
    {
        ["atlanta"] = ["Alpharetta", "Marietta"],
        ["austin"] = ["Round Rock"],
        ["boston"] = ["Cambridge", "Somerville", "Waltham"],
        ["chicago"] = ["Evanston", "Naperville"],
        ["dallas"] = ["Plano", "Irving", "Richardson"],
        ["denver"] = ["Aurora", "Lakewood", "Englewood"],
        ["houston"] = ["Sugar Land", "The Woodlands"],
        ["los angeles"] = ["Santa Monica", "Culver City", "Burbank", "Pasadena"],
        ["miami"] = ["Fort Lauderdale"],
        ["minneapolis"] = ["St. Paul", "Bloomington"],
        ["new york"] = ["Brooklyn", "Manhattan", "Jersey City"],
        ["philadelphia"] = ["Camden", "King of Prussia"],
        ["phoenix"] = ["Tempe", "Scottsdale", "Chandler", "Mesa"],
        ["san diego"] = ["Carlsbad", "La Jolla"],
        ["san francisco"] = ["Oakland", "South San Francisco", "Berkeley"],
        ["san jose"] = ["Santa Clara", "Sunnyvale", "Cupertino", "Milpitas", "Mountain View"],
        ["seattle"] = ["Kirkland", "Bothell", "Renton"],
    };

    private static IEnumerable<Regex> PatternsFor(string place)
    {
        var parts = place.Plain().Split(',', 2, StringSplitOptions.TrimEntries);
        // "Portland, OR" shouldn't match "Portland, ME".
        var elsewhere = parts is [_, { Length: 2 } state] && state.All(char.IsAsciiLetter)
            ? $@"(?!\s*,\s*(?!{state.ToUpperInvariant()}\b)[A-Z]{{2}}\b)" : "";
        return nearby.GetValueOrDefault(parts[0].ToLowerInvariant(), []).Prepend(parts[0]).Where(name => name != "")
            .Select(name => Pattern.Exact($@"(?<!\w)(?i:{Regex.Escape(name)})(?!\w){elsewhere}"));
    }

    private bool IsInPreferredPlace(string? location) =>
        !string.IsNullOrEmpty(location) && location.Plain() is var plain && places.Any(place => place.IsMatch(plain));

    /// <summary>True only when the location names somewhere abroad and nowhere in the US.</summary>
    internal static bool IsAbroad(string? location)
    {
        var place = canadian.Replace(location ?? "", "Canada");
        return place != "" && !us.IsMatch(place) && !usCodes.IsMatch(place) && abroad.IsMatch(place);
    }

    private static bool IsRemote(Posting posting) =>
        posting.Workplace == Workplace.Remote || (posting.Workplace is null && remote.IsMatch(posting.Location ?? ""));

    private static bool NamesAPlace(string? location) => word.IsMatch(notAPlace.Replace(location ?? "", ""));
}
