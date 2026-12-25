"""Connection pool and migrations."""

from importlib import resources

from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

from . import config

pool = ConnectionPool(
    config.DATABASE_URL, min_size=1, max_size=12, open=False, kwargs={"row_factory": dict_row}
)


def migrations() -> list:
    """The migration files, in the order they run."""
    return sorted(
        (f for f in resources.files(__package__).joinpath("migrations").iterdir() if f.name.endswith(".sql")),
        key=lambda f: f.name,
    )


def apply(conn, files: list) -> None:
    """Run those that haven't run yet."""
    conn.execute(
        "CREATE TABLE IF NOT EXISTS schema_migrations"
        " (name text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())"
    )
    done = {r["name"] for r in conn.execute("SELECT name FROM schema_migrations")}
    for file in files:
        if file.name not in done:
            conn.execute(file.read_text())
            conn.execute("INSERT INTO schema_migrations (name) VALUES (%s)", (file.name,))


def migrate() -> None:
    with pool.connection() as conn:
        conn.execute("SELECT pg_advisory_xact_lock(727274)")
        apply(conn, migrations())
