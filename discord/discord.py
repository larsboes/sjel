#!/usr/bin/env python3
"""Check the local Discord bot connection using Discord's HTTP API."""

import argparse
import json
import subprocess
import sys
from urllib.error import HTTPError, URLError
from urllib.request import HTTPRedirectHandler, Request, build_opener


API = "https://discord.com/api/v10"
SERVICE = "smiverk-discord"
ACCOUNT = "Server-Help"
ADMINISTRATOR = 1 << 3


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def get_bot_token():
    result = subprocess.run(
        [
            "/usr/bin/security",
            "find-generic-password",
            "-a",
            ACCOUNT,
            "-s",
            SERVICE,
            "-w",
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )
    token = result.stdout.strip()
    if result.returncode or not token:
        raise RuntimeError(
            "Could not read the Server-Help token from macOS Keychain. See README.md."
        )
    return token


def discord_get(client, token, path):
    request = Request(
        API + path,
        headers={
            "Authorization": f"Bot {token}",
            "User-Agent": "SjelDiscord/0.1",
        },
    )
    with client.open(request, timeout=15) as response:
        return json.load(response)


def check():
    token = get_bot_token()
    client = build_opener(NoRedirect())
    bot = discord_get(client, token, "/users/@me")
    servers = discord_get(client, token, "/users/@me/guilds")
    return {
        "bot": {"id": bot["id"], "name": bot["username"]},
        "servers": [
            {
                "id": server["id"],
                "name": server["name"],
                "administrator": bool(int(server["permissions"]) & ADMINISTRATOR),
            }
            for server in servers
        ],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser(
        "check", help="Show the bot identity, servers, and Administrator status"
    )
    parser.parse_args()

    try:
        print(json.dumps(check(), indent=2, ensure_ascii=False))
    except HTTPError as error:
        print(f"Discord API request failed (HTTP {error.code}).", file=sys.stderr)
        return 1
    except (URLError, TimeoutError, subprocess.TimeoutExpired):
        print(
            "The Discord or Keychain request could not be completed.", file=sys.stderr
        )
        return 1
    except RuntimeError as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
