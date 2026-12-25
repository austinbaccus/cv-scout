import httpx
import pytest

from finder import feeds


@pytest.mark.parametrize(
    "text, board",
    [
        ("https://job-boards.greenhouse.io/figma", ("greenhouse", "figma")),
        ("https://boards.greenhouse.io/embed/job_board?for=figma", ("greenhouse", "figma")),
        ('<script src="https://boards.greenhouse.io/embed/job_board/js?for=figma"></script>', ("greenhouse", "figma")),
        ("https://jobs.lever.co/palantir/123", ("lever", "palantir")),
        ("https://jobs.ashbyhq.com/openai", ("ashby", "openai")),
        ("https://www.linkedin.com/jobs", None),
        ("https://jobs.lever.co/one https://jobs.lever.co/two", None),
    ],
)
def test_find_board(text, board):
    assert feeds.find_board(text) == board


def _client(handler):
    return httpx.Client(transport=httpx.MockTransport(handler))


def test_detect_reads_the_page_when_the_address_says_nothing():
    page = '<a href="https:\\/\\/jobs.ashbyhq.com\\/acme\\/1">Engineer</a>'
    assert feeds.detect("https://acme.com/careers", _client(lambda r: httpx.Response(200, text=page))) == ("ashby", "acme")
    assert feeds.detect("https://acme.com/careers", _client(lambda r: httpx.Response(403))) is None


def test_greenhouse():
    data = {
        "jobs": [
            {
                "id": 5,
                "absolute_url": "https://acme.com/jobs?gh_jid=5",
                "title": " AI Engineer ",
                "company_name": "Acme",
                "location": {"name": "Hybrid"},
                "offices": [{"name": "Austin, TX"}, {"name": "New York, NY"}],
                "content": "&lt;p&gt;Build &amp;amp; ship.&lt;/p&gt;&lt;ul&gt;&lt;li&gt;Python&lt;/li&gt;&lt;/ul&gt;",
                "pay_input_ranges": [{"min_cents": 15000000, "max_cents": 19000000, "currency_type": "USD"}],
                "first_published": "2026-12-01T10:00:00-05:00",
            }
        ]
    }
    [job] = feeds.fetch("greenhouse", "acme", _client(lambda r: httpx.Response(200, json=data)))
    assert job.title == "AI Engineer"
    assert job.location == "Hybrid: Austin, TX; New York, NY"
    assert job.workplace == "hybrid"
    assert (job.pay_min, job.pay_max) == (150_000, 190_000)
    assert job.description == "Build & ship.\n• Python"
    assert job.apply_url == "https://job-boards.greenhouse.io/acme/jobs/5"


def test_lever():
    data = [
        {
            "text": "Engineer",
            "hostedUrl": "https://jobs.lever.co/acme/1",
            "applyUrl": "https://jobs.lever.co/acme/1/apply",
            "categories": {"location": "Remote"},
            "country": "US",
            "workplaceType": "remote",
            "descriptionPlain": "Pay: $120,000 - $150,000",
            "createdAt": 1786469891368,
        }
    ]
    [job] = feeds.fetch("lever", "acme", _client(lambda r: httpx.Response(200, json=data)))
    assert (job.location, job.workplace, job.pay_max) == ("Remote, US", "remote", 150_000)


def test_ashby_adds_the_country_and_skips_unlisted():
    listed = {
        "title": "Engineer",
        "jobUrl": "https://jobs.ashbyhq.com/acme/1",
        "location": "HQ",
        "address": {"postalAddress": {"addressCountry": "Germany"}},
        "publishedAt": "2026-11-05T02:20:02.702+00:00",
    }
    data = {"jobs": [listed, listed | {"isListed": False}]}
    [job] = feeds.fetch("ashby", "acme", _client(lambda r: httpx.Response(200, json=data)))
    assert job.location == "HQ, Germany"


@pytest.mark.parametrize(
    "site, status, url, apply_url",
    [
        ("https://acme.com/jobs", 404, "https://acme.com/jobs?ashby_jid=1", "https://jobs.ashbyhq.com/acme/1/application?embed=js"),
        ("https://acme.com/jobs", 200, "https://jobs.ashbyhq.com/acme/1", None),
        ("https://jobs.ashbyhq.com/acme", 404, "https://jobs.ashbyhq.com/acme/1", None),
    ],
)
def test_jobs_link_to_the_companys_site_when_its_ashby_pages_are_off(site, status, url, apply_url):
    job = feeds.Posting(url="https://jobs.ashbyhq.com/acme/1", title="Engineer")
    feeds.link_to_own_site([job], "ashby", "acme", site, _client(lambda r: httpx.Response(status)))
    assert (job.url, job.apply_url) == (url, apply_url)


def test_a_missing_board_gives_a_readable_error():
    with pytest.raises(feeds.FeedError, match="no board called"):
        feeds.fetch("lever", "nope", _client(lambda r: httpx.Response(404)))


@pytest.mark.parametrize(
    "text, pay",
    [
        ("Range: $150,000 - $190,000 USD", (150_000, 190_000)),
        ("$150K–$190K plus equity", (150_000, 190_000)),
        ("CA$150,000 - CA$190,000", None),
        ("$25 - $40 per hour", None),
        ("raised $200 million", None),
    ],
)
def test_pay_from_text(text, pay):
    assert feeds.pay_from_text(text) == pay
