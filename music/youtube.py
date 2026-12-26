"""Recognize a blocked IP address in yt-dlp errors.

Sjel for Mac runs the CLI with the system Python 3.9, so keep this module compatible with it.
"""

# yt-dlp error text when YouTube challenges or rate-limits the IP address.
BLOCKED = ("Sign in to confirm", "HTTP Error 429", "not a bot")


class YouTubeBlocked(Exception):
    """YouTube refuses this IP address, so every further request would fail too.

    Not a ValueError: a handler for one failed song must not swallow it.
    """

    def __init__(self):
        super().__init__(
            "YouTube is challenging this IP address. Switch VPN server, then resume."
        )


def youtube_error(stderr):
    """Return the short reason for a failed yt-dlp run, or raise YouTubeBlocked."""
    # Check the full text: the marker is at the start of a long message.
    if any(mark in stderr for mark in BLOCKED):
        raise YouTubeBlocked
    lines = stderr.strip().splitlines()
    errors = [line for line in lines if line.startswith("ERROR:")] or lines[-1:]
    return " ".join(errors)[:300] or "yt-dlp gave no error text"
