import CVScoutCore
import Foundation

/// The cheap first pass over postings, following the person's profile.
///
/// It only drops clear mismatches on title, place and stated pay. Whatever is unknown passes, and an agent or the user makes the
/// real decision. The portable version's filter gives the same results: shared/cases/filter.json has examples.
public struct Filter: Sendable {
    let profile: Profile
    private let places: [Pattern]

    public init(_ profile: Profile) {
        self.profile = profile
        places = profile.preferredPlaces.flatMap(Self.patterns)
    }

    /// Why this posting is a clear mismatch, or nil when it needs a proper look.
    public func rejection(of posting: Posting) -> String? {
        if !profile.jobTitles.isEmpty {
            // The rules below are about software jobs, so the person's own titles replace all of them.
            if !profile.jobTitles.contains(where: { Self.hasWords(posting.title, $0) }) { return "Not one of the job titles you're looking for" }
        } else if let reason = Self.titleMismatch(posting.title, description: posting.description) {
            return reason
        }
        if Self.isAbroad(posting.location) { return "Outside the US" }
        if let workplace = posting.workplace, !profile.workplaces.contains(workplace) {
            return switch workplace {
            case .remote: "Remote work"
            case .hybrid: "Hybrid work"
            case .onsite: "On-site work"
            }
        }
        if !profile.anywhereInUs, Self.namesAPlace(posting.location), !Self.isRemote(posting), !isInPreferredPlace(posting.location) {
            return "Not in a preferred place"
        }
        if let most = posting.payMax, most < profile.payMin {
            return "Pays less than $\(profile.payMin.formatted(.number.locale(Locale(identifier: "en_US"))))"
        }
        return nil
    }

    /// Whether a posting gets past the filter and isn't too old, as far as it says.
    func fits(_ posting: Posting, since oldest: Date? = nil) -> Bool {
        if let oldest, let posted = posting.postedAt, posted < oldest { return false }
        return rejection(of: posting) == nil
    }

    /// The posting with this filter's judgment on it.
    public func judged(_ posting: Posting, industry: String? = nil) -> Posting {
        var posting = posting
        posting.preferred = (profile.preferRemote && Self.isRemote(posting)) || isInPreferredPlace(posting.location)
        posting.rejection = rejection(of: posting)
        posting.score = score(posting.title) + (industry.map(profile.industries.contains) == true ? 1 : 0)
        return posting
    }

    /// How early a posting should come up for review: AI work first, then software, then the titles that could be either.
    private func score(_ title: String) -> Int {
        if !profile.jobTitles.isEmpty { return 2 }
        return Self.aiTitle.isIn(title) ? 3 : Self.clearlySoftware.isIn(title) ? 2 : 0
    }

    // MARK: - Titles

    private static let engineer = "(engineers?|developer|programmer|architect|sde|swe)"
    private static let field =
        #"(software|back[- ]?end|front[- ]?end|full[- ]?stack|mobile|ios|android|web|platform|infrastructure|cloud"#
        + #"|devops|devex|site reliability|reliability|sre|data|embedded|firmware|systems?|distributed|database|storage"#
        + #"|api|integrations?|automation|security|network(ing)?|product|python|typescript|javascript|react|java|c\+\+|golang"#
        + #"|\.net|c#|rust|node)"#
    private static let ai =
        #"(ai|a\.i\.|artificial intelligence|gen ?ai|ml|machine learning|llms?|agents?|agentic|applied ai|mcp)"#
    private static let aiRole =
        "(engineers?|developer|architect|consultant|specialist|solutions|automation|integrations?|deployment|builder)"

    private static let relevant = [
        Pattern(#"\b\#(engineer)\b.*(?<!\w)\#(field)(?!\w)"#),
        Pattern(#"(?<!\w)\#(field)(?!\w).*\b\#(engineer)\b"#),
        Pattern(#"\b\#(ai)\b.*\b\#(aiRole)\b"#),
        Pattern(#"\b\#(aiRole)\b.*\b\#(ai)\b"#),
        Pattern(#"\bforward[- ]deployed\b.*\b(engineer|developer|architect)"#),
        Pattern(#"\bmembers? of (the )?technical staff\b|\b(sde|swe|sre)\b|\bsoftware engineer"#),
    ]

    /// These fields are software work whatever the description says. The others, such as "Systems Engineer" or "Network Engineer",
    /// are often about hardware, so the description has to show it.
    private static let clearlySoftware = Pattern(
        #"software|full[- ]?stack|back[- ]?end|front[- ]?end|\bdevelopers?\b|programmer|\bdev(sec)? ?ops\b|\b(sre|swe|sde)\b|site reliability"#
            + #"|\bdata (engineer|platform|infrastructure)|\bmobile\b|\bios\b|android|\bweb\b|firmware|embedded|cloud|distributed|database"#
            + #"|python|typescript|javascript|\breact\b|\bjava\b|golang|\.net\b|\brust\b|\bapi\b|devex|platform engineer"#
            + #"|technical staff|forward[- ]deployed|(?<!\w)\#(ai)(?!\w)"#)
    private static let aiTitle = Pattern(#"(?<!\w)\#(ai)(?!\w)|\bforward[- ]deployed\b"#)
    private static let signsOfSoftware = [
        Pattern(#"\b(python|java|typescript|javascript|golang|rust|kotlin|scala)\b|c\+\+|c#"#),
        Pattern(#"software (engineer|develop)|\b(writ|ship|develop)\w* (\w+ ){0,3}(code|software)"#),
        Pattern(#"\bcod(ing|ebase)s?\b|programming"#),
        Pattern(#"\bapis?\b|microservice|back[- ]?end|full[- ]?stack|\bservices\b"#),
        Pattern(#"kubernetes|docker|terraform|ci/cd|\bgit\b|infrastructure as code"#),
    ]
    /// Checked on 721 such postings of 9 companies: 4 of the 5 kept the security and infrastructure jobs that involve code, and
    /// dropped nearly all the mechanical, electrical and test jobs.
    private static let signsNeeded = 4

    private static let level = [
        (Pattern(#"\b(intern|interns|internship|co-?op|apprentice(ship)?|working student)\b"#), "Internship"),
        (
            Pattern(
                #"\b(junior|jr\.?|new[- ]?grad(uate)?s?|university grad(uate)?s?|graduate|entry[- ]level|early[- ]career"#
                    + #"|campus|recent grads?)\b|\b(engineer|developer|sde|swe) (I|1)\b(?!\s*/)"#), "Too junior"
        ),
        (Pattern(#"\b(staff|principal|distinguished|fellow)\b"#), "Too senior"),
        (
            Pattern(
                #"\b(director|vp|vice president|head of|chief|cto)\b"#
                    + #"|^((senior|sr\.?|group|lead) )?manager\b|\bmanager\s*($|[,(/|:–—-])"#
                    + #"|^[^,(]*\b(engineering|development|product|program|project|account|success|marketing|partner) managers?\b"#),
            "Management role"
        ),
    ]

    private static let notRelevant = [
        (
            Pattern(
                #"\b(account executive|sales (?!engineer)|sales$|recruiter|recruiting|sourcer|marketing|counsel|public relations"#
                    + #"|pr specialist|trust (&|and) safety)"#), "Sales or business role"
        ),
        (Pattern(#"\b(help ?desk|it support|desktop support|support engineer|support specialist|technical support)\b"#), "Support role"),
        (Pattern(#"\b(manual (qa|test)|qa tester|quality assurance tester)"#), "Manual QA role"),
        (Pattern(#"\b(research scientist|ph\.?d|postdoc)"#), "Research role"),
        (Pattern(#"\b(data (label|annotat)\w*|ai (trainer|tutor)|annotator|prompt rat)"#), "Data labeling role"),
        (
            Pattern(#"\b(mechanical|electrical|civil|chemical|manufacturing|hvac|structural|hardware|facilities|biomedical) engineer"#),
            "Not a software role"
        ),
    ]
    private static let technicalStaff = Pattern("technical staff")
    private static let word = Pattern(#"\w+"#)

    /// Why this isn't a software or AI engineering job at the right level.
    private static func titleMismatch(_ title: String, description: String?) -> String? {
        // "Member of Technical Staff" is an ordinary engineering title at many AI companies.
        let levelTitle = technicalStaff.replaced(in: title, with: "")
        if let found = level.first(where: { $0.0.isIn(levelTitle) }) { return found.1 }
        if let found = notRelevant.first(where: { $0.0.isIn(title) }) { return found.1 }
        if !relevant.contains(where: { $0.isIn(title) }) { return "Not a software or AI engineering title" }
        if let description, !description.isEmpty, !clearlySoftware.isIn(title),
            signsOfSoftware.count(where: { $0.isIn(description) }) < signsNeeded
        {
            return "The description doesn't show software work"
        }
        return nil
    }

    /// Whether a title has every word of the wanted one, in any order. A plural counts as the same word.
    private static func hasWords(_ title: String, _ wanted: String) -> Bool { words(wanted).isSubset(of: words(title)) }

    private static func words(_ text: String) -> Set<String> {
        Set(
            word.matches(in: text.plain.lowercased()).map { found in
                let word = String(found[0]!)
                return word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
            })
    }

    // MARK: - Places

    private static let states =
        #"Alabama|Alaska|Arizona|Arkansas|California|Colorado|Connecticut|Delaware|Florida|Georgia|Hawaii|Idaho|Illinois"#
        + #"|Indiana|Iowa|Kansas|Kentucky|Louisiana|Maine|Maryland|Massachusetts|Michigan|Minnesota|Mississippi|Missouri"#
        + #"|Montana|Nebraska|Nevada|New Hampshire|New Jersey|New Mexico|New York|North Carolina|North Dakota|Ohio|Oklahoma"#
        + #"|Oregon|Pennsylvania|Rhode Island|South Carolina|South Dakota|Tennessee|Texas|Utah|Vermont|Virginia|Washington"#
        + #"|West Virginia|Wisconsin|Wyoming|District of Columbia"#
    private static let codes =
        #"AL|AK|AZ|AR|CA|CO|CT|DE|FL|GA|HI|ID|IL|IN|IA|KS|KY|LA|ME|MD|MA|MI|MN|MS|MO|MT|NE|NV|NH|NJ|NM|NY|NC|ND|OH|OK"#
        + #"|OR|PA|RI|SC|SD|TN|TX|UT|VT|VA|WA|WV|WI|WY|DC"#
    private static let cities =
        #"San Francisco|Bay Area|NYC|Seattle|Bellevue|Redmond|Kirkland|Los Angeles|San Diego|San Jose|San Mateo|Palo Alto"#
        + #"|Menlo Park|Mountain View|Sunnyvale|Santa Clara|Cupertino|Oakland|Chicago|Boston|Austin|Dallas|Houston|Denver"#
        + #"|Boulder|Atlanta|Miami|Philadelphia|Pittsburgh|Phoenix|Portland|Salt Lake City|Nashville|Raleigh|Charlotte"#
        + #"|Detroit|Minneapolis|Honolulu|Brooklyn|Manhattan"#
    private static let us = Pattern(#"\b(United States|USA|U\.S\.A?\.?|\#(states)|\#(cities))\b"#)
    /// Codes are matched in capitals only: "or", "in" and "me" are also words.
    private static let usCodes = Pattern(
        #"(?:(?:,|-|–)\s*(?:\#(codes))\b(?!,?\s*(?:Canada|CAN)\b)|\bUS\b|\bSF\b|^\s*(?:NY|SF|DC)\b)"#, exact: true)

    private static let abroadNames =
        #"\b(Canada|Toronto|Vancouver|Montr[eé]al|Ottawa|Calgary|Waterloo|Ontario|Quebec|Alberta|British Columbia|(?<!New )Mexico|CDMX|MX|Guadalajara|Brazil|Brasil|S[aã]o Paulo"#
        + #"|Argentina|Buenos Aires|Chile|Santiago|Colombia|Bogot[aá]|Medell[ií]n|Peru|Lima|Costa Rica|Uruguay|LATAM"#
        + #"|United Kingdom|UK|England|Scotland|London|Manchester|Edinburgh|Cambridge, UK|Ireland|Dublin|France|Paris|Germany|Berlin|Munich"#
        + #"|Hamburg|Frankfurt|Netherlands|Amsterdam|Belgium|Brussels|Luxembourg|Switzerland|Zurich|Z[uü]rich|Geneva|Austria|Vienna"#
        + #"|Spain|Madrid|Barcelona|Portugal|Lisbon|Porto|Italy|Milan|Rome|Greece|Athens|Sweden|Stockholm|Norway|Oslo|Denmark"#
        + #"|Copenhagen|Finland|Helsinki|Iceland|Poland|Warsaw|Krak[oó]w|Wroc[lł]aw|Gda[nń]sk|Czech\w*|Prague|Brno|Slovakia|Hungary|Budapest"#
        + #"|Romania|Bucharest|Bulgaria|Sofia|Serbia|Belgrade|Croatia|Zagreb|Slovenia|Estonia|Tallinn|Latvia|Lithuania|Vilnius"#
        + #"|Ukraine|Kyiv|Armenia|Yerevan|Turkey|T[uü]rkiye|Istanbul|Israel|Tel[- ]Aviv|Cyprus|Malta|Egypt|Cairo|UAE|United Arab Emirates|Dubai|Abu Dhabi"#
        + #"|Saudi Arabia|Riyadh|Qatar|Doha|South Africa|Cape Town|Johannesburg|Nigeria|Lagos|Kenya|Nairobi|India|Bangalore|Bengaluru"#
        + #"|Hyderabad|Mumbai|Pune|Delhi|Gurgaon|Gurugram|Noida|Chennai|Pakistan|Bangladesh|Sri Lanka|Singapore|Malaysia|Kuala Lumpur"#
        + #"|Indonesia|Jakarta|Philippines|Manila|Thailand|Bangkok|Vietnam|Hanoi|Ho Chi Minh|China|Beijing|Shanghai|Shenzhen|Hong Kong"#
        + #"|Taiwan|Taipei|Japan|Tokyo|Osaka|Korea|Seoul|Australia|Sydney|Melbourne|Brisbane|Canberra|New Zealand|Auckland|Wellington"#
        + #"|EMEA|APAC|Europe|European Union|EU)\b"#
    private static let abroad = Pattern(abroadNames)
    /// "Toronto, CA" is in Canada, not California.
    private static let canadian = Pattern(
        #"\b(Toronto|Vancouver|Montr[eé]al|Ottawa|Calgary|Waterloo|Ontario|Quebec|Alberta|BC|ON|QC),? CA\b"#, exact: true)
    private static let remote = Pattern(#"\bremote\b"#)
    /// Locations like "Hybrid" or "United States" say too little to reject on.
    private static let notAPlace = Pattern(
        #"\b(hybrid|remote|distributed|on-?site|in-?office|n/a|multiple|various|locations?|united states|usa?)\b"#)

    /// Places close enough to count as the city itself.
    private static let nearby = [
        "atlanta": ["Alpharetta", "Marietta"],
        "austin": ["Round Rock"],
        "boston": ["Cambridge", "Somerville", "Waltham"],
        "chicago": ["Evanston", "Naperville"],
        "dallas": ["Plano", "Irving", "Richardson"],
        "denver": ["Aurora", "Lakewood", "Englewood"],
        "houston": ["Sugar Land", "The Woodlands"],
        "los angeles": ["Santa Monica", "Culver City", "Burbank", "Pasadena"],
        "miami": ["Fort Lauderdale"],
        "minneapolis": ["St. Paul", "Bloomington"],
        "new york": ["Brooklyn", "Manhattan", "Jersey City"],
        "philadelphia": ["Camden", "King of Prussia"],
        "phoenix": ["Tempe", "Scottsdale", "Chandler", "Mesa"],
        "san diego": ["Carlsbad", "La Jolla"],
        "san francisco": ["Oakland", "South San Francisco", "Berkeley"],
        "san jose": ["Santa Clara", "Sunnyvale", "Cupertino", "Milpitas", "Mountain View"],
        "seattle": ["Kirkland", "Bothell", "Renton"],
    ]

    private static func patterns(for place: String) -> [Pattern] {
        let parts = place.plain.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).map { String($0).trimmed }
        let city = parts.first ?? ""
        let state = parts.count > 1 ? parts[1] : ""
        // "Portland, OR" shouldn't match "Portland, ME".
        let isCode = state.count == 2 && state.unicodeScalars.allSatisfy { $0.isASCII && $0.properties.isAlphabetic }
        let elsewhere = isCode ? #"(?!\s*,\s*(?!\#(state.uppercased())\b)[A-Z]{2}\b)"# : ""
        return ([city] + (nearby[city.lowercased()] ?? [])).filter { !$0.isEmpty }
            .map { Pattern(#"(?<!\w)(?i:\#(Pattern.escaped($0)))(?!\w)\#(elsewhere)"#, exact: true) }
    }

    private func isInPreferredPlace(_ location: String?) -> Bool {
        guard let location = location?.plain, !location.isEmpty else { return false }
        return places.contains { $0.isIn(location) }
    }

    /// True only when the location names somewhere abroad and nowhere in the US.
    static func isAbroad(_ location: String?) -> Bool {
        let location = canadian.replaced(in: location ?? "", with: "Canada")
        return !location.isEmpty && !us.isIn(location) && !usCodes.isIn(location) && abroad.isIn(location)
    }

    private static func isRemote(_ posting: Posting) -> Bool {
        posting.workplace == .remote || (posting.workplace == nil && remote.isIn(posting.location ?? ""))
    }

    private static func namesAPlace(_ location: String?) -> Bool { word.isIn(notAPlace.replaced(in: location ?? "", with: "")) }
}
