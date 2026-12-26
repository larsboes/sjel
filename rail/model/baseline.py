"""Fit historical distributions, export a SQLite lookup and score all held-out stops."""

import argparse
import hashlib
import json
import sqlite3
import sys
import tempfile
from pathlib import Path

from events import analysis_db

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from connection_risk import CACHE, FEATURES, FEATURE_DEFAULTS, LEVELS, SCHEMA_VERSION

KEYS = ", ".join(FEATURES)


def fit(db, cache):
    db.execute(
        "CREATE OR REPLACE TEMP VIEW train AS FROM read_parquet("
        "getvariable('train_path'))"
    )
    db.execute("""
        CREATE OR REPLACE TEMP TABLE history (
            level UTINYINT, event VARCHAR, eva INTEGER, kind VARCHAR, number VARCHAR,
            hour SMALLINT, weekday SMALLINT, cancelled BIGINT, bins MAP(INTEGER, UBIGINT),
            ran BIGINT, late BIGINT, median INTEGER
        )
    """)
    # EVA is in every grouping except the type-only fallback. Partition once so
    # exact histograms never have to accumulate across the full dataset at once.
    with tempfile.NamedTemporaryFile(
        dir=cache, suffix=".parquet", delete=False
    ) as temporary:
        shards = Path(temporary.name)
    try:
        db.execute(
            f"""
            COPY (SELECT event, {KEYS}, delay, cancelled, hash(eva) % 32 AS shard
                  FROM train ORDER BY shard)
            TO ? (FORMAT PARQUET, COMPRESSION ZSTD)
        """,
            [str(shards)],
        )
        db.execute("SET VARIABLE shard_path = ?", [str(shards)])
        for shard in range(32):
            db.execute("SET VARIABLE shard = ?", [shard])
            db.execute("""
                CREATE OR REPLACE TEMP VIEW shard AS
                FROM read_parquet(getvariable('shard_path')) WHERE shard = getvariable('shard')
            """)
            for level, features, minimum in LEVELS:
                if "eva" in features:
                    fit_level(db, "shard", level, features, minimum)
        for level, features, minimum in LEVELS:
            if "eva" not in features:
                fit_level(db, "train", level, features, minimum)
    finally:
        shards.unlink(missing_ok=True)
    for level, count in db.execute(
        "SELECT level, count(*) FROM history GROUP BY level ORDER BY level"
    ).fetchall():
        print(f"Level {level}, {count:,} training cells", file=sys.stderr, flush=True)
    artifact = cache / "history-cells.parquet"
    temporary = artifact.with_suffix(".part")
    db.execute(
        f"COPY (FROM history ORDER BY level, event, {KEYS}) TO ? "
        "(FORMAT PARQUET, COMPRESSION ZSTD)",
        [str(temporary)],
    )
    temporary.replace(artifact)


def fit_level(db, source, level, features, minimum):
    keys = ", ".join(features)
    columns = ", ".join(
        feature
        if feature in features
        else f"{FEATURE_DEFAULTS[feature]!r} AS {feature}"
        for feature in FEATURES
    )
    db.execute(f"""
        INSERT INTO history
        SELECT {level}, event, {columns},
               count(*) FILTER (WHERE cancelled), histogram(delay),
               count(delay), count(*) FILTER (WHERE delay > 5),
               quantile_disc(delay, 0.5)
        FROM {source}
        WHERE {"number != ''" if "number" in features else "true"}
        GROUP BY event, {keys}
        HAVING count(*) >= {minimum}
    """)


def score(db):
    db.execute(
        "CREATE OR REPLACE TEMP VIEW test AS FROM read_parquet(getvariable('test_path'))"
    )
    db.execute(
        "CREATE OR REPLACE TEMP VIEW cells AS FROM read_parquet(getvariable('cells_path'))"
    )
    joins = []
    levels = []
    for level, features, _ in LEVELS:
        alias = f"h{level}"
        match = " AND ".join(
            f"{alias}.{feature} = t.{feature}" for feature in ("event", *features)
        )
        joins.append(f"LEFT JOIN cells {alias} ON {alias}.level = {level} AND {match}")
        levels.append(alias)
    coalesce = {
        field: "coalesce(" + ", ".join(f"{level}.{field}" for level in levels) + ")"
        for field in ("level", "median", "ran", "late")
    }
    # Choose the most specific distribution before projecting its delay stats.
    # Mask all-cancelled cells: their delay conditional on running is undefined.
    row_fields = ", ".join(
        f"CASE {coalesce['level']} "
        + " ".join(
            f"WHEN {i} THEN {alias}.{field}" for i, alias in enumerate(levels, 1)
        )
        + f" END AS {field}"
        for field in ("median", "ran", "late")
    )
    query = f"""
        WITH predictions AS (
            SELECT t.event, t.delay, {coalesce["level"]} AS level, {row_fields}
            FROM test t {" ".join(joins)} WHERE t.delay IS NOT NULL
        ),
        probabilities AS (
            SELECT *, late::DOUBLE / nullif(ran, 0) AS p, delay > 5 AS y
            FROM predictions
        )
        SELECT event, level, least(9, floor(p*10))::INTEGER AS bin,
               count(*) AS n, count(p) AS scored, sum(abs(delay - median)) AS absolute_error,
               sum((round(p, 12) - y::INTEGER)^2) AS square_error,
               sum(p) AS sum_predicted, sum(y::INTEGER) AS late_count
        FROM probabilities
        GROUP BY GROUPING SETS ((event, bin), (event, level))
        ORDER BY event, level NULLS LAST, bin NULLS LAST
    """
    rows = db.execute(query).fetchall()
    results = {}
    for event in ("arrival", "departure"):
        scored_bins = []
        fallback_counts = {}
        for tag, level, bucket, n, scored, error, squared, predicted, late in rows:
            if tag != event:
                continue
            if bucket is None and (level is not None or not scored):
                if level is not None:
                    fallback_counts[str(level)] = n
            if bucket is not None and scored:
                scored_bins.append(
                    {
                        "bin": bucket,
                        "n": scored,
                        "mae_minutes": round(error / scored, 12),
                        "brier": round(squared / scored, 12),
                        "predicted": round(predicted / scored, 12),
                        "observed": round(late / scored, 12),
                    }
                )
        (all_events,) = db.execute(
            "SELECT count(*) FROM test WHERE event = ? AND delay IS NOT NULL", [event]
        ).fetchone()
        count = sum(cell["n"] for cell in scored_bins)
        results[event] = {
            "eligible_events": all_events,
            "scored_events": count,
            "mae_minutes": round(
                sum(b["n"] * b["mae_minutes"] for b in scored_bins) / count, 10
            ),
            "brier_delay_gt_5": round(
                sum(b["n"] * b["brier"] for b in scored_bins) / count, 10
            ),
            "ece_delay_gt_5": round(
                sum(b["n"] * abs(b["predicted"] - b["observed"]) for b in scored_bins)
                / count,
                10,
            ),
            "fallback_counts": fallback_counts,
            "calibration": scored_bins,
        }
    return results


def sqlite_rows(rows):
    for *key, cancelled, bins in rows:
        encoded = json.dumps(sorted((bins or {}).items()), separators=(",", ":"))
        yield (*key, cancelled, encoded)


def export(db, cache):
    path = cache / "history.sqlite"
    with tempfile.NamedTemporaryFile(
        dir=cache, suffix=".sqlite", delete=False
    ) as temporary:
        partial = Path(temporary.name)
    try:
        with sqlite3.connect(partial) as output:
            output.executescript(f"""
                PRAGMA user_version = {SCHEMA_VERSION};
                CREATE TABLE distributions (
                    level INTEGER, event TEXT, eva INTEGER, kind TEXT, number TEXT,
                    hour INTEGER, weekday INTEGER, cancelled INTEGER NOT NULL, bins TEXT NOT NULL,
                    PRIMARY KEY (level, event, {KEYS})
                ) WITHOUT ROWID;
            """)
            cursor = db.execute(f"""
                SELECT level, event, {KEYS}, cancelled, bins
                FROM read_parquet(getvariable('cells_path')) ORDER BY level, event, {KEYS}
            """)
            while rows := cursor.fetchmany(20_000):
                output.executemany(
                    "INSERT INTO distributions VALUES (?,?,?,?,?,?,?,?,?)",
                    sqlite_rows(rows),
                )
        output.close()
        partial.replace(path)
    finally:
        partial.unlink(missing_ok=True)
    with path.open("rb") as stream:
        return {
            "bytes": path.stat().st_size,
            "sha256": hashlib.file_digest(stream, "sha256").hexdigest(),
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("step", choices=("fit", "score", "export"))
    parser.add_argument("--cache", type=Path, default=CACHE)
    args = parser.parse_args()
    with analysis_db(args.cache) as db:
        for variable, file in (
            ("train_path", "events-train.parquet"),
            ("test_path", "events-holdout.parquet"),
            ("cells_path", "history-cells.parquet"),
        ):
            db.execute(f"SET VARIABLE {variable} = ?", [str(args.cache / file)])
        if args.step == "fit":
            fit(db, args.cache)
        elif args.step == "score":
            print(json.dumps(score(db), indent=2))
        else:
            print(json.dumps(export(db, args.cache), indent=2))


if __name__ == "__main__":
    main()
