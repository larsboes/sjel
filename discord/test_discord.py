"""The check against canned Discord responses; no network and no Keychain."""

import io
import json
import unittest
from unittest import mock

import discord


class FakeClient:
    def __init__(self, responses):
        self.responses, self.requests = responses, []

    def open(self, request, timeout):
        self.requests.append(request)
        return io.BytesIO(
            json.dumps(
                self.responses[request.full_url.removeprefix(discord.API)]
            ).encode()
        )


class DiscordCheckTests(unittest.TestCase):
    def test_check_reports_identity_and_administrator_bit(self):
        client = FakeClient(
            {
                "/users/@me": {"id": "1", "username": "Server-Help"},
                "/users/@me/guilds": [
                    {
                        "id": "10",
                        "name": "Home",
                        "permissions": str(discord.ADMINISTRATOR | 1),
                    },
                    {"id": "11", "name": "Club", "permissions": "1024"},
                ],
            }
        )
        with (
            mock.patch.object(discord, "get_bot_token", return_value="t0k"),
            mock.patch.object(discord, "build_opener", return_value=client),
        ):
            result = discord.check()
        self.assertEqual(result["bot"], {"id": "1", "name": "Server-Help"})
        self.assertEqual([s["administrator"] for s in result["servers"]], [True, False])
        self.assertEqual(client.requests[0].get_header("Authorization"), "Bot t0k")

    def test_redirects_are_refused(self):
        # A redirect would send the bot token to another host.
        self.assertIsNone(
            discord.NoRedirect().redirect_request(
                None, None, 301, "", {}, "https://evil.example"
            )
        )


if __name__ == "__main__":
    unittest.main()
