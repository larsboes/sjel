"""Read and move Gmail messages through `gwscli`. Every call goes through `run`."""

from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from email.utils import parsedate_to_datetime
import json
import os
import re
import shutil
import subprocess


# A launch from the Finder has no Homebrew folder in its PATH.
SEARCH_PATH = f"{os.environ.get('PATH', '')}:/opt/homebrew/bin:/usr/local/bin"
SECONDS = 60
NO_ACCESS = re.compile(
    r"\b(?:auth\w*|log ?in|sign ?in|credentials?|permission|scopes?|invalid_grant|unauthenticated|401|403)\b",
    re.I,
)
OFFLINE = re.compile(
    r"\b(?:network|offline|unreachable|timed? ?out|no such host|dial tcp|connection|resolve)\b",
    re.I,
)
GONE = {"TRASH", "SPAM"}
PROTECTED = {"STARRED", "SENT", "DRAFT"}


class GmailError(Exception):
    """`kind` is `missing`, `access`, `offline` or `failed`."""

    def __init__(self, kind, message):
        super().__init__(message)
        self.kind = kind


def run(arguments):
    """The one call to `gwscli gmail`. Tests replace it. Returns the JSON answer."""
    tool = shutil.which("gwscli", path=SEARCH_PATH)
    if not tool:
        raise GmailError("missing", "gwscli is not installed.")
    try:
        done = subprocess.run(
            [tool, "gmail", *arguments],
            capture_output=True,
            text=True,
            timeout=SECONDS,
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise GmailError("offline", "Gmail did not answer in time.") from None
    if done.returncode:
        lines = (done.stderr or done.stdout).strip().splitlines()
        message = lines[-1][:200] if lines else f"gwscli exited with {done.returncode}."
        kind = (
            "offline"
            if OFFLINE.search(message)
            else "access"
            if NO_ACCESS.search(message)
            else "failed"
        )
        raise GmailError(kind, message)
    try:
        return json.loads(done.stdout or "{}")
    except ValueError:
        raise GmailError("failed", "gwscli printed no JSON.") from None


def received(text):
    """Gmail's date as ISO text with its time zone."""
    try:
        moment = datetime.fromisoformat(text)
    except ValueError:
        moment = parsedate_to_datetime(text)
    return moment.astimezone().isoformat(timespec="seconds")


def message(raw, thread_id):
    """One message of `get_thread` with the names that the rules read."""
    return {
        "id": raw["id"],
        "thread_id": thread_id,
        "from_": raw["sender"],
        "subject": raw.get("subject", ""),
        "snippet": raw.get("snippet", ""),
        "labels": raw.get("labelIds", []),
        "has_attachment": bool(raw.get("attachments") or raw.get("attachmentIds")),
        "email_ts": received(raw["date"]),
        "body": raw.get("plaintextBody", ""),
    }


def thread(thread_id, message_format):
    answer = run(
        ["get_thread", "--threadId", thread_id, "--messageFormat", message_format]
    )
    messages = answer.get("messages")
    if not isinstance(messages, list):
        raise GmailError("failed", "Gmail gave a thread without messages.")
    return messages


def inbox(limit):
    """The messages of the newest inbox threads, with their plain text."""
    answer = run(
        ["search_threads", "--query", "in:inbox", "--pageSize", str(limit)]
        + ["--view", "THREAD_VIEW_IDS_ONLY"]
    )
    # An empty object means no match. Any other answer without threads is a format that this tool does not know.
    if answer and "threads" not in answer:
        raise GmailError("failed", "Gmail answered in an unknown format.")
    ids = [row["id"] for row in answer.get("threads", [])][:limit]
    try:
        with ThreadPoolExecutor(4) as pool:
            threads = list(pool.map(lambda key: thread(key, "PLAIN_TEXT"), ids))
        return [
            message(raw, key)
            for key, rows in zip(ids, threads, strict=True)
            for raw in rows
        ]
    except (KeyError, TypeError, ValueError) as error:
        raise GmailError("failed", f"Gmail left out a field: {error}") from error


def change(message_id, action):
    """One step on one message. Nothing here deletes a message for good."""
    if action == "trash":
        run(["trash_message", "--messageId", message_id])
        return
    if action == "untrash":
        run(["untrash_message", "--messageId", message_id])
    label = "--removeLabelIds" if action == "archive" else "--addLabelIds"
    run(["update_message_labels", "--messageId", message_id, label, "INBOX"])


def apply(action, thread_id, message_ids):
    """Move the approved messages and say which ones moved.

    `archive` and `trash` read the live labels first and touch only messages that are still in the inbox.
    `inbox` and `untrash` take them back.
    """
    if action in {"archive", "trash"}:
        live = {
            row["id"]: set(row.get("labelIds", []))
            for row in thread(thread_id, "METADATA_ONLY")
        }
        if action == "trash" and any(live.get(key, set()) & PROTECTED for key in live):
            raise GmailError(
                "failed", "The thread has a star or an own message. It stays."
            )
        message_ids = [
            key
            for key in message_ids
            if "INBOX" in live.get(key, set()) and not live[key] & GONE
        ]
    changed = []
    for key in message_ids:
        try:
            change(key, action)
        except GmailError as error:
            return {"changed": changed, "error": str(error)}
        changed.append(key)
    return {"changed": changed, "error": None}
