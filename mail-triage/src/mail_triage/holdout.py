"""Keep an evaluation set separate from training and compare review queues."""

from collections import Counter
from contextlib import closing
from datetime import date
import json

from .body_review import SIGNALS
from .examples import DECISIONS, connect


def freeze_holdout(state, rows, as_of):
    saved = []
    thread_ids = set()
    for row in rows:
        email = row["email"]
        thread_id = email["thread_id"]
        findings = row["findings"]
        decision = row["decision"]
        if not thread_id or thread_id in thread_ids or decision not in DECISIONS:
            raise ValueError("Holdout requires unique threads and reviewed decisions")
        if findings is not None and (
            not isinstance(findings, list)
            or any(item not in SIGNALS for item in findings)
        ):
            raise ValueError("Holdout body findings must come from check-bodies")
        thread_ids.add(thread_id)
        # Keep the same inputs as the summary model and rules. No MIME bodies or links.
        summary = {
            key: email[key]
            for key in (
                "id",
                "thread_id",
                "from_",
                "subject",
                "snippet",
                "labels",
                "has_attachment",
                "email_ts",
            )
            if key in email
        }
        saved.append(
            (
                thread_id,
                json.dumps(summary),
                json.dumps(findings),
                decision,
                as_of.isoformat(),
            )
        )
    if not saved:
        raise ValueError("Holdout needs at least one reviewed thread")
    with closing(connect(state)) as db, db:
        db.execute("BEGIN IMMEDIATE")
        if db.execute("SELECT 1 FROM holdout LIMIT 1").fetchone():
            raise ValueError("A frozen holdout already exists")
        trained = {row[0] for row in db.execute("SELECT thread_id FROM examples")}
        if thread_ids & trained:
            raise ValueError("Holdout overlaps with training threads")
        db.executemany("INSERT INTO holdout VALUES (?, ?, ?, ?, ?)", saved)
    return {"frozen_threads": len(saved)}


def heldout(state):
    with closing(connect(state)) as db:
        rows = db.execute(
            "SELECT email, findings, decision, as_of FROM holdout ORDER BY rowid"
        ).fetchall()
    if not rows:
        raise ValueError("No frozen holdout exists")
    emails, findings, decisions, dates = zip(*rows, strict=True)
    return (
        [json.loads(email) for email in emails],
        [json.loads(value) for value in findings],
        decisions,
        date.fromisoformat(dates[0]),
    )


def prioritize(order, findings):
    return [message_id for message_id in order if findings.get(message_id) == []]


def evaluate_batch(payload, limit, queue):
    snapshot = payload["preview"]
    if not snapshot["model_loaded"]:
        raise ValueError("Batch evaluation requires a preview scored by a model")
    order = snapshot["review_order"]
    if queue == "raw":
        proposals = snapshot["proposals"]
        if any("raw_archive_score" not in row for row in proposals):
            raise ValueError("Raw batch evaluation requires preview --show-raw-scores")
        order = [
            row["message_id"]
            for row in sorted(proposals, key=lambda row: -row["raw_archive_score"])
        ]
    elif queue == "source-guarded":
        if "source_guarded_review_order" not in snapshot:
            raise ValueError(
                "Source-guarded evaluation requires a preview with source model scores"
            )
        order = snapshot["source_guarded_review_order"]
    order = list(dict.fromkeys(order))

    decisions = {}
    findings = {}
    source_clear = {}
    for row in payload["reviewed"]:
        message_id = row["message_id"]
        if (
            not message_id
            or message_id in decisions
            or row["decision"] not in DECISIONS
        ):
            raise ValueError(
                "Batch evaluation requires unique message IDs and reviewed decisions"
            )
        decisions[message_id] = row["decision"]
        findings[message_id] = row.get("findings")
        if "source_review_needed" in row:
            source_clear[message_id] = row["source_review_needed"] is False
    missing = [
        message_id for message_id in order[:limit] if message_id not in decisions
    ]
    if missing:
        raise ValueError(
            "Review the selected message IDs before evaluation: " + ", ".join(missing)
        )
    return {
        "queue": queue,
        **compare_queues(
            order,
            findings,
            decisions,
            limit,
            source_clear if source_clear else None,
        ),
    }


def compare_queues(order, body_findings, decisions, limit, source_clear=None):
    if limit < 1:
        raise ValueError("Review limit must be positive")

    def counts(queue):
        selected = queue[:limit]
        outcomes = Counter(decisions[message_id] for message_id in selected)
        return {
            "selected": len(selected),
            "direct_cleanup": outcomes["archive"],
            "missed_followups": outcomes["keep"],
            "missed_sources": outcomes["file_then_archive"],
            "other_review_needed": outcomes["review"],
        }

    first = order[:limit]
    blocked = {
        message_id: body_findings.get(message_id)
        for message_id in first
        if body_findings.get(message_id) != []
    }
    result = {
        "requested": limit,
        "summary_only": counts(order),
        "after_body_check": counts(prioritize(first, body_findings)),
        "referred_by_body_check": len(blocked),
        "body_referrals": [
            {
                "message_id": message_id,
                "findings": findings,
                "reviewed_decision": decisions[message_id],
            }
            for message_id, findings in blocked.items()
        ],
    }
    if source_clear is not None:
        result["after_content_check"] = counts(
            [
                message_id
                for message_id in prioritize(first, body_findings)
                if source_clear.get(message_id) is True
            ]
        )
    return result
