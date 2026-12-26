"""Prepare planned passenger-rail events from the verified monthly releases."""

import argparse
import calendar
import datetime as dt
import json
import sys
import tempfile
from contextlib import contextmanager
from pathlib import Path

import duckdb

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from connection_risk import CACHE, RAIL_TYPES
from ingest import HERE, valid_file


@contextmanager
def analysis_db(cache):
    with tempfile.TemporaryDirectory(
        dir=cache, prefix="duckdb-", ignore_cleanup_errors=True
    ) as scratch:
        with duckdb.connect(
            config={
                "threads": 4,
                "memory_limit": "4GB",
                "temp_directory": scratch,
                "max_temp_directory_size": "12GB",
                "preserve_insertion_order": False,
            }
        ) as db:
            yield db


def prepare(db, source, cache, cutoff):
    path = cache / f"data-{source['month']}.parquet"
    if not valid_file(path, source):
        raise SystemExit(f"Run ingest.py before preparing events. Invalid file {path}")
    first = dt.date.fromisoformat(source["month"] + "-01")
    next_month = first + dt.timedelta(
        days=calendar.monthrange(first.year, first.month)[1]
    )
    # Upstream supplies Europe/Berlin wall-clock minutes, including the repeated
    # hour. Exclude its Sunday entirely to avoid ambiguous observed delays.
    fallback_sunday = dt.date(first.year, 10, 31)
    fallback_sunday -= dt.timedelta(days=(fallback_sunday.weekday() + 1) % 7)
    return db.execute(
        """
        CREATE OR REPLACE TEMP TABLE month_events AS
        SELECT event, try_cast(eva AS INTEGER) AS eva, upper(trim(train_type)) AS kind,
               coalesce(nullif(ltrim(trim(train_number), '0'), ''), '') AS number,
               hour(planned)::UTINYINT AS hour,
               isodow(planned)::UTINYINT AS weekday,
               planned,
               CASE WHEN NOT cancelled THEN date_diff('minute', planned, actual)::INTEGER END AS delay,
               cancelled,
               id
        FROM read_parquet(?),
        LATERAL (VALUES
            ('arrival', arrival_planned_time, arrival_change_time, coalesce(arrival_is_canceled, false)),
            ('departure', departure_planned_time, departure_change_time, coalesce(departure_is_canceled, false))
        ) AS events(event, planned, actual, cancelled)
        WHERE has_plan_record
          AND NOT coalesce(is_additional_stop, false)
          AND NOT coalesce(is_replacement_train, false)
          AND try_cast(eva AS INTEGER) > 0 AND kind IN (SELECT unnest(?))
          AND planned >= ?::DATE AND planned < ?::DATE
          AND cast(planned AS DATE) != ?::DATE
          AND (cancelled OR actual IS NOT NULL)
          AND (NOT ? OR actual IS NULL OR actual < ?::DATE)
        """,
        [
            str(path),
            sorted(RAIL_TYPES),
            first,
            next_month,
            fallback_sunday,
            source["split"] == "train",
            cutoff,
        ],
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=CACHE)
    args = parser.parse_args()
    manifest = json.loads((HERE / "sources.json").read_text())
    (holdout_month,) = (
        item["month"] for item in manifest["files"] if item["split"] == "holdout"
    )
    cutoff = dt.date.fromisoformat(holdout_month + "-01")
    with analysis_db(args.cache) as db:
        for split in ("train", "holdout"):
            db.execute("DROP TABLE IF EXISTS events")
            for source in manifest["files"]:
                if source["split"] != split:
                    continue
                prepare(db, source, args.cache, cutoff)
                counts = db.execute(
                    "SELECT event, count(*), count(*) FILTER (WHERE cancelled) "
                    "FROM month_events GROUP BY event ORDER BY event"
                ).fetchall()
                print(source["month"], counts, flush=True)
                db.execute(
                    "CREATE TEMP TABLE IF NOT EXISTS events AS FROM month_events LIMIT 0"
                )
                db.execute("INSERT INTO events FROM month_events")
            dest = args.cache / f"events-{split}.parquet"
            partial = dest.with_suffix(".part")
            db.execute(
                "COPY events TO ? (FORMAT PARQUET, COMPRESSION ZSTD)", [str(partial)]
            )
            partial.replace(dest)


if __name__ == "__main__":
    main()
