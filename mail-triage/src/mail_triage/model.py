"""Train on reviewed mail and score only the cases the rules leave in review."""

from collections import Counter
from contextlib import closing
import hashlib
import json
from pathlib import Path
import re
from tempfile import NamedTemporaryFile

import numpy as np
from scipy.sparse import csr_matrix, hstack
from scipy.special import expit
from sklearn.feature_extraction.text import HashingVectorizer
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import average_precision_score, balanced_accuracy_score
from sklearn.model_selection import StratifiedGroupKFold

from .examples import DECISIONS, FEATURE_VERSION, connect
from .rules import ACTION_IN_PREVIEW, HELD_SUBJECT, RESOURCE, sender_address


HASH_SIZE = 2**14
VECTORIZER = HashingVectorizer(
    analyzer="char_wb",
    ngram_range=(3, 5),
    n_features=HASH_SIZE,
    norm="l2",
)
WORDS = HashingVectorizer(
    ngram_range=(1, 2),
    n_features=HASH_SIZE,
    norm="l2",
    strip_accents="unicode",
)
VOLATILE = re.compile(r"https?://\S+|[^\s@]+@[^\s@]+|\d+", re.IGNORECASE)
SIGNALS = (
    re.compile(
        r"black.?friday|black.?week|save up to|sale\b|rabatt|angebot|deal\b|discount",
        re.I,
    ),
    re.compile(r"survey|give us feedback|umfrage|how did we do|weiterempfehlen", re.I),
    re.compile(r"newsletter|roundup|digest|wochenrückblick|monthly|weekly", re.I),
    re.compile(r"bootcamp|hackathon|invited|einladung|register|anmelden|rsvp", re.I),
)
CATEGORIES = (
    "CATEGORY_PROMOTIONS",
    "CATEGORY_UPDATES",
    "CATEGORY_SOCIAL",
    "CATEGORY_PERSONAL",
)
FEATURE_COUNT = 2 * HASH_SIZE + len(SIGNALS) + len(CATEGORIES) + 3


def features(message):
    subject = message.get("subject", "")[:300]
    snippet = message.get("snippet", "")[:350]
    return VOLATILE.sub(" ", f"{subject} {subject} {snippet}")


def vectorize(messages):
    if not messages:
        return csr_matrix((0, FEATURE_COUNT))
    documents = [features(message) for message in messages]
    signals = []
    for message, text in zip(messages, documents, strict=True):
        labels = set(message.get("labels", []))
        subject = message.get("subject", "")
        signals.append(
            [
                *(float(bool(pattern.search(text))) for pattern in SIGNALS),
                *(float(category in labels) for category in CATEGORIES),
                float(
                    bool(HELD_SUBJECT.search(subject) or ACTION_IN_PREVIEW.search(text))
                ),
                float(bool(RESOURCE.search(text))),
                float(
                    bool(message.get("has_attachment") or message.get("attachments"))
                ),
            ]
        )
    return hstack(
        (
            VECTORIZER.transform(documents),
            WORDS.transform(documents),
            csr_matrix(signals) * 0.4,
        ),
        format="csr",
    )


def sender_group(message):
    domain = sender_address(message["from_"]).rpartition("@")[2]
    if not domain:
        raise ValueError("Every reviewed example needs a sender address")
    base_domain = ".".join(domain.split(".")[-2:])
    return hashlib.sha256(base_domain.encode()).hexdigest()


def record(state, messages):
    rows = []
    seen = set()
    for message in messages:
        thread_id = message.get("thread_id")
        decision = message.get("decision")
        if not thread_id or thread_id in seen or decision not in DECISIONS:
            raise ValueError(
                "Reviewed examples need unique thread IDs and valid decisions"
            )
        seen.add(thread_id)
        group = sender_group(message)
        vector = vectorize([message])
        rows.append(
            (
                thread_id,
                group,
                decision,
                json.dumps(vector.indices.tolist()),
                json.dumps(vector.data.tolist()),
            )
        )

    with closing(connect(state)) as db, db:
        db.execute("BEGIN IMMEDIATE")
        frozen = {row[0] for row in db.execute("SELECT thread_id FROM holdout")}
        if seen & frozen:
            raise ValueError("Frozen holdout threads cannot be recorded for training")
        db.executemany(
            "INSERT INTO examples VALUES (?, ?, ?, ?, ?) "
            "ON CONFLICT(thread_id) DO UPDATE SET sender_group=excluded.sender_group, "
            "decision=excluded.decision, indices=excluded.indices, weights=excluded.weights",
            rows,
        )
    return {"recorded": len(rows)}


def example_matrix(rows):
    indices, weights, offsets = [], [], [0]
    for _, _, columns, values in rows:
        indices.extend(json.loads(columns))
        weights.extend(json.loads(values))
        offsets.append(len(indices))
    return csr_matrix((weights, indices, offsets), shape=(len(rows), FEATURE_COUNT))


def estimator(matrix, labels, groups):
    group_sizes = Counter(groups)
    weights = np.array([1 / group_sizes[group] ** 0.5 for group in groups])
    weights *= len(weights) / weights.sum()
    return LogisticRegression(C=5, class_weight="balanced", max_iter=1000).fit(
        matrix,
        labels,
        sample_weight=weights,
    )


def fit_source(matrix, decisions, groups):
    reviewed = decisions != "review"
    labels = decisions[reviewed] == "file_then_archive"
    if len(set(labels)) < 2:
        return None
    return estimator(matrix[reviewed], labels, groups[reviewed])


def evaluate(matrix, labels, groups, decisions):
    fold_count = min(4, *(len(set(groups[labels == label])) for label in (0, 1)))
    if fold_count < 2:
        raise ValueError("Each outcome needs examples from at least two sender domains")
    splitter = StratifiedGroupKFold(n_splits=fold_count, shuffle=True, random_state=11)
    scores = np.empty(len(labels))
    guarded_scores = np.empty(len(labels))
    for train, test in splitter.split(matrix, labels, groups):
        if len(set(labels[train])) < 2:
            raise ValueError(
                "A sender-held-out fold lacked one outcome. Add more diverse examples."
            )
        model = estimator(matrix[train], labels[train], groups[train])
        scores[test] = model.decision_function(matrix[test])
        source_model = fit_source(matrix[train], decisions[train], groups[train])
        source_risk = (
            0
            if source_model is None
            else source_model.predict_proba(matrix[test])[:, 1]
        )
        guarded_scores[test] = expit(scores[test]) * (1 - source_risk)

    top = np.argsort(-scores, kind="stable")[: min(10, len(scores))]

    def top_outcomes(ranking):
        selected = decisions[np.argsort(-ranking, kind="stable")[:15]]
        return {
            outcome: int(np.sum(selected == outcome)) for outcome in sorted(DECISIONS)
        }

    return {
        "folds": fold_count,
        "archive_base_rate": round(float(labels.mean()), 3),
        "average_precision": round(float(average_precision_score(labels, scores)), 3),
        "balanced_accuracy_at_zero": round(
            float(balanced_accuracy_score(labels, scores >= 0)), 3
        ),
        "archive_examples_in_top_10": int(labels[top].sum()),
        "top_count": len(top),
        "source_validation": {
            "baseline_top15": top_outcomes(scores),
            "guarded_top15": top_outcomes(guarded_scores),
            "guarded_archive_average_precision": round(
                float(average_precision_score(labels, guarded_scores)), 3
            ),
        },
    }


def train(state):
    with closing(connect(state)) as db:
        rows = db.execute(
            "SELECT sender_group, decision, indices, weights FROM examples ORDER BY thread_id"
        ).fetchall()
    if not rows:
        raise ValueError("Record reviewed examples before training")
    matrix = example_matrix(rows)
    groups = np.array([row[0] for row in rows])
    decisions = np.array([row[1] for row in rows])
    labels = (decisions == "archive").astype(int)
    report = evaluate(matrix, labels, groups, decisions)
    model = estimator(matrix, labels, groups)
    source = fit_source(matrix, decisions, groups)
    source_parameters = (
        {}
        if source is None
        else {
            "source_weights": source.coef_[0],
            "source_intercept": source.intercept_[0],
        }
    )
    with NamedTemporaryFile(dir=state, suffix=".npz", delete=False) as stage:
        np.savez_compressed(
            stage,
            weights=model.coef_[0],
            intercept=model.intercept_[0],
            version=FEATURE_VERSION,
            **source_parameters,
        )
    Path(stage.name).replace(state / "model.npz")
    return {
        "examples": len(rows),
        "sender_domains": len(set(groups)),
        "source_model_trained": source is not None,
        **report,
    }


def archive_scores(state, messages):
    if not messages:
        return []
    with np.load(state / "model.npz", allow_pickle=False) as saved:
        weights = saved["weights"]
        if saved["version"].item() != FEATURE_VERSION or weights.shape != (
            FEATURE_COUNT,
        ):
            raise ValueError("Model feature version is unsupported. Retrain the model.")
        matrix = vectorize(messages)
        return expit(matrix @ weights + saved["intercept"]).tolist()


def source_scores(state, messages):
    if not messages:
        return None
    with np.load(state / "model.npz", allow_pickle=False) as saved:
        if "source_weights" not in saved:
            return None
        weights = saved["source_weights"]
        if saved["version"].item() != FEATURE_VERSION or weights.shape != (
            FEATURE_COUNT,
        ):
            raise ValueError(
                "Source model feature version is unsupported. Retrain the model."
            )
        return expit(vectorize(messages) @ weights + saved["source_intercept"]).tolist()
