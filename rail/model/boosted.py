"""Fit and evaluate a boosted delay distribution on the fixed chronological split."""

import argparse
from collections import Counter
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import sys
import tempfile

import duckdb
import lightgbm as lgb
import numpy as np

from ingest import HERE

sys.path.insert(0, str(HERE.parent))
from connection_risk import CACHE, FEATURES, HISTORY_PATH, Distribution, lookup


KEYS = ("event", *FEATURES)
KEY_SQL = ", ".join(KEYS)
CATEGORIES = ("event", "eva", "kind", "train", "weekday")
NUMERICAL = ("hour",)
CONTEXTS = (
    ("event", "eva", "kind", "number", "hour"),
    ("event", "eva", "kind", "hour", "weekday"),
    ("event", "eva", "kind"),
    ("event", "kind"),
)
CONTEXT_COLUMNS = ("n", "cancelled_rate", "delay_mean", "on_time_rate", "late_rate")
TRAIN_SAMPLE_EVERY = 24
SCORE_SAMPLE_EVERY = 100
SEED = 173
BOOST_ROUNDS = 120
THREADS = 4
HISTORICAL_WEIGHT = 0.50
LONG_DISTANCE = frozenset("ICE IC EC ECE EN NJ RJ RJX TGV FLX".split())
BINS = 10
MASS = 1_000_000

# Each class preserves the threshold at five minutes. The tails retain their
# probability mass at a representative minute. Cancellation is a distinct class.
UPPER_BOUNDS = np.array(
    [-4, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 10, 14, 20, 29, 44, 69, 99]
)
REPRESENTATIVES = (
    -4,
    -3,
    -2,
    -1,
    0,
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    9,
    12,
    17,
    25,
    36,
    55,
    85,
    120,
)
CANCELLED = len(REPRESENTATIVES)


def fixed_months():
    """Learn on the latest training month using context from the previous month."""
    files = json.loads((HERE / "sources.json").read_text())["files"]
    august, september = sorted(
        file["month"] for file in files if file["split"] == "train"
    )
    (october,) = (file["month"] for file in files if file["split"] == "holdout")
    if not august < september < october:
        raise ValueError("Expected three chronological months")
    return august, september, october


def prepare_context(db, cache, history_month):
    # Skip the final day because the processed release can incorporate adjacent
    # snapshots, and the cancellation announcement time is unavailable here.
    for index, context in enumerate(CONTEXTS):
        columns = ", ".join(context)
        db.execute(
            f"""
            CREATE TEMP TABLE context_{index} AS
            SELECT {columns}, count(*) AS n,
                avg(cancelled::DOUBLE) AS cancelled_rate,
                avg(greatest(-5, least(60, delay))) FILTER (WHERE NOT cancelled) AS delay_mean,
                avg((delay <= 0)::DOUBLE) AS on_time_rate,
                avg((delay > 5)::DOUBLE) AS late_rate
            FROM read_parquet(?)
            WHERE strftime(planned, '%Y-%m') = ?
              AND planned < date_trunc('month', planned) + INTERVAL 1 MONTH - INTERVAL 1 DAY
              AND (cancelled OR planned + delay * INTERVAL 1 MINUTE
                  < date_trunc('month', planned) + INTERVAL 1 MONTH)
            GROUP BY {columns}
            """,
            [str(cache / "events-train.parquet"), history_month],
        )


def feature_query(source, extra_columns=""):
    columns = [f"target.{key}" for key in KEYS] + [
        "target.kind || ':' || target.number AS train",
    ]
    joins = []
    for index, context in enumerate(CONTEXTS):
        alias = f"context_{index}"
        keys = " AND ".join(f"{alias}.{key} = target.{key}" for key in context)
        columns.extend(
            f"{alias}.{column} AS {column}_{index}" for column in CONTEXT_COLUMNS
        )
        joins.append(f"LEFT JOIN {alias} ON {keys}")
    selected = ", ".join(columns)
    return f"SELECT {selected}{extra_columns} FROM {source} AS target {' '.join(joins)}"


def feature_matrix(columns, encoders):
    features = []
    for category in CATEGORIES:
        observed = columns[category]
        known = encoders[category]
        indices = np.searchsorted(known, observed)
        matches = (indices < len(known)) & (
            known[np.minimum(indices, len(known) - 1)] == observed
        )
        features.append(np.where(matches, indices, -1))
    numeric = list(NUMERICAL)
    numeric.extend(
        f"{column}_{index}"
        for index in range(len(CONTEXTS))
        for column in CONTEXT_COLUMNS
    )
    features.extend(
        np.ma.asarray(columns[column], dtype=np.float64).filled(np.nan)
        for column in numeric
    )
    return np.column_stack(features).astype(np.float32)


def fit(db, cache, history_month, target_month):
    prepare_context(db, cache, history_month)
    db.execute(
        f"""
        CREATE TEMP TABLE targets AS
        SELECT {KEY_SQL}, delay, cancelled, id
        FROM read_parquet(?)
        WHERE strftime(planned, '%Y-%m') = ?
          AND md5_number_lower(id || event) % {TRAIN_SAMPLE_EVERY} = 0
        """,
        [str(cache / "events-train.parquet"), target_month],
    )
    columns = db.execute(
        feature_query("targets", ", target.delay, target.cancelled")
        + " ORDER BY target.id, target.event"
    ).fetchnumpy()
    encoders = {category: np.unique(columns[category]) for category in CATEGORIES}
    classes = np.searchsorted(
        UPPER_BOUNDS, np.ma.filled(columns["delay"], 0), side="left"
    )
    classes[columns["cancelled"]] = CANCELLED
    dataset = lgb.Dataset(
        feature_matrix(columns, encoders),
        label=classes,
        categorical_feature=list(range(len(CATEGORIES))),
    )
    booster = lgb.train(
        {
            "objective": "multiclass",
            "num_class": CANCELLED + 1,
            "learning_rate": 0.07,
            "num_leaves": 31,
            "min_data_in_leaf": 100,
            "num_threads": THREADS,
            "force_col_wise": True,
            "deterministic": True,
            "seed": SEED,
            "verbosity": -1,
        },
        dataset,
        num_boost_round=BOOST_ROUNDS,
    )
    booster.save_model(str(cache / "boosted-model.txt"))
    (cache / "boosted-encoders.json").write_text(
        json.dumps({category: values.tolist() for category, values in encoders.items()})
    )
    print(
        json.dumps(
            {
                "history_month": history_month,
                "target_month": target_month,
                "train_events": len(classes),
                "boost_rounds": booster.current_iteration(),
            }
        )
    )


def blended(history, probabilities):
    """Mix the two full distributions before taking quantiles or transfer risk."""
    observations = history.observations
    histogram = Counter(
        {
            delay: round(count / observations * HISTORICAL_WEIGHT * MASS)
            for delay, count in history.bins
        }
    )
    for delay, probability in zip(REPRESENTATIVES, probabilities[:-1], strict=True):
        histogram[delay] += round(probability * (1 - HISTORICAL_WEIGHT) * MASS)
    cancelled = round(
        (
            history.cancelled / observations * HISTORICAL_WEIGHT
            + probabilities[CANCELLED] * (1 - HISTORICAL_WEIGHT)
        )
        * MASS
    )
    return Distribution(
        tuple(sorted((delay, mass) for delay, mass in histogram.items() if mass)),
        cancelled,
    )


def summaries(distribution):
    running = 0
    non_cancelled = distribution.observations - distribution.cancelled
    if not non_cancelled:
        return None
    for delay, count in distribution.bins:
        running += count
        if running * 2 >= non_cancelled:
            median = delay
            break
    late = sum(count for delay, count in distribution.bins if delay > 5)
    return median, late / non_cancelled


class Scores:
    def __init__(self):
        # Counts, probability sum and observed late outcomes in each interval.
        self.calibration = [[0, 0.0, 0] for _ in range(BINS)]
        self.abs_error = 0
        self.squared_error = 0.0

    def add(self, predicted, actual):
        median, probability = predicted
        index = min(int(probability * BINS), BINS - 1)
        for delay, count in actual:
            late = delay > 5
            self.abs_error += abs(delay - median) * count
            self.squared_error += (probability - late) ** 2 * count
            self.calibration[index][0] += count
            self.calibration[index][1] += probability * count
            self.calibration[index][2] += late * count

    def result(self):
        observations = sum(count for count, _, _ in self.calibration)
        if not observations:
            raise ValueError("No common conditional delay predictions to score")
        return {
            "events": observations,
            "mae_minutes": self.abs_error / observations,
            "brier": self.squared_error / observations,
            "ece": sum(
                abs(predicted - observed) for _, predicted, observed in self.calibration
            )
            / observations,
            "bins": [
                {
                    "min_probability": index / BINS,
                    "max_probability": (index + 1) / BINS,
                    "count": n,
                    "mean_predicted": predicted / n if n else None,
                    "mean_observed": observed / n if n else None,
                }
                for index, (n, predicted, observed) in enumerate(self.calibration)
            ],
        }


def prediction_rows(db, cache, source, extra_columns=""):
    booster = lgb.Booster(model_file=str(cache / "boosted-model.txt"))
    encoders = {
        category: np.asarray(values)
        for category, values in json.loads(
            (cache / "boosted-encoders.json").read_text()
        ).items()
    }
    # Partition by EVA without rescanning the event data. Low peak memory also
    # bounds LightGBM's multiclass prediction matrix during full lookup export.
    for shard in range(32):
        columns = db.execute(
            feature_query(source, extra_columns)
            + f" WHERE target.eva % 32 = {shard} ORDER BY "
            + ", ".join(f"target.{key}" for key in KEYS)
        ).fetchnumpy()
        if not len(columns["eva"]):
            continue
        matrix = feature_matrix(columns, encoders)
        predictions = booster.predict(matrix, num_threads=THREADS)
        for index, probability in enumerate(predictions):
            key = tuple(
                columns[column][index].item()
                if column in ("eva", "hour", "weekday")
                else columns[column][index]
                for column in KEYS
            )
            yield key, probability, columns, index


def score(db, cache, history_path, holdout_month):
    db.execute(
        f"""
        CREATE TEMP TABLE holdout AS
        SELECT {KEY_SQL}, list([delay, n] ORDER BY delay) AS outcomes
        FROM (
            SELECT {KEY_SQL}, delay, count(*) AS n
            FROM read_parquet(?)
            WHERE strftime(planned, '%Y-%m') = ? AND NOT cancelled
              AND md5_number_lower(concat_ws('|', {KEY_SQL})) % {SCORE_SAMPLE_EVERY} = 0
            GROUP BY {KEY_SQL}, delay
        )
        GROUP BY {KEY_SQL}
        """,
        [str(cache / "events-holdout.parquet"), holdout_month],
    )
    prepare_eligible_keys(db, cache, "holdout")
    membership = " AND ".join(f"candidate.{key} = actual.{key}" for key in KEYS)
    db.execute(
        f"""
        CREATE TEMP TABLE scored_targets AS
        SELECT actual.*, candidate.event IS NOT NULL AS trained_key
        FROM holdout AS actual LEFT JOIN eligible AS candidate ON {membership}
        """
    )
    baseline, model = Scores(), Scores()
    groups = {
        name: (Scores(), Scores())
        for name in ("arrival", "departure", "long_distance", "regional")
    }
    total = predicted = model_events = 0
    with lookup(history_path) as history:
        for key, probability, columns, index in prediction_rows(
            db, cache, "scored_targets", ", target.outcomes, target.trained_key"
        ):
            actual = [(int(delay), int(n)) for delay, n in columns["outcomes"][index]]
            count = sum(n for _, n in actual)
            total += count
            distribution = history.distribution(*key)
            historical = summaries(distribution) if distribution else None
            if historical is None:
                continue
            predicted += count
            candidate = historical
            if columns["trained_key"][index]:
                model_events += count
                candidate = summaries(blended(distribution, probability))
            baseline.add(historical, actual)
            model.add(candidate, actual)
            mode = "long_distance" if key[2] in LONG_DISTANCE else "regional"
            for name in (key[0], mode):
                group_baseline, group_model = groups[name]
                group_baseline.add(historical, actual)
                group_model.add(candidate, actual)
    return {
        "holdout_month": holdout_month,
        "sample_fraction_of_feature_keys": 1 / SCORE_SAMPLE_EVERY,
        "eligible_uncancelled_events": total,
        "scored_events": predicted,
        "scored_with_boosted_blend": model_events,
        "empirical_baseline": baseline.result(),
        "boosted_blend": model.result(),
        "slices": {
            name: {
                "empirical_baseline": empirical.result(),
                "boosted_blend": candidate.result(),
            }
            for name, (empirical, candidate) in groups.items()
        },
    }


def prepare_eligible_keys(db, cache, requested=None):
    restriction = ""
    if requested:
        match = " AND ".join(f"requested.{key} = training.{key}" for key in KEYS)
        restriction = (
            f"AND EXISTS (SELECT 1 FROM {requested} AS requested WHERE {match})"
        )
    db.execute(
        f"""
        CREATE TEMP TABLE eligible AS
        SELECT DISTINCT {KEY_SQL}
        FROM read_parquet(?) AS training
        WHERE training.number != '' {restriction}
        """,
        [str(cache / "events-train.parquet")],
    )


def prepare_pair_keys(db, path):
    db.execute(
        """
        CREATE TEMP TABLE pair_keys AS
        SELECT 'arrival' AS event, eva, arrival_kind AS kind, arrival_number AS number,
            hour(planned_arrival) AS hour, isodow(planned_arrival) AS weekday
        FROM read_parquet(?)
        UNION
        SELECT 'departure', eva, departure_kind, departure_number,
            hour(planned_departure), isodow(planned_departure)
        FROM read_parquet(?)
        """,
        [str(path), str(path)],
    )


def export(db, cache, history_path, pairs=None):
    """Materialize scores for train-observed keys. Unknown keys use history."""
    output = cache / (
        "boosted-history.sqlite" if pairs is None else "boosted-pairs.sqlite"
    )
    if pairs is not None:
        prepare_pair_keys(db, pairs)
    prepare_eligible_keys(db, cache, "pair_keys" if pairs is not None else None)
    with tempfile.NamedTemporaryFile(
        dir=cache, prefix="boosted-", suffix=".part", delete=False
    ) as file:
        partial = Path(file.name)
    n = 0
    try:
        with (
            lookup(history_path) as history,
            closing(sqlite3.connect(partial)) as target,
            target,
        ):
            history.db.backup(target)
            batch = []
            for key, probability, _, _ in prediction_rows(db, cache, "eligible"):
                distribution = history.distribution(*key)
                if distribution is None:
                    continue
                candidate = blended(distribution, probability)
                batch.append(
                    (
                        *key,
                        json.dumps(candidate.bins, separators=(",", ":")),
                        candidate.cancelled,
                    )
                )
                if len(batch) >= 8192:
                    write_batch(target, batch)
                    n += len(batch)
                    batch.clear()
            write_batch(target, batch)
            n += len(batch)
        partial.replace(output)
    finally:
        partial.unlink(missing_ok=True)
    print(json.dumps({"distribution_keys_exported": n, "bytes": output.stat().st_size}))


def write_batch(target, batch):
    target.executemany(
        """
        INSERT OR REPLACE INTO distributions
        (level, event, eva, kind, number, hour, weekday, bins, cancelled)
        VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
        batch,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("step", choices=("fit", "score", "export"))
    parser.add_argument("--cache", type=Path, default=CACHE)
    parser.add_argument("--history", type=Path)
    parser.add_argument(
        "--pairs",
        type=Path,
        help="Export an evaluation-only lookup for this pair cohort",
    )
    args = parser.parse_args()
    if args.pairs is not None and args.step != "export":
        parser.error("--pairs is available only for export")
    history_path = args.history or args.cache / HISTORY_PATH.name
    older, recent, holdout = fixed_months()
    with duckdb.connect(
        config={
            "threads": THREADS,
            "memory_limit": "2GB",
            "temp_directory": str(args.cache / f"boosted-{args.step}-spill"),
        }
    ) as db:
        db.execute("SET preserve_insertion_order = false")
        if args.step == "fit":
            fit(db, args.cache, older, recent)
            return
        prepare_context(db, args.cache, recent)
        if args.step == "score":
            print(json.dumps(score(db, args.cache, history_path, holdout), indent=2))
        else:
            export(db, args.cache, history_path, args.pairs)


if __name__ == "__main__":
    main()
