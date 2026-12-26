"""Measure transfer feasibility from scheduled DB arrivals and departures."""

import argparse
import calendar
import datetime as dt
import hashlib
import json
import random
import sys
import tempfile
from collections import Counter, defaultdict
from functools import lru_cache
from itertools import groupby
from operator import itemgetter
from pathlib import Path
from statistics import quantiles
from zoneinfo import ZoneInfo

import duckdb

from ingest import HERE, valid_file

sys.path.insert(0, str(HERE.parent))
from connection_risk import (
    BOARDING_MINUTES,
    CACHE,
    MAX_GAP_MINUTES,
    RAIL_TYPES,
    arrival_only_hold,
    connection_hold,
    lookup,
)

SAMPLE_EVERY = 100
BIN_COUNT = 10
BOOTSTRAP_DRAWS = 2_000
BOOTSTRAP_SEED = 202610

# Join the stops immediately before and after the transfer by DB stop ID.
# The separate train_line_ride_id field drops the run's scheduled start time.
PAIR_QUERY = """
WITH bounds AS (
    SELECT ?::DATE AS first_date, ?::DATE AS after_last_date, ?::DATE[] AS clock_changes
),
arrivals AS (
    SELECT
        stops.*,
        floor(epoch(planned_arrival + INTERVAL ({boarding}) MINUTE) / {bucket_seconds})::BIGINT
            AS first_bucket,
        floor(epoch(planned_arrival + INTERVAL ({max_gap}) MINUTE) / {bucket_seconds})::BIGINT
            AS last_bucket
    FROM stops, bounds
    WHERE planned_arrival >= first_date AND planned_arrival < after_last_date
        AND NOT list_contains(clock_changes, planned_arrival::DATE)
        AND md5_number_lower(id) % {sample_every} = 0
),
departures AS (
    SELECT stops.*, floor(epoch(planned_departure) / {bucket_seconds})::BIGINT AS bucket
    FROM stops, bounds
    WHERE planned_departure >= first_date AND planned_departure < after_last_date
        AND NOT list_contains(clock_changes, planned_departure::DATE)
)
SELECT
    arrival.id AS arrival_id, departure.id AS departure_id, following.eva AS next_eva,
    arrival.eva, arrival.kind AS arrival_kind,
    arrival.number AS arrival_number, arrival.planned_arrival,
    departure.kind AS departure_kind, departure.number AS departure_number,
    departure.planned_departure,
    date_diff('minute', arrival.planned_arrival, departure.planned_departure)::INTEGER AS gap_min,
    CASE
        WHEN arrival.arrival_cancelled OR departure.departure_cancelled THEN true
        WHEN arrival.changed_arrival IS NOT NULL AND departure.changed_departure IS NOT NULL
            AND NOT list_contains(bounds.clock_changes, arrival.changed_arrival::DATE)
            AND NOT list_contains(bounds.clock_changes, departure.changed_departure::DATE)
            THEN departure.changed_departure
                < arrival.changed_arrival + INTERVAL ({boarding}) MINUTE
    END AS missed,
    arrival.arrival_cancelled OR departure.departure_cancelled AS cancelled
FROM arrivals AS arrival
CROSS JOIN LATERAL range(arrival.first_bucket, arrival.last_bucket + 1) AS buckets(bucket)
JOIN departures AS departure USING (eva, bucket)
JOIN stops AS previous
    ON previous.id = concat(arrival.ride, '-', arrival.sequence - 1)
JOIN stops AS following
    ON following.id = concat(departure.ride, '-', departure.sequence + 1)
CROSS JOIN bounds
WHERE arrival.ride <> departure.ride
    AND previous.eva <> following.eva
    AND previous.eva <> arrival.eva
    AND following.eva <> departure.eva
    AND previous.planned_departure <= arrival.planned_arrival
    AND following.planned_arrival >= departure.planned_departure
    AND departure.planned_departure BETWEEN
        arrival.planned_arrival + INTERVAL ({boarding}) MINUTE
        AND arrival.planned_arrival + INTERVAL ({max_gap}) MINUTE
""".format(
    boarding=BOARDING_MINUTES,
    max_gap=MAX_GAP_MINUTES,
    bucket_seconds=MAX_GAP_MINUTES * 60,
    sample_every=SAMPLE_EVERY,
)


def holdout_source():
    sources = json.loads((HERE / "sources.json").read_text())
    (source,) = (file for file in sources["files"] if file["split"] == "holdout")
    return source


def cohort_dates(month):
    first = dt.date.fromisoformat(f"{month}-01")
    _, days = calendar.monthrange(first.year, first.month)
    # The publisher partitions by changed time. Omit the edge days where delayed rows
    # are likelier to cross a file boundary.
    first_date = first + dt.timedelta(days=1)
    after_last_date = first + dt.timedelta(days=days - 1)
    berlin = ZoneInfo("Europe/Berlin")
    clock_changes = []
    for offset in range(1, days - 1):
        day = first + dt.timedelta(days=offset)
        midnight = dt.datetime.combine(day, dt.time.min, berlin)
        if midnight.utcoffset() != (midnight + dt.timedelta(days=1)).utcoffset():
            clock_changes.append(day)
    return first_date, after_last_date, clock_changes


def build_pairs(raw, output, month):
    first_date, after_last_date, clock_changes = cohort_dates(month)
    with (
        tempfile.TemporaryDirectory(prefix="sjel-rail-pairs-") as temp,
        duckdb.connect(
            config={"threads": 4, "memory_limit": "3GB", "temp_directory": temp}
        ) as db,
    ):
        db.execute(
            """
            CREATE TEMP TABLE stops AS
            SELECT id, regexp_replace(id, '-[0-9]+$', '') AS ride,
                train_line_station_num AS sequence,
                try_cast(eva AS INTEGER) AS eva, upper(trim(train_type)) AS kind,
                nullif(ltrim(trim(train_number), '0'), '') AS number,
                arrival_planned_time AS planned_arrival,
                arrival_change_time AS changed_arrival,
                departure_planned_time AS planned_departure,
                departure_change_time AS changed_departure,
                coalesce(arrival_is_canceled, false) AS arrival_cancelled,
                coalesce(departure_is_canceled, false) AS departure_cancelled
            FROM read_parquet(?)
            WHERE has_plan_record AND NOT is_additional_stop AND NOT is_replacement_train
                AND upper(trim(train_type)) IN (SELECT unnest(?))
                AND try_cast(eva AS INTEGER) > 0
                AND train_line_station_num > 0
                AND regexp_matches(id, '-[0-9]{10}-[0-9]+$')
            """,
            [str(raw), sorted(RAIL_TYPES)],
        )
        db.execute(
            "CREATE TEMP TABLE candidates AS " + PAIR_QUERY,
            [first_date, after_last_date, clock_changes],
        )
        count, unknown, cancelled, missed, stations, days = db.execute(
            """
            SELECT count(*), count(*) FILTER (WHERE missed IS NULL),
                count(*) FILTER (WHERE cancelled), count(*) FILTER (WHERE missed),
                count(DISTINCT eva), count(DISTINCT planned_arrival::DATE)
            FROM candidates
            """
        ).fetchone()
        db.execute(
            """
            COPY (
                SELECT * EXCLUDE (cancelled) FROM candidates WHERE missed IS NOT NULL
                ORDER BY planned_arrival, arrival_id, next_eva, planned_departure, departure_id
            ) TO ? (FORMAT PARQUET)
            """,
            [str(output)],
        )
    with output.open("rb") as stream:
        sha256 = hashlib.file_digest(stream, "sha256").hexdigest()
    return {
        "first_date": first_date.isoformat(),
        "after_last_date": after_last_date.isoformat(),
        "clock_change_dates_excluded": [day.isoformat() for day in clock_changes],
        "arrival_sample_fraction": 1 / SAMPLE_EVERY,
        "planned_gap_min": [BOARDING_MINUTES, MAX_GAP_MINUTES],
        "boarding_min": BOARDING_MINUTES,
        "candidate_pairs": count,
        "pairs_with_unknown_outcome": unknown,
        "pairs_with_cancelled_event": cancelled,
        "pairs_missed": missed,
        "station_count": stations,
        "arrival_date_count": days,
        "bytes": output.stat().st_size,
        "sha256": sha256,
    }


class Calibration:
    def __init__(self):
        # Each bin stores count, sum of predictions, and observed misses.
        self.bins = [[0, 0.0, 0] for _ in range(BIN_COUNT)]
        self.squared_error = 0.0

    def add(self, probability, missed):
        index = min(int(probability * BIN_COUNT), BIN_COUNT - 1)
        self.bins[index][0] += 1
        self.bins[index][1] += probability
        self.bins[index][2] += missed
        error = (probability - missed) ** 2
        self.squared_error += error
        return error

    def result(self):
        count = sum(row[0] for row in self.bins)
        if count == 0:
            raise ValueError(
                "No transfer pairs had predictions from both distributions"
            )
        return {
            "brier": round(self.squared_error / count, 10),
            "ece": round(
                sum(abs(predicted - observed) for _, predicted, observed in self.bins)
                / count,
                10,
            ),
            "mean_predicted": round(sum(row[1] for row in self.bins) / count, 10),
            "mean_observed": round(sum(row[2] for row in self.bins) / count, 10),
            "bins": [
                {
                    "min_probability": index / BIN_COUNT,
                    "max_probability": (index + 1) / BIN_COUNT,
                    "count": n,
                    "mean_predicted": round(predicted / n, 10) if n else None,
                    "mean_observed": round(observed / n, 10) if n else None,
                }
                for index, (n, predicted, observed) in enumerate(self.bins)
            ],
        }


def paired_brier_intervals(daily, controls):
    """Resample whole arrival dates so repeated pairs on a date stay together."""
    random_source = random.Random(BOOTSTRAP_SEED)
    samples = [[] for _ in controls]
    for _ in range(BOOTSTRAP_DRAWS):
        days = random_source.choices(daily, k=len(daily))
        total = sum(day[0] for day in days)
        independent_error = sum(day[-1] for day in days)
        for index, distribution in enumerate(samples, start=1):
            distribution.append(
                (sum(day[index] for day in days) - independent_error) / total
            )
    bounds = {}
    for control, draws in zip(controls, samples):
        percentiles = quantiles(draws, n=40, method="inclusive")
        bounds[control] = [round(percentiles[0], 10), round(percentiles[-1], 10)]
    return bounds


def rows_from(cursor):
    while rows := cursor.fetchmany(8_192):
        yield from rows


def rank_choices(choices, policies, outcomes):
    # Rows arrive in departure order, so min/max break ties before reading outcomes.
    selected = [max(choices, key=itemgetter(0))]
    selected.extend(
        min(choices, key=lambda choice: choice[1][index])
        for index in range(len(policies) - 1)
    )
    for policy, (gap, _, missed) in zip(policies, selected):
        outcomes[policy][0] += not missed
        outcomes[policy][1] += gap


def score_pairs(path, database):
    metrics = {
        "arrival_only": Calibration(),
        "arrival_and_onward_cancellation": Calibration(),
        "independent_arrival_and_departure": Calibration(),
    }
    total = available = 0
    arrival_levels, departure_levels = Counter(), Counter()
    daily = defaultdict(lambda: [0] + [0.0] * len(metrics))
    rank_groups = 0
    rank_policies = ("scheduled_gap", *metrics)
    rank_outcomes = {policy: [0, 0] for policy in rank_policies}
    with duckdb.connect() as db, lookup(database) as history:
        distribution = lru_cache(maxsize=32_768)(history.distribution)
        cursor = db.execute(
            """
            SELECT arrival_id, next_eva, eva, arrival_kind, arrival_number, hour(planned_arrival),
                isodow(planned_arrival), departure_kind, departure_number,
                hour(planned_departure), isodow(planned_departure), gap_min, missed,
                planned_arrival::DATE
            FROM read_parquet(?)
            ORDER BY arrival_id, next_eva, planned_departure, departure_id
            """,
            [str(path)],
        )
        for _, rows in groupby(rows_from(cursor), key=itemgetter(0, 1)):
            choices = []
            for (
                _,
                _,
                eva,
                arrival_kind,
                arrival_number,
                arrival_hour,
                arrival_weekday,
                departure_kind,
                departure_number,
                departure_hour,
                departure_weekday,
                gap,
                missed,
                day,
            ) in rows:
                total += 1
                incoming = distribution(
                    "arrival",
                    eva,
                    arrival_kind,
                    arrival_number,
                    arrival_hour,
                    arrival_weekday,
                )
                outgoing = distribution(
                    "departure",
                    eva,
                    departure_kind,
                    departure_number,
                    departure_hour,
                    departure_weekday,
                )
                if incoming is None or outgoing is None:
                    continue
                available += 1
                arrival_levels[incoming.level] += 1
                departure_levels[outgoing.level] += 1
                slack = gap - BOARDING_MINUTES
                arrival_hold = arrival_only_hold(incoming, slack)
                onward_runs = 1 - outgoing.cancelled / outgoing.observations
                probabilities = (
                    1 - arrival_hold,
                    1 - arrival_hold * onward_runs,
                    1 - connection_hold(incoming, outgoing, slack),
                )
                day_scores = daily[day]
                day_scores[0] += 1
                for index, (metric, probability) in enumerate(
                    zip(metrics.values(), probabilities), start=1
                ):
                    day_scores[index] += metric.add(probability, missed)
                choices.append((gap, probabilities, missed))
            if len(choices) >= 2:
                rank_groups += 1
                rank_choices(choices, rank_policies, rank_outcomes)
    return {
        "pairs_with_known_label": total,
        "pairs_scored_on_common_coverage": available,
        "coverage": available / total if total else 0,
        "arrival_lookup_levels": dict(sorted(arrival_levels.items())),
        "departure_lookup_levels": dict(sorted(departure_levels.items())),
        "miss_probability": {name: score.result() for name, score in metrics.items()},
        "paired_95pct_brier_improvement_over": paired_brier_intervals(
            [daily[day] for day in sorted(daily)], tuple(metrics)[:-1]
        ),
        "ranking": {
            "groups_with_multiple_scorable_departures_to_same_next_stop": rank_groups,
            "policies": {
                policy: {
                    "top_choice_holds": holds,
                    "top_choice_hold_rate": round(holds / rank_groups, 10),
                    "mean_planned_gap_minutes": round(gaps / rank_groups, 4),
                }
                for policy, (holds, gaps) in rank_outcomes.items()
            }
            if rank_groups
            else {},
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=CACHE)
    parser.add_argument(
        "--history", type=Path, help="Override the SQLite distributions for scoring"
    )
    parser.add_argument("step", choices=("build", "score"))
    args = parser.parse_args()
    source = holdout_source()
    month = source["month"]
    pairs = args.cache / f"pairs-{month}.parquet"
    if args.step == "build":
        raw = args.cache / f"data-{month}.parquet"
        if not valid_file(raw, source):
            raise SystemExit(f"Run ingest.py before building pairs. Invalid file {raw}")
        with tempfile.NamedTemporaryFile(
            dir=args.cache, suffix=".parquet", delete=False
        ) as output:
            partial = Path(output.name)
        try:
            result = build_pairs(raw, partial, month)
            partial.replace(pairs)
        finally:
            partial.unlink(missing_ok=True)
    else:
        result = score_pairs(pairs, args.history or args.cache / "history.sqlite")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
