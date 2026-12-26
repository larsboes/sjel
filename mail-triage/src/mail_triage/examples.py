"""The database of reviewed mail. It works without the model, whose libraries take half a second to load."""

import sqlite3


FEATURE_VERSION = 2
DECISIONS = {"archive", "file_then_archive", "keep", "review"}


def connect(state):
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    db = sqlite3.connect(state / "examples.sqlite3")
    version = db.execute("PRAGMA user_version").fetchone()[0]
    if version not in (0, FEATURE_VERSION):
        db.close()
        raise ValueError("Example database feature version is unsupported")
    with db:
        db.execute("""
            CREATE TABLE IF NOT EXISTS examples (
                thread_id TEXT PRIMARY KEY, sender_group TEXT NOT NULL,
                decision TEXT NOT NULL, indices TEXT NOT NULL, weights TEXT NOT NULL
            )
        """)
        db.execute("""
            CREATE TABLE IF NOT EXISTS holdout (
                thread_id TEXT PRIMARY KEY, email TEXT NOT NULL, findings TEXT NOT NULL,
                decision TEXT NOT NULL, as_of TEXT NOT NULL
            )
        """)
        db.execute(f"PRAGMA user_version = {FEATURE_VERSION}")
    return db
