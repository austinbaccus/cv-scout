"""Settings, all read from the environment."""

import os
from pathlib import Path

WEB = Path(__file__).resolve().parents[2]  # platform/web
ROOT = WEB.parents[1]

DATABASE_URL = os.getenv("DATABASE_URL", "postgresql://cv_scout:cv_scout@localhost:5432/cv_scout")
DOCS_DIR = Path(os.getenv("DOCS_DIR", ROOT / "docs"))
INSTRUCTIONS_DIR = Path(os.getenv("INSTRUCTIONS_DIR", ROOT / "instructions"))
RESUMES_DIR = Path(os.getenv("RESUMES_DIR", ROOT / "resumes"))
WEB_DIR = Path(os.getenv("WEB_DIR", WEB / "website" / "dist"))

# Claude Code's own folder. The app sets this, so that the core can add the slash commands there. Unset, it doesn't.
CLAUDE_DIR = Path(os.environ["CLAUDE_DIR"]) if os.getenv("CLAUDE_DIR") else None

# Extra host names the site may be opened under, separated by commas.
ALLOWED_HOSTS = {h.strip().lower() for h in os.getenv("ALLOWED_HOSTS", "").split(",") if h.strip()}
