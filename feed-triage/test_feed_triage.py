"""Comprehensive offline tests for feed_triage."""

from __future__ import annotations

import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

import feed_triage as ft

SAMPLE_RSS = """<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Systems Engineering Weekly</title>
    <link>https://systems.example.com</link>
    <item>
      <title>SQLite WAL Internals and Local-First Storage</title>
      <link>https://systems.example.com/sqlite-wal</link>
      <guid>rss-sqlite-wal-1</guid>
      <pubDate>Thu, 19 Nov 2026 10:00:00 GMT</pubDate>
      <dc:creator>Ada Lovelace</dc:creator>
      <category>SQLite</category>
      <category>Local-First</category>
      <description>&lt;p&gt;Deep dive into SQLite write-ahead logging, durability, and plaintext local-first workflows.&lt;/p&gt;</description>
    </item>
    <item>
      <title>Celebrity Gossip and Luxury Fashion Trends</title>
      <link>https://systems.example.com/celebrity-fashion</link>
      <guid>rss-gossip-2</guid>
      <pubDate>Thu, 19 Nov 2026 12:00:00 GMT</pubDate>
      <category>Lifestyle</category>
      <description>Red carpet gossip, celebrity rumors, and luxury handbag auctions.</description>
    </item>
  </channel>
</rss>
"""

SAMPLE_ATOM = """<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Plaintext &amp; Compilers</title>
  <entry>
    <title>Writing Fast Python CLI Tools with Zero Dependencies</title>
    <id>urn:uuid:atom-python-cli-1</id>
    <link rel="alternate" href="https://compilers.example.com/python-cli" />
    <link rel="self" href="https://compilers.example.com/python-cli.xml" />
    <updated>2026-11-20T08:30:00Z</updated>
    <author><name>Grace Hopper</name></author>
    <category term="Python" />
    <category term="CLI" />
    <summary>How stdlib Python tooling avoids dependency rot in personal automation.</summary>
  </entry>
  <entry>
    <title>Crypto Memecoin Yield Farming Strategies</title>
    <id>urn:uuid:atom-crypto-2</id>
    <link href="https://compilers.example.com/crypto-yield" />
    <published>2026-11-20T09:00:00Z</published>
    <summary>Leveraged memecoin speculation and crypto hype cycles.</summary>
  </entry>
</feed>
"""

SAMPLE_OPML = """<?xml version="1.0" encoding="UTF-8"?>
<opml version="2.0">
  <head><title>Subscriptions</title></head>
  <body>
    <outline text="Engineering" title="Engineering">
      <outline type="rss" text="Systems" title="Systems Weekly" xmlUrl="https://systems.example.com/rss.xml" />
      <outline type="rss" text="Compilers" xmlUrl="https://compilers.example.com/atom.xml" />
    </outline>
    <outline type="rss" text="Duplicate" xmlUrl="https://systems.example.com/rss.xml" />
  </body>
</opml>
"""

SAMPLE_MD_FEEDS = """# Tech
- [Systems Weekly](https://systems.example.com/rss.xml)
- Compilers Blog: https://compilers.example.com/atom.xml

# Personal
* https://notes.example.com/feed.xml
- [Duplicate](https://systems.example.com/rss.xml)
"""

SAMPLE_INTERESTS = """---
topics: [sqlite, python, local-first, plaintext, cli]
avoid: [crypto, memecoin]
---

# Interests

- Durable local-first software, SQLite internals, and zero-dependency Python CLI tools.
- Personal knowledge management and plaintext automation.

## Avoid

- Celebrity gossip, luxury fashion, crypto hype, and memecoin speculation.
"""


class FeedParsingTests(unittest.TestCase):
    def test_parse_rss_and_atom(self) -> None:
        rss_items = ft.parse_feed_xml(
            SAMPLE_RSS, feed_url="https://systems.example.com/rss.xml"
        )
        self.assertEqual(len(rss_items), 2)
        self.assertEqual(rss_items[0].feed_title, "Systems Engineering Weekly")
        self.assertEqual(rss_items[0].author, "Ada Lovelace")
        self.assertEqual(rss_items[0].published, "2026-11-19T10:00:00Z")
        self.assertIn("SQLite", rss_items[0].tags)
        self.assertNotIn("<p>", rss_items[0].summary)

        atom_items = ft.parse_feed_xml(
            SAMPLE_ATOM, feed_url="https://compilers.example.com/atom.xml"
        )
        self.assertEqual(len(atom_items), 2)
        self.assertEqual(atom_items[0].feed_title, "Plaintext & Compilers")
        self.assertEqual(atom_items[0].link, "https://compilers.example.com/python-cli")
        self.assertEqual(atom_items[0].author, "Grace Hopper")
        self.assertEqual(atom_items[0].published, "2026-11-20T08:30:00Z")
        self.assertEqual(atom_items[0].tags, ["Python", "CLI"])

    def test_parse_opml_and_markdown_feeds(self) -> None:
        opml_sources = ft.parse_opml(SAMPLE_OPML)
        self.assertEqual(len(opml_sources), 2)
        self.assertEqual(opml_sources[0].title, "Systems Weekly")
        self.assertEqual(opml_sources[0].category, "Engineering")
        self.assertEqual(opml_sources[1].url, "https://compilers.example.com/atom.xml")

        md_sources = ft.parse_markdown_feeds(SAMPLE_MD_FEEDS)
        self.assertEqual(len(md_sources), 3)
        self.assertEqual(md_sources[0].title, "Systems Weekly")
        self.assertEqual(md_sources[0].category, "Tech")
        self.assertEqual(md_sources[1].title, "Compilers Blog")
        self.assertEqual(md_sources[2].category, "Personal")


class StateTests(unittest.TestCase):
    def test_an_interrupted_save_keeps_the_votes(self):
        with tempfile.TemporaryDirectory() as folder:
            store = ft.StateStore(Path(folder))
            store.save_feedback({"a": {"decision": "keep"}})
            real = Path.write_text

            def interrupted(path, text, **options):
                real(path, text[:5], **options)
                raise KeyboardInterrupt

            with (
                patch.object(Path, "write_text", interrupted),
                self.assertRaises(KeyboardInterrupt),
            ):
                store.save_feedback({"a": {"decision": "skip"}, "b": {}})
            self.assertEqual(store.load_feedback(), {"a": {"decision": "keep"}})
            self.assertEqual(len(list(Path(folder).iterdir())), 1)


class RankingTests(unittest.TestCase):
    def test_interest_profile_ranking_and_explainability(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            interests_path = Path(tmp) / "interests.md"
            interests_path.write_text(SAMPLE_INTERESTS, encoding="utf-8")
            profile = ft.parse_interest_profile(interests_path)

        items = ft.parse_feed_xml(SAMPLE_RSS) + ft.parse_feed_xml(SAMPLE_ATOM)
        ranked = ft.rank_items(items, interest_profile=profile)
        titles = [r.item.title for r in ranked]

        # Top two should be SQLite and Python CLI; bottom two should be gossip and crypto
        self.assertIn("SQLite WAL Internals and Local-First Storage", titles[:2])
        self.assertIn(
            "Writing Fast Python CLI Tools with Zero Dependencies", titles[:2]
        )
        self.assertGreater(ranked[0].score, 0.0)
        self.assertLess(ranked[-1].score, ranked[0].score)
        self.assertTrue(len(ranked[0].why_matched) > 0)
        self.assertTrue(
            any(
                t in {"sqlite", "local-first", "python", "cli"}
                for t in ranked[0].why_matched
            )
        )

    def test_feedback_shifts_ranking(self) -> None:
        items = [
            ft.FeedItem(
                id="a1",
                title="Rust Async Runtime Benchmarks",
                link="https://example.com/rust",
                summary="Tokio executor scheduling and async rust benchmarks.",
                published="2026-11-20T00:00:00Z",
                feed_title="Dev",
                feed_url="https://example.com/rss",
            ),
            ft.FeedItem(
                id="b2",
                title="Marketing Funnel Growth Hacks",
                link="https://example.com/growth",
                summary="Viral marketing funnel optimization and webinar funnels.",
                published="2026-11-20T00:00:00Z",
                feed_title="Dev",
                feed_url="https://example.com/rss",
            ),
        ]
        feedback = {
            "prev_kept": {
                "decision": "kept",
                "tokens": ft.tokenize(
                    "Rust async runtime benchmarks scheduling performance"
                ),
            },
            "prev_dismissed": {
                "decision": "dismissed",
                "tokens": ft.tokenize("Marketing funnel viral growth hacks webinar"),
            },
        }
        ranked = ft.rank_items(items, interest_profile=None, feedback=feedback)
        self.assertEqual(ranked[0].item.id, "a1")
        self.assertGreater(ranked[0].feedback_score, ranked[1].feedback_score)
        self.assertIn("rust", ranked[0].why_matched)


PROJECT_FEED = "https://github.com/example/tools/commits/main.atom"
COMMIT = "https://github.com/example/tools/commit/" + "a" * 40
REPO = "https://github.com/example/ink-pad"
DIFF = f"+- [Ink Pad]({REPO}) by [owner](https://github.com/example)\n"


class ProjectTests(unittest.TestCase):
    def test_scoped_features_and_repository_names_in_commit_titles(self):
        examples = {
            "feat(apps): add Ink Pad to Productivity (#7)": "Ink Pad",
            "feat: add example/ink-pad under Design": "example/ink-pad",
            "Add Ink Pad under Tools": "Ink Pad",
            "chore: add Ink Pad to the index": "",
        }
        for title, expected in examples.items():
            item = ft.FeedItem("abc", title, COMMIT, "", "", "Tools", PROJECT_FEED)
            self.assertEqual(ft.project_title(item), expected)
        self.assertEqual(ft.added_repository(DIFF, "another/ink-pad"), "")
        self.assertEqual(ft.added_repository(DIFF, "example/ink-pad"), REPO)
        moved = f"-* [Ink Pad]({REPO}) under drawing\n+* [Ink Pad]({REPO}) under art"
        self.assertEqual(ft.added_repository(moved, "Ink Pad"), "")

    def test_json_listing_needs_no_licence_or_markdown(self):
        body = f'+  "repo_url" : "{REPO}",\n+  "short_description" : "Draw a sketch",'
        with patch.object(ft.urllib.request, "build_opener") as client:
            response = client.return_value.open.return_value.__enter__.return_value
            response.read.return_value = body.encode()
            self.assertEqual(
                ft.project_entry(COMMIT, "Ink Pad"),
                {"link": REPO, "reason": "Listing · Draw a sketch"},
            )
            response.read.return_value = body.replace(
                ",\n", ",\n+  },\n+  {\n"
            ).encode()
            self.assertEqual(ft.project_entry(COMMIT, "Ink Pad"), {"link": REPO})

    def test_listing_supplies_a_task_for_comparison_without_sending_the_commit_text(
        self,
    ):
        body = (
            "+++ b/README.md\n"
            + DIFF.strip()
            + " - Format source files. [Details](https://sample.example)\n+Other"
        )
        with patch.object(ft.urllib.request, "build_opener") as client:
            client.return_value.open.return_value.__enter__.return_value.read.return_value = body.encode()
            self.assertEqual(
                ft.project_entry(COMMIT, "Ink Pad"),
                {"link": REPO, "reason": "Listing · Format source files."},
            )
            self.assertEqual(
                client.return_value.open.call_args.args[0].full_url, COMMIT + ".diff"
            )

    def test_only_one_new_matching_repository_qualifies(self):
        self.assertEqual(ft.added_repository(DIFF * 2, "Ink Pad"), REPO)
        self.assertEqual(
            ft.added_repository(f'+  "repo_url" : "{REPO}",', "InkPad"), REPO
        )
        for diff in (
            DIFF + DIFF.replace("example", "other"),
            DIFF + DIFF.replace("+-", "--"),
            DIFF.replace("https://github.com/", "https://else.example/"),
            DIFF.replace(REPO, REPO + "/issues"),
            DIFF.replace(REPO, REPO + "?key=unknown"),
            DIFF.replace("ink-pad", "unrelated").replace("Ink Pad", "Another"),
            DIFF.replace("+-", " -"),
        ):
            with self.subTest(diff=diff):
                self.assertEqual(ft.added_repository(diff, "Ink Pad"), "")

    def test_additions_must_belong_to_the_subscribed_project(self):
        item = ft.FeedItem(
            "abc", "Add resource: Ink Pad (#8)", COMMIT, "", "", "Tools", PROJECT_FEED
        )
        self.assertEqual(ft.project_title(item), "Ink Pad")
        for link in (
            COMMIT.replace("/tools/", "/else/"),
            COMMIT + "?id=1",
            COMMIT[:-1],
        ):
            item.link = link
            self.assertEqual(ft.project_title(item), "")
        item.link = COMMIT
        for title in ("chore: publish", "Refresh", "Update Ink Pad", "Remove Ink Pad"):
            item.title = title
            self.assertEqual(ft.project_title(item), "")


class EndToEndCLITests(unittest.TestCase):
    def _run_cli(self, argv: list[str]) -> tuple[int, str]:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = ft.main(argv)
        return rc, buf.getvalue()

    def test_project_preview_retries_and_pauses_without_sending_maintenance(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            opml = root / "feeds.opml"
            group = (
                f'<outline text="Projects"><outline xmlUrl="{PROJECT_FEED}"/></outline>'
            )
            opml.write_text(f"<opml><body>{group}</body></opml>")
            args = ["sync", "--json", "--feeds", str(opml), "--state-dir", tmp]
            old = (
                '<feed><entry><title>Add Old</title><link href="'
                + COMMIT.replace("a" * 40, "b" * 40)
                + '"/></entry></feed>'
            )
            fresh = f"""<feed>
            <entry><title>chore: update</title><link href="{COMMIT.replace("a" * 40, "c" * 40)}"/></entry>
            <entry><title>Add Ink Pad to Tools (#8)</title><link href="{COMMIT}"/></entry>
            </feed>"""
            with (
                patch.object(
                    ft, "fetch_url", side_effect=[old, fresh, fresh, old, old, old]
                ),
                patch.object(
                    ft,
                    "project_entry",
                    side_effect=[{"link": REPO}, OSError(), {"link": REPO}],
                ) as resolve,
                patch.object(
                    ft, "reading_records", return_value={"changes": [1]}
                ) as remote,
            ):
                write = [*args, "--write"]
                self.assertTrue(
                    json.loads(self._run_cli(write)[1])["feeds"][0]["baseline"]
                )
                resolve.assert_not_called()
                before = (root / "reading.json").read_bytes()
                preview = json.loads(self._run_cli(args)[1])
                self.assertEqual(preview["selected"], 1)
                self.assertEqual(preview["projects"][0]["commit_url"], COMMIT)
                self.assertEqual((root / "reading.json").read_bytes(), before)
                self.assertEqual(self._run_cli(write)[0], 1)
                opml.write_text(opml.read_text().replace("Projects", "Radar"))
                self.assertEqual(self._run_cli(write)[0], 0)
                remote.assert_not_called()
                opml.write_text(opml.read_text().replace("Radar", "Projects"))
                self.assertEqual(json.loads(self._run_cli(write)[1])["sent"], 1)
                self.assertEqual(json.loads(self._run_cli(write)[1])["sent"], 0)
                remote.assert_called_once()
                self.assertIn(f"url={REPO}", remote.call_args.args)
                self.assertIn(f"commit_url={COMMIT}", remote.call_args.args)
                self.assertEqual(len(ft.StateStore(root).load_items()), 3)
                self.assertEqual(resolve.call_count, 3)

    def test_cached_projects_keep_the_original_entry_ids(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = ft.StateStore(Path(tmp))
            feed = ft.feed_id(PROJECT_FEED)
            items = [
                ft.FeedItem(str(i), title, COMMIT, "", "", "Tools", PROJECT_FEED)
                for i, title in enumerate(["Add Ink Pad", "Refresh", "Chore: update"])
            ]
            store.save_items({item.id: item for item in items})
            args = ["reading", "--feed", feed, "--state-dir", tmp, "--json"]
            known = {
                "fields": {
                    "status": "kept",
                    "captures": [{"feed_id": feed, "entry_id": "0"}],
                }
            }
            with (
                patch.object(ft, "reading_records", return_value=[known]) as remote,
                patch.object(ft, "project_entry", return_value={"link": REPO}),
            ):
                for command in (args, [*args, "--write"]):
                    code, out = self._run_cli(command)
                    self.assertEqual(code, 0)
                    self.assertEqual(
                        [(r["id"], r["action"]) for r in json.loads(out)],
                        [("0", "In Reading")],
                    )
                self.assertEqual(
                    [c.args[1] for c in remote.call_args_list], ["list", "list"]
                )

    def test_sync_separates_radar_and_baselines_each_new_subscription(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            opml = root / "feeds.opml"
            state = root / "cache"
            opml.write_text("""<opml><body>
                <outline text="Radar"><outline xmlUrl="https://tools.example.org/"/></outline>
                <outline text="Reading"><outline xmlUrl="https://news.example.org/"/>
                <outline type="link" htmlUrl="https://manual.example.org/"/></outline>
                </body></opml>""")
            args = ["sync", "--json", "--feeds", str(opml), "--state-dir", str(state)]
            with (
                patch.object(
                    ft, "fetch_url", side_effect=[SAMPLE_RSS, SAMPLE_ATOM] * 2
                ),
                patch.object(ft, "reading_records") as client,
            ):
                code, out = self._run_cli(args)
                self.assertEqual(code, 0)
                self.assertTrue(json.loads(out)["feeds"][1]["baseline"])
                self.assertFalse(state.exists())
                self.assertEqual(self._run_cli(args + ["--write"])[0], 0)
                client.assert_not_called()
            cached = ft.StateStore(state).load_items()
            self.assertEqual(
                {i.feed_url for i in cached.values()}, {"https://tools.example.org/"}
            )
            previous = (state / "reading.json").read_bytes()
            opml.write_text(opml.read_text().replace('type="link" htmlUrl', "xmlUrl"))
            new = SAMPLE_ATOM.replace("python-cli", "python-latest")
            with (
                patch.object(ft, "fetch_url", side_effect=[SAMPLE_RSS, new, new] * 3),
                patch.object(
                    ft, "reading_records", return_value={"changes": [1]}
                ) as client,
            ):
                self.assertEqual(json.loads(self._run_cli(args)[1])["pending"], 1)
                self.assertEqual((state / "reading.json").read_bytes(), previous)
                client.assert_not_called()
                for sent in (1, 0):
                    code, out = self._run_cli(args + ["--write"])
                    self.assertEqual(code, 0)
                    self.assertEqual(json.loads(out)["sent"], sent)
                client.assert_called_once()
                self.assertIn(
                    "url=https://compilers.example.com/python-latest",
                    client.call_args.args,
                )
                self.assertIn("source=Feed", client.call_args.args)

    def test_sync_caps_attempts_and_retries_after_the_article_leaves_the_feed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            opml = root / "feeds.opml"
            opml.write_text(
                '<opml><body><outline text="Reading"><outline xmlUrl="https://news.example.org/"/></outline></body></opml>'
            )
            args = [
                "sync",
                "--json",
                "--feeds",
                str(opml),
                "--state-dir",
                tmp,
                "--write",
            ]
            links = "".join(
                f"<item><link>https://news.example.org/story/{i}</link></item>"
                for i in range(ft.SYNC_LIMIT + 1)
            )
            latest = f"<rss><channel>{links}</channel></rss>"
            with (
                patch.object(
                    ft,
                    "fetch_url",
                    side_effect=[SAMPLE_RSS, latest, OSError(), SAMPLE_RSS],
                ),
                patch.object(
                    ft,
                    "reading_records",
                    side_effect=[ValueError("Lost reply")]
                    + [{"changes": [1]}] * ft.SYNC_LIMIT
                    + [{"changes": []}],
                ) as client,
            ):
                self.assertEqual(self._run_cli(args)[0], 0)
                code, out = self._run_cli(args)
                self.assertEqual(code, 1)
                self.assertEqual(json.loads(out)["pending"], 2)
                self.assertEqual(client.call_count, ft.SYNC_LIMIT)
                code, out = self._run_cli(args)
                self.assertEqual(code, 1)
                self.assertEqual(json.loads(out)["pending"], 0)
                self.assertEqual(client.call_args_list[0], client.call_args_list[-1])
                self.assertEqual(self._run_cli(args)[0], 0)
                self.assertEqual(client.call_count, ft.SYNC_LIMIT + 2)

    def test_reading_previews_one_ranked_feed_then_retries_the_same_capture(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            store = ft.StateStore(root)
            source = "https://systems.example.com/rss.xml"
            items = ft.parse_feed_xml(SAMPLE_RSS, source)
            others = ft.parse_feed_xml(
                SAMPLE_ATOM, "https://compilers.example.com/atom"
            )
            store.save_items({i.id: i for i in items + others})
            profile = root / "interests.md"
            profile.write_text(SAMPLE_INTERESTS)
            base = ["reading", "--json", "--state-dir", tmp]
            with patch.object(ft.subprocess, "run") as client:
                status, out = self._run_cli(base)
                self.assertEqual(status, 0)
                feeds = json.loads(out)
                self.assertEqual(len(feeds), 2)
                self.assertNotIn(source, out)
                with redirect_stderr(io.StringIO()):
                    self.assertEqual(self._run_cli([*base, "--write"])[0], 2)
                client.assert_not_called()
                feed = next(f["id"] for f in feeds if f["title"] == items[0].feed_title)
                args = [
                    *base,
                    "--feed",
                    feed,
                    "--limit",
                    "1",
                    "--interests",
                    str(profile),
                ]
                client.return_value = ft.subprocess.CompletedProcess([], 0, stdout="[]")
                status, out = self._run_cli(args)
                self.assertEqual(status, 0)
                self.assertEqual([row["id"] for row in json.loads(out)], [items[0].id])
                self.assertIn("sqlite", json.loads(out)[0]["why_matched"])
                self.assertEqual(client.call_count, 1)
                self.assertEqual(
                    client.call_args.args[0][1:], ["list", "--json", "--all", "reading"]
                )
                fetched = client.return_value
                client.side_effect = [
                    fetched,
                    ft.subprocess.CompletedProcess([], 2, stderr="Lost reply"),
                    fetched,
                    ft.subprocess.CompletedProcess([], 0, stdout='{"changes":[]}'),
                ]
                with redirect_stderr(io.StringIO()):
                    self.assertEqual(self._run_cli([*args, "--write"])[0], 2)
                first = client.call_args.args[0]
                self.assertEqual(self._run_cli([*args, "--write"])[0], 0)
                self.assertEqual(client.call_args.args[0], first)
                self.assertEqual(
                    first[5:],
                    [
                        "--",
                        "reading",
                        items[0].title,
                        f"url={items[0].link}",
                        "source=Feed",
                        f"feed_id={feed}",
                        f"entry_id={items[0].id}",
                    ],
                )
                self.assertNotIn(source, first)
                self.assertFalse(store.feedback_path.exists())

    def test_reading_feedback_only_fills_unset_votes_from_the_selected_feed(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = ft.StateStore(Path(tmp))
            items = ft.parse_feed_xml(SAMPLE_RSS, "https://systems.example.com/rss.xml")
            store.save_items({item.id: item for item in items})
            kept, unseen = items
            previous = {"decision": "kept", "saved_path": "earlier.md"}
            store.save_feedback({kept.id: previous})
            base = ["reading", "--json", "--state-dir", tmp]
            feed = json.loads(self._run_cli(base)[1])[0]["id"]
            args = [*base, "--feed", feed]

            def result(source, item, status):
                return {
                    "fields": {
                        "status": status,
                        "captures": [{"feed_id": source, "entry_id": item.id}],
                    }
                }

            known = [
                result(feed, kept, "dismissed"),
                result(feed, unseen, "unread"),
                result("other", unseen, "kept"),
            ]
            with patch.object(ft, "reading_records", return_value=known) as remote:
                self.assertEqual(self._run_cli([*args, "--write"])[0], 0)
                remote.assert_called_once_with(None, "list", "--all", "reading")
                self.assertEqual(
                    json.loads(self._run_cli([*args, "--feedback"])[1]), []
                )
                known[1] = result(feed, unseen, "dismissed")
                preview = json.loads(self._run_cli([*args, "--feedback"])[1])
                self.assertEqual([row["id"] for row in preview], [unseen.id])
                self.assertEqual(store.load_feedback(), {kept.id: previous})
                self.assertEqual(self._run_cli([*args, "--feedback", "--write"])[0], 0)
                votes = store.load_feedback()
                self.assertEqual(votes[kept.id], previous)
                self.assertEqual(votes[unseen.id]["decision"], "dismissed")
                self.assertEqual(
                    votes[unseen.id]["tokens"], ft.tokenize(unseen.scoring_text())
                )
                self.assertEqual(
                    json.loads(self._run_cli([*args, "--feedback"])[1]), []
                )

    def test_fetch_preview_decide_save_and_no_overwrite(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            state_dir = root / "state"
            vault_dir = root / "vault"
            rss_file = root / "rss.xml"
            atom_file = root / "atom.xml"
            interests_file = root / "interests.md"

            rss_file.write_text(SAMPLE_RSS, encoding="utf-8")
            atom_file.write_text(SAMPLE_ATOM, encoding="utf-8")
            interests_file.write_text(SAMPLE_INTERESTS, encoding="utf-8")

            # 1. Fetch offline fixtures
            rc, out = self._run_cli(
                [
                    "--state-dir",
                    str(state_dir),
                    "--json",
                    "fetch",
                    "--fixture",
                    str(rss_file),
                    "--fixture",
                    str(atom_file),
                ]
            )
            self.assertEqual(rc, 0)
            fetch_data = json.loads(out)
            self.assertEqual(fetch_data["new"], 4)
            self.assertEqual(fetch_data["total_stored"], 4)

            # 2. Preview ranked items
            rc, out = self._run_cli(
                [
                    "preview",
                    "--state-dir",
                    str(state_dir),
                    "--interests",
                    str(interests_file),
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            ranked = json.loads(out)
            self.assertEqual(len(ranked), 4)
            top_id = ranked[0]["id"]
            bottom_id = ranked[-1]["id"]
            self.assertTrue(len(ranked[0]["why_matched"]) > 0)

            # 3. Decide: keep top, dismiss bottom
            rc, out = self._run_cli(
                [
                    "decide",
                    "--state-dir",
                    str(state_dir),
                    "--keep",
                    top_id,
                    "--dismiss",
                    bottom_id,
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            decided = json.loads(out)
            self.assertEqual(len(decided["recorded"]), 2)

            # Unseen preview should now only have 2 items
            rc, out = self._run_cli(
                ["preview", "--state-dir", str(state_dir), "--json"]
            )
            self.assertEqual(rc, 0)
            self.assertEqual(len(json.loads(out)), 2)

            # 4. Save dry-run writes nothing
            rc, out = self._run_cli(
                [
                    "save",
                    "--state-dir",
                    str(state_dir),
                    "--vault",
                    str(vault_dir),
                    "--dry-run",
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            dry_data = json.loads(out)
            self.assertEqual(len(dry_data["saved"]), 1)
            self.assertFalse((vault_dir / "Inbox").exists())

            # 5. Pre-create a colliding file to verify non-overwrite behavior
            inbox_dir = vault_dir / "Inbox"
            inbox_dir.mkdir(parents=True)
            intended = Path(dry_data["saved"][0]["path"])
            intended.write_text("existing user note\n", encoding="utf-8")

            rc, out = self._run_cli(
                [
                    "save",
                    "--state-dir",
                    str(state_dir),
                    "--vault",
                    str(vault_dir),
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            save_data = json.loads(out)
            self.assertEqual(len(save_data["saved"]), 1)
            actual_path = Path(save_data["saved"][0]["path"])
            self.assertNotEqual(actual_path, intended)
            self.assertEqual(
                intended.read_text(encoding="utf-8"), "existing user note\n"
            )

            note_text = actual_path.read_text(encoding="utf-8")
            self.assertIn("status: inbox", note_text)
            self.assertIn(f'feed_triage_id: "{top_id}"', note_text)

            # 6. Re-running save is idempotent (no duplicate writes)
            rc, out = self._run_cli(
                [
                    "save",
                    "--state-dir",
                    str(state_dir),
                    "--vault",
                    str(vault_dir),
                    "--json",
                ]
            )
            self.assertEqual(rc, 0)
            resave_data = json.loads(out)
            self.assertEqual(len(resave_data["saved"]), 0)

    def test_save_uses_sjel_vault_env(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            state_dir = root / "state"
            vault_dir = root / "vault_env"
            rss_file = root / "rss.xml"
            rss_file.write_text(SAMPLE_RSS, encoding="utf-8")

            self._run_cli(
                ["fetch", "--state-dir", str(state_dir), "--fixture", str(rss_file)]
            )
            _, out = self._run_cli(["preview", "--state-dir", str(state_dir), "--json"])
            item_id = json.loads(out)[0]["id"]
            self._run_cli(["decide", "--state-dir", str(state_dir), "--keep", item_id])

            old_env = os.environ.get("SJEL_VAULT")
            try:
                os.environ["SJEL_VAULT"] = str(vault_dir)
                rc, out = self._run_cli(
                    ["save", "--state-dir", str(state_dir), "--json"]
                )
            finally:
                if old_env is None:
                    os.environ.pop("SJEL_VAULT", None)
                else:
                    os.environ["SJEL_VAULT"] = old_env

            self.assertEqual(rc, 0)
            saved_path = Path(json.loads(out)["saved"][0]["path"])
            self.assertTrue(saved_path.exists())
            self.assertEqual(saved_path.parent, vault_dir / "Inbox")


if __name__ == "__main__":
    unittest.main()
