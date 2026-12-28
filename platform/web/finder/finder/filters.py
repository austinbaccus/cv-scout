"""The cheap first pass over postings, following the person's profile.

It only drops clear mismatches on title, location and stated pay. Whatever is
unknown passes, and an agent or the user makes the real decision.
"""

import re
import unicodedata

# The settings used here come from the profile in the core: job_titles, pay_min, workplaces, prefer_remote,
# preferred_places and anywhere_in_us.

_I = re.IGNORECASE

_ENGINEER = r"(engineers?|developer|programmer|architect|sde|swe)"
_FIELD = (
    r"(software|back[- ]?end|front[- ]?end|full[- ]?stack|mobile|ios|android|web|platform|infrastructure|cloud"
    r"|devops|devex|site reliability|reliability|sre|data|embedded|firmware|systems?|distributed|database|storage"
    r"|api|integrations?|automation|security|network(ing)?|product|python|typescript|javascript|react|java|c\+\+|golang"
    r"|\.net|c#|rust|node)"
)
_AI = r"(ai|a\.i\.|artificial intelligence|gen ?ai|ml|machine learning|llms?|agents?|agentic|applied ai|mcp)"
_AI_ROLE = r"(engineers?|developer|architect|consultant|specialist|solutions|automation|integrations?|deployment|builder)"

_RELEVANT = [
    re.compile(rf"\b{_ENGINEER}\b.*(?<!\w){_FIELD}(?!\w)", _I),
    re.compile(rf"(?<!\w){_FIELD}(?!\w).*\b{_ENGINEER}\b", _I),
    re.compile(rf"\b{_AI}\b.*\b{_AI_ROLE}\b", _I),
    re.compile(rf"\b{_AI_ROLE}\b.*\b{_AI}\b", _I),
    re.compile(r"\bforward[- ]deployed\b.*\b(engineer|developer|architect)", _I),
    re.compile(r"\bmembers? of (the )?technical staff\b|\b(sde|swe|sre)\b|\bsoftware engineer", _I),
]

# These fields are software work whatever the description says. The others, such as "Systems Engineer" or "Network Engineer",
# are often about hardware, so the description has to show it.
_CLEARLY_SOFTWARE = re.compile(
    r"software|full[- ]?stack|back[- ]?end|front[- ]?end|\bdevelopers?\b|programmer|\bdev(sec)? ?ops\b|\b(sre|swe|sde)\b|site reliability"
    r"|\bdata (engineer|platform|infrastructure)|\bmobile\b|\bios\b|android|\bweb\b|firmware|embedded|cloud|distributed|database"
    r"|python|typescript|javascript|\breact\b|\bjava\b|golang|\.net\b|\brust\b|\bapi\b|devex|platform engineer"
    rf"|technical staff|forward[- ]deployed|(?<!\w){_AI}(?!\w)",
    _I,
)
_AI_TITLE = re.compile(rf"(?<!\w){_AI}(?!\w)|\bforward[- ]deployed\b", _I)
_SIGNS_OF_SOFTWARE = [
    re.compile(r"\b(python|java|typescript|javascript|golang|rust|kotlin|scala)\b|c\+\+|c#", _I),
    re.compile(r"software (engineer|develop)|\b(writ|ship|develop)\w* (\w+ ){0,3}(code|software)", _I),
    re.compile(r"\bcod(ing|ebase)s?\b|programming", _I),
    re.compile(r"\bapis?\b|microservice|back[- ]?end|full[- ]?stack|\bservices\b", _I),
    re.compile(r"kubernetes|docker|terraform|ci/cd|\bgit\b|infrastructure as code", _I),
]
# Checked on 721 such postings of 9 companies: 4 of the 5 kept the security and infrastructure jobs that involve code, and
# dropped nearly all the mechanical, electrical and test jobs.
_SIGNS_NEEDED = 4

_LEVEL = [
    (re.compile(r"\b(intern|interns|internship|co-?op|apprentice(ship)?|working student)\b", _I), "Internship"),
    (
        re.compile(
            r"\b(junior|jr\.?|new[- ]?grad(uate)?s?|university grad(uate)?s?|graduate|entry[- ]level|early[- ]career"
            r"|campus|recent grads?)\b|\b(engineer|developer|sde|swe) (I|1)\b(?!\s*/)",
            _I,
        ),
        "Too junior",
    ),
    (re.compile(r"\b(staff|principal|distinguished|fellow)\b", _I), "Too senior"),
    (
        re.compile(
            r"\b(director|vp|vice president|head of|chief|cto)\b"
            r"|^((senior|sr\.?|group|lead) )?manager\b|\bmanager\s*($|[,(/|:–—-])"
            r"|^[^,(]*\b(engineering|development|product|program|project|account|success|marketing|partner) managers?\b",
            _I,
        ),
        "Management role",
    ),
]

_NOT_RELEVANT = [
    (re.compile(r"\b(account executive|sales (?!engineer)|sales$|recruiter|recruiting|sourcer|marketing|counsel|public relations|pr specialist|trust (&|and) safety)", _I), "Sales or business role"),
    (re.compile(r"\b(help ?desk|it support|desktop support|support engineer|support specialist|technical support)\b", _I), "Support role"),
    (re.compile(r"\b(manual (qa|test)|qa tester|quality assurance tester)", _I), "Manual QA role"),
    (re.compile(r"\b(research scientist|ph\.?d|postdoc)", _I), "Research role"),
    (re.compile(r"\b(data (label|annotat)\w*|ai (trainer|tutor)|annotator|prompt rat)", _I), "Data labeling role"),
    (re.compile(r"\b(mechanical|electrical|civil|chemical|manufacturing|hvac|structural|hardware|facilities|biomedical) engineer", _I), "Not a software role"),
]

_STATES = (
    "Alabama|Alaska|Arizona|Arkansas|California|Colorado|Connecticut|Delaware|Florida|Georgia|Hawaii|Idaho|Illinois"
    "|Indiana|Iowa|Kansas|Kentucky|Louisiana|Maine|Maryland|Massachusetts|Michigan|Minnesota|Mississippi|Missouri"
    "|Montana|Nebraska|Nevada|New Hampshire|New Jersey|New Mexico|New York|North Carolina|North Dakota|Ohio|Oklahoma"
    "|Oregon|Pennsylvania|Rhode Island|South Carolina|South Dakota|Tennessee|Texas|Utah|Vermont|Virginia|Washington"
    "|West Virginia|Wisconsin|Wyoming|District of Columbia"
)
_CODES = (
    "AL|AK|AZ|AR|CA|CO|CT|DE|FL|GA|HI|ID|IL|IN|IA|KS|KY|LA|ME|MD|MA|MI|MN|MS|MO|MT|NE|NV|NH|NJ|NM|NY|NC|ND|OH|OK"
    "|OR|PA|RI|SC|SD|TN|TX|UT|VT|VA|WA|WV|WI|WY|DC"
)
_US_CITIES = (
    "San Francisco|Bay Area|NYC|Seattle|Bellevue|Redmond|Kirkland|Los Angeles|San Diego|San Jose|San Mateo|Palo Alto"
    "|Menlo Park|Mountain View|Sunnyvale|Santa Clara|Cupertino|Oakland|Chicago|Boston|Austin|Dallas|Houston|Denver"
    "|Boulder|Atlanta|Miami|Philadelphia|Pittsburgh|Phoenix|Portland|Salt Lake City|Nashville|Raleigh|Charlotte"
    "|Detroit|Minneapolis|Honolulu|Brooklyn|Manhattan"
)
_US = re.compile(rf"\b(United States|USA|U\.S\.A?\.?|{_STATES}|{_US_CITIES})\b", _I)
# Codes are matched in capitals only: "or", "in" and "me" are also words.
_US_CODES = re.compile(rf"(?:(?:,|-|–)\s*(?:{_CODES})\b(?!,?\s*(?:Canada|CAN)\b)|\bUS\b|\bSF\b|^\s*(?:NY|SF|DC)\b)")

_ABROAD = re.compile(
    r"\b(Canada|Toronto|Vancouver|Montr[eé]al|Ottawa|Calgary|Waterloo|Ontario|Quebec|Alberta|British Columbia|(?<!New )Mexico|CDMX|MX|Guadalajara|Brazil|Brasil|S[aã]o Paulo"
    r"|Argentina|Buenos Aires|Chile|Santiago|Colombia|Bogot[aá]|Medell[ií]n|Peru|Lima|Costa Rica|Uruguay|LATAM"
    r"|United Kingdom|UK|England|Scotland|London|Manchester|Edinburgh|Cambridge, UK|Ireland|Dublin|France|Paris|Germany|Berlin|Munich"
    r"|Hamburg|Frankfurt|Netherlands|Amsterdam|Belgium|Brussels|Luxembourg|Switzerland|Zurich|Z[uü]rich|Geneva|Austria|Vienna"
    r"|Spain|Madrid|Barcelona|Portugal|Lisbon|Porto|Italy|Milan|Rome|Greece|Athens|Sweden|Stockholm|Norway|Oslo|Denmark"
    r"|Copenhagen|Finland|Helsinki|Iceland|Poland|Warsaw|Krak[oó]w|Wroc[lł]aw|Gda[nń]sk|Czech\w*|Prague|Brno|Slovakia|Hungary|Budapest"
    r"|Romania|Bucharest|Bulgaria|Sofia|Serbia|Belgrade|Croatia|Zagreb|Slovenia|Estonia|Tallinn|Latvia|Lithuania|Vilnius"
    r"|Ukraine|Kyiv|Armenia|Yerevan|Turkey|T[uü]rkiye|Istanbul|Israel|Tel[- ]Aviv|Cyprus|Malta|Egypt|Cairo|UAE|United Arab Emirates|Dubai|Abu Dhabi"
    r"|Saudi Arabia|Riyadh|Qatar|Doha|South Africa|Cape Town|Johannesburg|Nigeria|Lagos|Kenya|Nairobi|India|Bangalore|Bengaluru"
    r"|Hyderabad|Mumbai|Pune|Delhi|Gurgaon|Gurugram|Noida|Chennai|Pakistan|Bangladesh|Sri Lanka|Singapore|Malaysia|Kuala Lumpur"
    r"|Indonesia|Jakarta|Philippines|Manila|Thailand|Bangkok|Vietnam|Hanoi|Ho Chi Minh|China|Beijing|Shanghai|Shenzhen|Hong Kong"
    r"|Taiwan|Taipei|Japan|Tokyo|Osaka|Korea|Seoul|Australia|Sydney|Melbourne|Brisbane|Canberra|New Zealand|Auckland|Wellington"
    r"|EMEA|APAC|Europe|European Union|EU)\b",
    _I,
)
# "Toronto, CA" is in Canada, not California.
_CANADIAN = re.compile(r"\b(Toronto|Vancouver|Montr[eé]al|Ottawa|Calgary|Waterloo|Ontario|Quebec|Alberta|BC|ON|QC),? CA\b")
_REMOTE = re.compile(r"\bremote\b", _I)

# Places close enough to count as the city itself.
_NEARBY = {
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
}


def _plain(text: str) -> str:
    """Without accents, so "San José" is "San Jose"."""
    return "".join(c for c in unicodedata.normalize("NFKD", text) if not unicodedata.combining(c))


def in_preferred_place(location: str | None, places: list[str]) -> bool:
    location = _plain(location or "")
    for place in places:
        city, _, state = (part.strip() for part in _plain(place).partition(","))
        # "Portland, OR" shouldn't match "Portland, ME".
        elsewhere = rf"(?!\s*,\s*(?!{state.upper()}\b)[A-Z]{{2}}\b)" if re.fullmatch(r"[A-Za-z]{2}", state) else ""
        for name in [city, *_NEARBY.get(city.lower(), [])]:
            if name and re.search(rf"(?<!\w)(?i:{re.escape(name)})(?!\w){elsewhere}", location):
                return True
    return False


def is_abroad(location: str | None) -> bool:
    """True only when the location names somewhere abroad and nowhere in the US."""
    location = _CANADIAN.sub("Canada", location or "")
    if not location or _US.search(location) or _US_CODES.search(location):
        return False
    return bool(_ABROAD.search(location))


def is_remote(location: str | None, workplace: str | None) -> bool:
    return workplace == "remote" or (workplace is None and bool(_REMOTE.search(location or "")))


def is_preferred(location: str | None, workplace: str | None, profile: dict) -> bool:
    if profile["prefer_remote"] and is_remote(location, workplace):
        return True
    return in_preferred_place(location, profile["preferred_places"])


def score(title: str, favored: bool = False, profile: dict | None = None) -> int:
    """How early a posting should come up for review: AI work first, then software, then the titles that could be either."""
    if profile and profile.get("job_titles"):
        return 2 + favored
    points = 3 if _AI_TITLE.search(title) else 2 if _CLEARLY_SOFTWARE.search(title) else 0
    return points + favored


def rejection(
    title: str,
    location: str | None,
    workplace: str | None,
    pay_max: int | None,
    profile: dict,
    description: str | None = None,
) -> str | None:
    """Why this posting is a clear mismatch, or None when it needs a proper look."""
    titles = profile.get("job_titles") or []
    if titles:
        # The rules below are about software jobs, so the person's own titles replace all of them.
        if not any(has_words(title, wanted) for wanted in titles):
            return "Not one of the job titles you're looking for"
    elif reason := _title_mismatch(title, description):
        return reason
    if is_abroad(location):
        return "Outside the US"
    if workplace and workplace not in profile["workplaces"]:
        return {"remote": "Remote", "hybrid": "Hybrid", "onsite": "On-site"}[workplace] + " work"
    if not profile["anywhere_in_us"] and _names_a_place(location):
        if not is_remote(location, workplace) and not in_preferred_place(location, profile["preferred_places"]):
            return "Not in a preferred place"
    if pay_max is not None and pay_max < profile["pay_min"]:
        return f"Pays less than ${profile['pay_min']:,}"
    return None


def has_words(title: str, wanted: str) -> bool:
    """Whether a title has every word of the wanted one, in any order. A plural counts as the same word."""
    words = {_singular(word) for word in re.findall(r"\w+", _plain(title).lower())}
    return {_singular(word) for word in re.findall(r"\w+", _plain(wanted).lower())} <= words


def _singular(word: str) -> str:
    return word[:-1] if len(word) > 3 and word.endswith("s") and not word.endswith("ss") else word


def _title_mismatch(title: str, description: str | None) -> str | None:
    """Why this isn't a software or AI engineering job at the right level."""
    # "Member of Technical Staff" is an ordinary engineering title at many AI companies.
    level_title = re.sub(r"technical staff", "", title, flags=_I)
    for pattern, reason in _LEVEL:
        if pattern.search(level_title):
            return reason
    for pattern, reason in _NOT_RELEVANT:
        if pattern.search(title):
            return reason
    if not any(p.search(title) for p in _RELEVANT):
        return "Not a software or AI engineering title"
    if description and not _CLEARLY_SOFTWARE.search(title):
        if sum(bool(sign.search(description)) for sign in _SIGNS_OF_SOFTWARE) < _SIGNS_NEEDED:
            return "The description doesn't show software work"
    return None


def _names_a_place(location: str | None) -> bool:
    """False for locations like "Hybrid" or "United States", which say too little to reject on."""
    rest = re.sub(r"\b(hybrid|remote|distributed|on-?site|in-?office|n/a|multiple|various|locations?|united states|usa?)\b", "", location or "", flags=_I)
    return bool(re.search(r"\w", rest))
