import pytest

from career_blops.postings import clean_url, name_from_url


@pytest.mark.parametrize(
    "raw, cleaned",
    [
        ("www.ford.com/jobs", "https://www.ford.com/jobs"),
        ("https://Example.com/jobs/?utm_source=x&id=3#apply", "https://example.com/jobs?id=3"),
        ("https://stripe.com/jobs/search?gh_jid=81&gh_src=abc", "https://stripe.com/jobs/search?gh_jid=81"),
        ("https://x.com/careers#/job/12", "https://x.com/careers#/job/12"),
    ],
)
def test_clean_url(raw, cleaned):
    assert clean_url(raw) == cleaned


@pytest.mark.parametrize("raw", ["javascript:alert(1)", "file:///etc/passwd", "ftp://a.com/x", "nonsense", "", "https://me:pw@a.com"])
def test_clean_url_refuses_other_schemes(raw):
    with pytest.raises(ValueError):
        clean_url(raw)


@pytest.mark.parametrize(
    "url, name",
    [
        ("https://www.ford.com/jobs", "Ford"),
        ("https://jobs.ashbyhq.com/linear", "Linear"),
        ("https://job-boards.greenhouse.io/jane-street", "Jane Street"),
        ("https://apply.workable.com/huggingface", "Huggingface"),
    ],
)
def test_name_from_url(url, name):
    assert name_from_url(url) == name
