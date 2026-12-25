"""Whether a stranger can open a link to one of the user's repositories. A private one looks like a missing page to them."""

import re
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

_REPO = re.compile(r"(?<![\w.-])(?:https?://)?(?:www\.)?github\.com/([\w-]+/[\w.-]*[\w-])", re.I)
_REMEMBER_SECONDS = 600
_seen: dict[str, tuple[float, bool]] = {}


def repos_in(text: str) -> list[str]:
    """The GitHub repositories a text links to, as "owner/name"."""
    return list(dict.fromkeys(re.sub(r"\.git$", "", repo, flags=re.I) for repo in _REPO.findall(text)))


def is_public(repo: str) -> bool:
    """Whether the repository opens without signing in. When GitHub can't be asked, the answer is no, to be safe."""
    at, public = _seen.get(repo.lower(), (0.0, False))
    if at and time.monotonic() - at < _REMEMBER_SECONDS:
        return public
    try:
        public = _status(f"https://github.com/{repo}") == 200
    except (URLError, OSError):
        return False
    _seen[repo.lower()] = (time.monotonic(), public)
    return public


def hidden_repos(text: str) -> list[str]:
    return [repo for repo in repos_in(text) if not is_public(repo)]


def _status(url: str) -> int:
    """Asked without signing in, as an employer would see it."""
    try:
        with urlopen(Request(url, method="HEAD", headers={"User-Agent": "career-blops"}), timeout=10) as answer:
            return answer.status
    except HTTPError as error:
        # Only these say something about the repository. Anything else is GitHub being busy or down.
        if error.code in (404, 451):
            return error.code
        raise
