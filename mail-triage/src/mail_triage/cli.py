"""Command-line interface for recording, training, and previewing mail."""

import argparse
from collections import Counter
from datetime import date
import json
from pathlib import Path
import re
import sys

from .body_review import check_bodies
from . import gmail, review_queue, rules
from .groups import preview_groups
from .holdout import compare_queues, evaluate_batch, freeze_holdout, heldout, prioritize
from .rules import (
    ACCOUNT_ACCESS_SUBJECT,
    classify,
    load_sender_rules,
    sender_address,
)
from .sources import extract_sources
from .trash import review_labels, trash_checks, unchecked_mime


DEFAULT_STATE = (
    Path.home() / "Library" / "Application Support" / "Vault Mail Triage" / "model-data"
)
EVIDENCE_SUBJECT = re.compile(
    r"\b(?:invoices?|receipts?|payment confirmations?|purchase confirmations?|"
    r"rechnung(?:en)?|quittung(?:en)?|zahlungsbeleg\w*|"
    r"booking confirmations?|buchungsbestätigung(?:en)?|"
    r"refunds?|rückerstattung\w*|rückzahlung\w*|fahrgastrechte)\b",
    re.I,
)


def read_messages():
    payload = json.load(sys.stdin)
    return payload["emails"] if isinstance(payload, dict) else payload


def scan_review(state, emails, threads, as_of, library=None, *, mailbox="inbox"):
    """Build a review queue from search summaries and live Gmail MIME threads."""
    by_thread = {thread["id"]: thread["messages"] for thread in threads}
    if len(by_thread) != len(threads) or len({email["id"] for email in emails}) != len(
        emails
    ):
        raise ValueError("Review scans require unique thread records and message IDs")
    summaries, live_messages, blocked = [], [], {}
    for email in emails:
        message_id = email["id"]
        messages = by_thread.get(email["thread_id"], [])
        live = (
            messages[0]
            if len(messages) == 1 and messages[0]["id"] == message_id
            else {}
        )
        labels = review_labels(live.get("label_ids"), mailbox)
        summaries.append(
            {**email, "labels": labels if labels is not None else email["labels"]}
        )
        if not live:
            blocked[message_id] = "missing_or_multiple_messages"
        elif labels is None:
            blocked[message_id] = (
                "protected_or_outside_inbox"
                if mailbox == "inbox"
                else "protected_or_outside_archive"
            )
        elif unchecked_mime(live.get("payload")):
            blocked[message_id] = "attachment_or_unchecked_metadata"
        else:
            live_messages.append(live)

    bodies = check_bodies(live_messages)
    sources = extract_sources(live_messages, library)
    ranked = preview(
        state,
        summaries,
        as_of,
        body_findings=bodies,
        source_findings=sources,
        group=True,
    )
    rank = ranked.get("source_guarded_review_order", ranked["review_order"])
    body_by_id = {row["message_id"]: row["findings"] for row in bodies}
    source_by_id = {row["message_id"]: row for row in sources}
    queues = {"cleanup_review": [], "individual_review": []}
    for row in ranked["proposals"]:
        message_id = row["message_id"]
        findings = body_by_id.get(message_id)
        source = source_by_id.get(message_id)
        reason = blocked.get(message_id)
        if reason is None:
            if row["action"] in {"keep", "file_then_archive"} or (
                row["action"] == "review"
                and row["reason"]
                not in {"no_known_template", "older_promotion_needs_content_check"}
            ):
                reason = row["reason"]
            elif findings != []:
                reason = "body_unavailable" if findings is None else "body_signals"
            elif source is None or source["source_review_needed"]:
                reason = "source_review"
        if reason is None:
            queues["cleanup_review"].append(message_id)
        else:
            queues["individual_review"].append(
                {
                    "message_id": message_id,
                    "reason": reason,
                    "body_findings": findings,
                    "sources": source,
                }
            )
    order = {message_id: i for i, message_id in enumerate(rank)}
    queues["cleanup_review"].sort(key=lambda message_id: order.get(message_id, -1))
    sender_by_id = {
        email["id"]: sender_address(email.get("from_", "")) for email in summaries
    }
    by_sender = {}
    for message_id in queues["cleanup_review"]:
        by_sender.setdefault(sender_by_id[message_id], []).append(message_id)
    return {
        **ranked,
        **queues,
        "cleanup_groups": [
            {"sender": sender, "message_ids": ids} for sender, ids in by_sender.items()
        ],
    }


def preview(
    state,
    messages,
    as_of,
    *,
    show_raw_scores=False,
    body_findings=None,
    source_findings=None,
    group=False,
):
    decisions = [classify(message, as_of) for message in messages]
    held_threads = {
        message.get("thread_id")
        for message, (action, _) in zip(messages, decisions, strict=True)
        if message.get("thread_id") and action != "archive"
    }
    rows = []
    for message, (action, reason) in zip(messages, decisions, strict=True):
        if action == "archive" and message.get("thread_id") in held_threads:
            action, reason = "review", "other_message_in_thread_needs_review"
        rows.append(
            dict(
                message_id=message.get("id"),
                thread_id=message.get("thread_id"),
                action=action,
                reason=reason,
            )
        )
    # Only text that passed the protection checks and still needs content review is ranked.
    protected_threads = {
        row["thread_id"]
        for row in rows
        if row["action"] in {"keep", "file_then_archive"}
    }
    candidates = [
        (row, message)
        for row, message in zip(rows, messages, strict=True)
        if row["reason"] in {"older_promotion_needs_content_check", "no_known_template"}
        and row["thread_id"] not in protected_threads
    ]
    model_loaded = (state / "model.npz").is_file()
    if model_loaded:
        from . import model

        ranked_messages = [message for _, message in candidates]
        scores = model.archive_scores(state, ranked_messages)
        for (row, _), score in zip(candidates, scores, strict=True):
            row["archive_rank_score"] = round(score, 6)
        risks = model.source_scores(state, ranked_messages)
        if risks is not None:
            for (row, _), score, risk in zip(candidates, scores, risks, strict=True):
                row["source_risk_score"] = round(risk, 6)
                row["source_adjusted_rank_score"] = round(score * (1 - risk), 6)
        if show_raw_scores:
            for row, score in zip(
                rows, model.archive_scores(state, messages), strict=True
            ):
                row["raw_archive_score"] = round(score, 6)
    ranked = sorted(
        (row for row in rows if "archive_rank_score" in row),
        key=lambda row: -row["archive_rank_score"],
    )
    result = {
        "counts": dict(Counter(row["action"] for row in rows)),
        "model_loaded": model_loaded,
        "review_order": [row["message_id"] for row in ranked],
        "proposals": rows,
    }
    if model_loaded and show_raw_scores:
        evidence = [
            row
            for row, message in zip(rows, messages, strict=True)
            if row["action"] == "keep"
            and review_labels(message.get("labels"), "inbox") is not None
            and EVIDENCE_SUBJECT.search(message["subject"])
            and not ACCOUNT_ACCESS_SUBJECT.search(message["subject"])
        ]
        evidence.sort(key=lambda row: -row["raw_archive_score"])
        result["evidence_review_order"] = [row["message_id"] for row in evidence]
    if any("source_adjusted_rank_score" in row for row in ranked):
        guarded = sorted(ranked, key=lambda row: -row["source_adjusted_rank_score"])
        result["source_guarded_review_order"] = [row["message_id"] for row in guarded]
    findings = {}
    if body_findings is not None:
        findings = {row["message_id"]: row["findings"] for row in body_findings}
        if len(findings) != len(body_findings):
            raise ValueError("Body findings require unique message IDs")
        result["body_checked_review_order"] = prioritize(
            result["review_order"], findings
        )
    if source_findings is not None:
        source_ids = {row["message_id"] for row in source_findings}
        if len(source_ids) != len(source_findings):
            raise ValueError("Source findings require unique message IDs")
        source_clear = {
            row["message_id"]
            for row in source_findings
            if row["source_review_needed"] is False
        }
        result["content_checked_review_order"] = [
            message_id
            for message_id in result.get("body_checked_review_order", [])
            if message_id in source_clear
        ]
    if group:
        result["groups"] = preview_groups(
            messages, rows, {row["message_id"] for row, _ in candidates}, findings
        )
    return result


def gmail_token(args, parser):
    if not args.gmail_token_stdin:
        return None
    if not (
        (args.command == "connection" and args.check)
        or (args.command == "queue" and args.from_gmail is not None)
        or args.command == "apply"
    ):
        parser.error(
            "Use --gmail-token-stdin with connection --check, queue --from-gmail or apply."
        )
    if sys.stdin.isatty():
        parser.error("Pass the access token through a pipe.")
    limit = 8192
    token = sys.stdin.buffer.read(limit + 2).removesuffix(b"\n")
    if len(token) > limit or not re.fullmatch(rb"[A-Za-z0-9._~+/-]+=*", token):
        raise gmail.GmailError("access", "Supply one Gmail access token.")
    return token.decode("ascii")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", type=Path, default=DEFAULT_STATE)
    parser.add_argument(
        "--gmail-token-stdin",
        action="store_true",
        help="Read one short-lived Gmail access token from a pipe",
    )
    subcommands = parser.add_subparsers(dest="command", required=True)
    subcommands.add_parser(
        "record", help="Read reviewed Gmail summaries with a decision field"
    )
    subcommands.add_parser(
        "train", help="Evaluate grouped folds, then fit a local model"
    )
    trash_command = subcommands.add_parser(
        "check-trash", help="Validate reviewed newsletter candidates"
    )
    trash_command.add_argument("--as-of", type=date.fromisoformat, default=date.today())
    trash_command.add_argument(
        "--mailbox", choices=("inbox", "archive"), default="inbox"
    )
    subcommands.add_parser(
        "check-bodies", help="Check Gmail MIME bodies for review signals"
    )
    source_command = subcommands.add_parser(
        "extract-sources", help="Find source candidates in Gmail MIME bodies"
    )
    source_command.add_argument(
        "--library",
        type=Path,
        help="Check canonical links against this Library directory",
    )
    scan_command = subcommands.add_parser(
        "scan-review", help="Screen live MIME threads and rank a manual review queue"
    )
    scan_command.add_argument("--as-of", type=date.fromisoformat, default=date.today())
    scan_command.add_argument(
        "--mailbox", choices=("inbox", "archive"), default="inbox"
    )
    scan_command.add_argument(
        "--library",
        type=Path,
        help="Check source candidates against this Library directory",
    )
    freeze_command = subcommands.add_parser(
        "freeze-holdout", help="Record a fixed local evaluation set"
    )
    freeze_command.add_argument(
        "--as-of", type=date.fromisoformat, default=date.today()
    )
    evaluate_command = subcommands.add_parser(
        "evaluate-holdout", help="Measure the summary and body review queues"
    )
    evaluate_command.add_argument("--limit", type=int, default=15)
    batch_command = subcommands.add_parser(
        "evaluate-batch", help="Score a saved preview against fresh review outcomes"
    )
    batch_command.add_argument("--limit", type=int, default=20)
    batch_command.add_argument(
        "--queue", choices=("ranked", "raw", "source-guarded"), default="ranked"
    )
    preview_command = subcommands.add_parser(
        "preview", help="Preview rules and rank review candidates"
    )
    preview_command.add_argument(
        "--as-of", type=date.fromisoformat, default=date.today()
    )
    preview_command.add_argument(
        "--group", action="store_true", help="Show repeated sender and subject groups"
    )
    preview_command.add_argument(
        "--show-raw-scores",
        action="store_true",
        help="Include model scores for all messages for comparison with the rule-filtered ranking",
    )
    connection = subcommands.add_parser(
        "connection", help="Show the local Gmail account and connection state"
    )
    connection.add_argument(
        "--check",
        action="store_true",
        help="Check read access without loading messages",
    )
    queue_command = subcommands.add_parser(
        "queue", help="Prepare the mail review of the Sjel app as JSON"
    )
    queue_command.add_argument("--as-of", type=date.fromisoformat, default=date.today())
    queue_command.add_argument(
        "--from-gmail",
        type=int,
        metavar="THREADS",
        help="Read the newest inbox threads with gwscli instead of messages from the input",
    )
    apply_command = subcommands.add_parser(
        "apply", help="Move approved messages in Gmail, or take that back"
    )
    apply_command.add_argument(
        "action", choices=("archive", "inbox", "trash", "untrash")
    )
    apply_command.add_argument("--thread", required=True)
    apply_command.add_argument(
        "--approve-inbox-once",
        action="store_true",
        help="Confirm this Archive or Undo Archive from the Mac app only",
    )
    apply_command.add_argument(
        "--message", required=True, action="append", dest="messages"
    )
    args = parser.parse_args()
    try:
        token = gmail_token(args, parser)
        if args.command == "connection":
            result = gmail.connection(args.check, token=token)
        elif args.command == "queue":
            # The missing rules must show before anything is read from Gmail.
            load_sender_rules(rules.CONFIG)
            messages = (
                read_messages()
                if args.from_gmail is None
                else gmail.inbox(args.from_gmail, token=token)
            )
            result = review_queue.build(messages, args.as_of)
        elif args.command == "apply":
            if args.approve_inbox_once and (
                not token or args.action not in ("archive", "inbox")
            ):
                parser.error(
                    "--approve-inbox-once requires --gmail-token-stdin and archive or inbox."
                )
            result = gmail.apply(
                args.action,
                args.thread,
                args.messages,
                token=token,
                approve_inbox=args.approve_inbox_once,
            )
        elif args.command == "record":
            from .model import record

            result = record(args.state_dir, read_messages())
        elif args.command == "train":
            from .model import train

            result = train(args.state_dir)
        elif args.command == "check-trash":
            result = trash_checks(
                json.load(sys.stdin), args.as_of, mailbox=args.mailbox
            )
        elif args.command == "check-bodies":
            payload = json.load(sys.stdin)
            result = check_bodies(
                payload["messages"] if isinstance(payload, dict) else payload
            )
        elif args.command == "extract-sources":
            payload = json.load(sys.stdin)
            result = extract_sources(
                payload["messages"] if isinstance(payload, dict) else payload,
                args.library,
            )
        elif args.command == "scan-review":
            payload = json.load(sys.stdin)
            result = scan_review(
                args.state_dir,
                payload["emails"],
                payload["threads"],
                args.as_of,
                args.library,
                mailbox=args.mailbox,
            )
        elif args.command == "evaluate-batch":
            result = evaluate_batch(json.load(sys.stdin), args.limit, args.queue)
        elif args.command == "freeze-holdout":
            result = freeze_holdout(args.state_dir, json.load(sys.stdin), args.as_of)
        elif args.command == "evaluate-holdout":
            emails, findings, decisions, as_of = heldout(args.state_dir)
            ranked = preview(args.state_dir, emails, as_of)
            if not ranked["model_loaded"]:
                raise ValueError("Train a model before evaluating the holdout")
            ids = [email["id"] for email in emails]
            result = {
                "threads": len(ids),
                **compare_queues(
                    ranked["review_order"],
                    dict(zip(ids, findings, strict=True)),
                    dict(zip(ids, decisions, strict=True)),
                    args.limit,
                ),
            }
        else:
            payload = json.load(sys.stdin)
            if isinstance(payload, list):
                payload = {"emails": payload}
            result = preview(
                args.state_dir,
                payload["emails"],
                args.as_of,
                show_raw_scores=args.show_raw_scores,
                body_findings=payload.get("body_findings"),
                source_findings=payload.get("source_findings"),
                group=args.group,
            )
    except gmail.GmailError as error:
        # The app shows a different page for each kind.
        json.dump({"error": {"kind": error.kind, "message": str(error)}}, sys.stdout)
        print()
        sys.exit(3)
    except (ValueError, KeyError, OSError) as error:
        parser.error(str(error))
    json.dump(result, sys.stdout, ensure_ascii=False, indent=2)
    print()
