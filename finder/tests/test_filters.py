import pytest

from finder import filters
from finder.filters import is_abroad

PROFILE = {
    "pay_min": 100_000,
    "industries": ["space"],
    "workplaces": ["remote", "hybrid", "onsite"],
    "prefer_remote": True,
    "preferred_places": ["Seattle, WA", "San Jose, CA", "Portland, OR"],
    "anywhere_in_us": True,
}


def rejection(title="Software Engineer", location=None, pay_max=None, workplace=None, **changes):
    return filters.rejection(title, location, workplace, pay_max, PROFILE | changes)


def is_preferred(location, workplace, **changes):
    return filters.is_preferred(location, workplace, PROFILE | changes)


@pytest.mark.parametrize(
    "title",
    [
        "Software Engineer",
        "Senior Backend Engineer, Payments",
        "Applied AI Engineer",
        "Forward Deployed Engineer",
        "AI Solutions Engineer",
        "AI Consultant",
        "Member of Technical Staff",
        "Full-Stack Developer (React/Node)",
        "Software Engineer II",
        "Senior Software Engineer, Internal Tools",
        "Lead Software Engineer",
        "Software Engineer, Account Manager Tools",
        "Machine Learning Engineer",
        "Engineer, Platform",
    ],
)
def test_relevant_titles_pass(title):
    assert rejection(title, "Seattle, WA", None) is None


@pytest.mark.parametrize(
    "title, reason",
    [
        ("Staff Software Engineer", "Too senior"),
        ("Principal AI Engineer", "Too senior"),
        ("Software Engineering Intern", "Internship"),
        ("Software Engineer, New Grad", "Too junior"),
        ("Software Engineer I", "Too junior"),
        ("Engineering Manager, AI Platform", "Management role"),
        ("Manager, Software Engineering", "Management role"),
        ("Account Executive, AI", "Sales or business role"),
        ("Technical Support Engineer", "Support role"),
        ("Strategic Finance Lead, Product & Engineering", "Not a software or AI engineering title"),
        ("Chef", "Not a software or AI engineering title"),
    ],
)
def test_clear_mismatches_are_rejected(title, reason):
    assert rejection(title, "Seattle, WA", None) == reason


@pytest.mark.parametrize(
    "location, abroad",
    [
        ("London, UK", True),
        ("Remote - Canada", True),
        ("Toronto, CA", True),
        ("Hybrid: Lisbon, Portugal", True),
        ("Mexico City, Mexico", True),
        ("Santa Fe, New Mexico", False),
        ("San Francisco, CA", False),
        ("Dublin, CA", False),
        ("London, UK; New York, NY", False),
        ("Remote (US), Remote (Canada)", False),
        ("Remote", False),
        ("Hybrid", False),
        (None, False),
    ],
)
def test_only_places_with_no_us_option_are_abroad(location, abroad):
    assert is_abroad(location) is abroad


def test_pay_is_only_a_reason_when_stated_and_low():
    assert rejection(pay_max=90_000) == "Pays less than $100,000"
    assert rejection(pay_max=100_000) is None
    assert rejection() is None
    assert rejection(pay_max=110_000, pay_min=120_000) == "Pays less than $120,000"


def test_work_modes():
    assert rejection(workplace="onsite", workplaces=["remote"]) == "On-site work"
    assert rejection(workplace="remote", workplaces=["remote"]) is None
    assert rejection(workplace=None, workplaces=["remote"]) is None


@pytest.mark.parametrize(
    "location, workplace, passes",
    [
        ("Boston, MA", "onsite", False),
        ("Boston, MA; Seattle, WA", "hybrid", True),
        ("Boston, MA", "remote", True),
        ("Hybrid", "hybrid", True),
        ("United States", None, True),
        (None, None, True),
    ],
)
def test_only_preferred_places(location, workplace, passes):
    assert (rejection(location=location, workplace=workplace, anywhere_in_us=False) is None) is passes


@pytest.mark.parametrize(
    "location, workplace, preferred",
    [
        ("Seattle, WA", "onsite", True),
        ("Kirkland, WA", "hybrid", True),
        ("US-WA-Seattle, United States", None, True),
        ("San José, California", None, True),
        ("Portland, Oregon", None, True),
        ("Portland, ME", None, False),
        ("New York, NY", "remote", True),
        ("Remote, US", None, True),
        ("New York, NY", "hybrid", False),
        (None, None, False),
    ],
)
def test_preferred_places(location, workplace, preferred):
    assert is_preferred(location, workplace) is preferred


def test_remote_is_only_preferred_when_the_user_says_so():
    assert not is_preferred("Remote, US", "remote", prefer_remote=False)


@pytest.mark.parametrize(
    "title, description, reason",
    [
        ("Systems Engineer", "Design hydraulic systems in SolidWorks. Some Python.", "The description doesn't show software work"),
        ("Infrastructure Engineer", "Write software in Go and Python. Run our APIs on Kubernetes.", None),
        ("Software Engineer", "Join us.", None),
        ("Systems Engineer", None, None),
    ],
)
def test_vague_titles_need_a_description_about_software(title, description, reason):
    assert filters.rejection(title, "Seattle, WA", None, None, PROFILE, description) == reason


def test_score_puts_ai_first_and_target_industries_a_little_higher():
    titles = ["AI Engineer", "Backend Engineer", "Systems Engineer"]
    assert [filters.score(t) for t in titles] == [3, 2, 0]
    assert filters.score("Backend Engineer", favored=True) == 3
    assert filters.score("Nurse", profile={"job_titles": ["Nurse"]}) == 2


@pytest.mark.parametrize(
    ("title", "fits"),
    [
        ("Registered Nurse, ICU", True),
        ("Nurse Manager", True),
        ("Office Managers (Part-time)", True),
        ("Nursery Teacher", False),
        ("Software Engineer", False),
    ],
)
def test_own_job_titles_replace_the_software_rules(title, fits):
    problem = rejection(title, job_titles=["Nurse", "Office Manager"])
    assert (problem is None) == fits


def test_own_job_titles_still_follow_place_and_pay():
    assert rejection("Nurse", job_titles=["Nurse"], location="Berlin, Germany") == "Outside the US"
    assert "Pays less" in rejection("Nurse", job_titles=["Nurse"], pay_max=50_000)
