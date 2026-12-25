"""Where the app keeps its files, and the settings a person can change."""

import os
import sys
from pathlib import Path

FROZEN = getattr(sys, "frozen", False)
REPO = Path(__file__).resolve().parents[2]

DATA_DIR = Path(os.getenv("CAREER_BLOPS_DATA", Path.home() / "Library" / "Application Support" / "Career Blops"))

# What the app ships with. In the built app everything is in Contents/Resources.
RESOURCES = Path(sys.executable).resolve().parents[1] / "Resources" if FROZEN else REPO
WEB_DIR = RESOURCES / "web" if FROZEN else REPO / "web" / "dist"
POSTGRES_DIR = RESOURCES / "postgres" if FROZEN else REPO / "desktop" / "build" / "postgres"

DEFAULTS = {"HOST": "127.0.0.1", "PORT": "8080", "FINDER_INTERVAL_HOURS": "6", "ALLOWED_HOSTS": ""}
TEMPLATE = """\
# Settings of the Career Blops app. Quit the app and open it again after a change.

# 127.0.0.1 lets only this Mac open the website and the MCP server. 0.0.0.0 lets every device on your
# network do so. There is no login, so only use that on a network you trust.
HOST=127.0.0.1

# Port the website and the MCP server listen on. Agents connect to it, so update them if you change it.
PORT=8080

# How often the finder reads each public job feed, in hours. 0 turns the timer off.
FINDER_INTERVAL_HOURS=6

# Only needed to open the site under a name like jobs.example.com.
ALLOWED_HOSTS=
"""


def load() -> dict[str, str]:
    """The settings in settings.env, which is written with the defaults the first time."""
    file = DATA_DIR / "settings.env"
    if not file.exists():
        file.write_text(TEMPLATE)
    values = dict(DEFAULTS)
    for line in file.read_text().splitlines():
        name, equals, value = line.partition("=")
        if equals and name.strip() in DEFAULTS and value.strip():
            values[name.strip()] = value.strip()
    return values
