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
    r"\b(?:auth\w*|log ?in|sign ?in|credentials?|permission|scopes?|invalid_grant|invalid_token|unauthenticated|401|403|no valid cached token|no logged in user)\b",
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


def workspace(arguments, *, token=None, approve_inbox=False):
    """Keep terminal instructions and private error details out of the app."""
    if approve_inbox and not (
        token
        and len(arguments) == 6
        and arguments[:3] == ["gmail", "update_message_labels", "--messageId"]
        and arguments[4] in ("--addLabelIds", "--removeLabelIds")
        and arguments[5] == "INBOX"
    ):
        raise GmailError("failed", "This approval only covers the Inbox label.")
    tool = shutil.which("gwscli", path=SEARCH_PATH)
    if not tool:
        raise GmailError("missing", "gwscli is not installed.")
    try:
        done = subprocess.run(
            [tool, *arguments],
            env=None if token is None else {**os.environ, "GWSCLI_OAUTH_TOKEN": token},
            stdin=None if approve_inbox else subprocess.DEVNULL,
            input="ALLOW_ONCE\n" if approve_inbox else None,
            capture_output=True,
            text=True,
            timeout=SECONDS,
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise GmailError("offline", "Gmail did not answer in time.") from None
    if done.returncode:
        message = done.stderr or done.stdout
        if "approval" in message.lower() and "confirm" in message.lower():
            raise GmailError("failed", "Google did not confirm this mail action.")
        if OFFLINE.search(message):
            raise GmailError("offline", "Gmail did not answer.")
        if NO_ACCESS.search(message):
            raise GmailError("access", "Reconnect Gmail in Settings → Connections.")
        raise GmailError("failed", f"gwscli exited with {done.returncode}.")
    if token is not None and token in done.stdout:
        raise GmailError("failed", "gwscli returned private access data.")
    return done


def run(arguments, *, token=None, approve_inbox=False):
    """The one call to Gmail. Tests replace it. Returns the JSON answer."""
    done = workspace(["gmail", *arguments], token=token, approve_inbox=approve_inbox)
    try:
        # A mutation can return no body. A successful search always returns JSON.
        return json.loads(
            done.stdout if arguments[0] == "search_threads" else done.stdout or "{}"
        )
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


def thread(thread_id, message_format, *, token=None):
    answer = run(
        ["get_thread", "--threadId", thread_id, "--messageFormat", message_format],
        token=token,
    )
    messages = answer.get("messages")
    if not isinstance(messages, list):
        raise GmailError("failed", "Gmail gave a thread without messages.")
    return messages


def inbox_ids(limit, *, token=None):
    answer = run(
        ["search_threads", "--query", "in:inbox", "--pageSize", str(limit)]
        + ["--view", "THREAD_VIEW_IDS_ONLY"],
        token=token,
    )
    # An empty object means no match. Any other answer without threads is a format that this tool does not know.
    if not isinstance(answer, dict) or (answer and "threads" not in answer):
        raise GmailError("failed", "Gmail answered in an unknown format.")
    rows = answer.get("threads", [])
    if not isinstance(rows, list) or not all(
        isinstance(row, dict) and isinstance(row.get("id"), str) and row["id"]
        for row in rows
    ):
        raise GmailError("failed", "Gmail gave an invalid thread list.")
    return [row["id"] for row in rows[:limit]]


def connection(check, *, token=None):
    """Account metadata only by default. A check requests one ID and discards it."""
    account = None
    try:
        # auth status describes only the CLI cache, which can belong to another account.
        if token is None:
            status = workspace(["auth", "status"])
            text = f"{status.stdout}\n{status.stderr}"
            # A signed-out CLI also exits successfully.
            if "no logged in user" in text.lower():
                return {"state": "access", "account": None}
            addresses = set(re.findall(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+", text))
            if len(addresses) == 1:
                account = addresses.pop()
        if check:
            inbox_ids(1, token=token)
        state = "connected" if check else "unchecked"
    except GmailError as error:
        state = error.kind
    return {"state": state, "account": account}


def inbox(limit, *, token=None):
    """The messages of the newest inbox threads, with their plain text."""
    ids = inbox_ids(limit, token=token)
    try:
        with ThreadPoolExecutor(4) as pool:
            threads = list(
                pool.map(lambda key: thread(key, "PLAIN_TEXT", token=token), ids)
            )
        return [
            message(raw, key)
            for key, rows in zip(ids, threads, strict=True)
            for raw in rows
        ]
    except (KeyError, TypeError, ValueError) as error:
        raise GmailError("failed", f"Gmail left out a field: {error}") from error


def change(message_id, action, *, token=None, approve_inbox=False):
    """One step on one message. Nothing here deletes a message for good."""
    if action == "trash":
        run(["trash_message", "--messageId", message_id], token=token)
        return
    if action == "untrash":
        run(["untrash_message", "--messageId", message_id], token=token)
    label = "--removeLabelIds" if action == "archive" else "--addLabelIds"
    run(
        ["update_message_labels", "--messageId", message_id, label, "INBOX"],
        token=token,
        # Untrash also restores INBOX. Its approval must stay separate.
        approve_inbox=bool(token) and approve_inbox and action in ("archive", "inbox"),
    )


def apply(action, thread_id, message_ids, *, token=None, approve_inbox=False):
    """Move the approved messages and say which ones moved.

    `archive` and `trash` read the live labels first and touch only messages that are still in the inbox.
    `inbox` and `untrash` take them back.
    """
    if action in {"archive", "trash"}:
        live = {
            row["id"]: set(row.get("labelIds", []))
            for row in thread(thread_id, "METADATA_ONLY", token=token)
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
    for key in dict.fromkeys(message_ids):
        try:
            change(key, action, token=token, approve_inbox=approve_inbox)
        except GmailError as error:
            return {"changed": changed, "error": str(error)}
        changed.append(key)
    return {"changed": changed, "error": None}
