"""Summarize repeated sender and subject pairs for manual review."""

from collections import Counter, defaultdict
from datetime import UTC, datetime
import unicodedata

from .rules import sender_address


def preview_groups(messages, proposals, rankable_ids, findings):
    groups = defaultdict(list)
    seen = {}
    for message, proposal in zip(messages, proposals, strict=True):
        message_id = proposal["message_id"]
        if message_id in seen:
            if seen[message_id] != message:
                raise ValueError(
                    "Group preview received conflicting summaries for " + message_id
                )
            continue
        sender = sender_address(message.get("from_") or "")
        subject = " ".join(
            unicodedata.normalize("NFKC", message.get("subject") or "")
            .casefold()
            .split()
        )
        if "@" in sender and subject and message_id:
            groups[sender, subject].append((message, proposal))
        if message_id:
            seen[message_id] = message

    result = []
    for (sender, subject), members in groups.items():
        if len(members) < 2:
            continue
        exceptions = []
        candidates = []
        for message, row in members:
            message_id = row["message_id"]
            signals = findings.get(message_id)
            if (
                row["action"] == "archive" or message_id in rankable_ids
            ) and findings.get(message_id, []) == []:
                candidates.append((message, row))
                continue
            exceptions.append(
                {
                    "message_id": message_id,
                    "action": row["action"],
                    "reason": row["reason"],
                    **({"body_findings": signals} if message_id in findings else {}),
                }
            )
        scores = [
            row["archive_rank_score"]
            for _, row in candidates
            if "archive_rank_score" in row
        ]
        # Review the least archival-looking candidate and the newest one when they differ.
        representatives = []
        if candidates:

            def by_date(pair):
                received = datetime.fromisoformat(pair[0]["email_ts"])
                if received.tzinfo is None:
                    received = received.replace(tzinfo=UTC)
                return received, pair[1]["message_id"]

            lowest = min(
                candidates,
                key=lambda pair: (pair[1].get("archive_rank_score", -1), by_date(pair)),
            )
            newest = max(candidates, key=by_date)
            representatives = list(
                dict.fromkeys(pair[1]["message_id"] for pair in (lowest, newest))
            )
        result.append(
            {
                "sender": sender,
                "normalized_subject": subject,
                "count": len(members),
                "actions": dict(Counter(row["action"] for _, row in members)),
                "message_ids": [row["message_id"] for _, row in members],
                "representative_ids": representatives,
                "exceptions": exceptions,
                "lowest_rank_score": min(scores) if scores else None,
            }
        )
    return sorted(
        result,
        key=lambda row: (
            -row["count"],
            -(row["lowest_rank_score"] or 0),
            row["sender"],
            row["normalized_subject"],
        ),
    )
