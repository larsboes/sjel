"""Check manually reviewed newsletter disposal against fresh Gmail thread metadata."""

from .rules import classify


def review_labels(labels, mailbox):
    """Return labels for classification only when the live message is in scope."""
    if mailbox not in {"inbox", "archive"}:
        raise ValueError(f"Unknown review mailbox: {mailbox}")
    if not isinstance(labels, (list, tuple)):
        return None
    current = set(labels)
    if current & {"TRASH", "SPAM", "STARRED", "SENT", "DRAFT"}:
        return None
    if ("INBOX" in current) != (mailbox == "inbox"):
        return None
    # Existing classification rules use INBOX as a scope check.
    return sorted(current | {"INBOX"})


def unchecked_mime(part):
    if not isinstance(part, dict) or not part.get("mime_type"):
        return True
    headers = part.get("headers") or []
    return (
        bool(part.get("filename"))
        or any(
            header["name"].lower() == "content-disposition"
            and header["value"].strip().lower().split(";", 1)[0].strip() == "attachment"
            for header in headers
        )
        or any(unchecked_mime(child) for child in (part.get("parts") or []))
    )


def trash_checks(rows, as_of, *, mailbox="inbox"):
    checked = []
    seen = set()
    for row in rows:
        message = row["email"]
        message_id = message.get("id")
        if not message_id or message_id in seen:
            raise ValueError("Trash candidates require unique message IDs")
        seen.add(message_id)
        reason = block_reason(row, message, as_of, mailbox)
        checked.append({"message_id": message_id, "blocked_reason": reason})
    return {
        "message_ids": [
            row["message_id"] for row in checked if row["blocked_reason"] is None
        ],
        "blocked": [row for row in checked if row["blocked_reason"] is not None],
    }


def block_reason(row, message, as_of, mailbox):
    review = row.get("review", {})
    if review.get("kind") != "newsletter":
        return "no_newsletter_review"
    if review.get("outcome") == "filed":
        if not isinstance(review.get("source"), str) or not review["source"].strip():
            return "missing_filed_source"
    elif review.get("outcome") != "nothing_to_keep":
        return "no_completed_source_review"

    thread = row.get("thread", {})
    current = thread.get("messages", [])
    if thread.get("id") != message.get("thread_id") or [
        m.get("id") for m in current
    ] != [message["id"]]:
        return "thread_changed_or_multiple_messages"
    live = current[0]
    labels = review_labels(live.get("label_ids"), mailbox)
    if labels is None:
        return (
            "protected_or_outside_inbox"
            if mailbox == "inbox"
            else "protected_or_outside_archive"
        )
    if live.get("has_attachment") is not False:
        return "attachment_or_unchecked_metadata"
    action, reason = classify({**message, "labels": labels}, as_of)
    if action == "keep" or reason in {"incomplete_metadata", "check_message_state"}:
        return reason
    if action == "file_then_archive" and review.get("outcome") != "filed":
        return "source_signal_requires_filing"
    return None
