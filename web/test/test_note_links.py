"""The links that `record links` finds in invented notes."""

import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from note_links import links_in  # noqa: E402

BOOKMARKS = """---
type: reference
---

# Links

Read [the intro](https://intro.example/) first.

## Boats

- [\\[Draft\\] Knots | part 1](<https://blog.example/knots_(easy)>)
- [Harbour](https://harbour.example/?a=1) and ![a picture](https://harbour.example/a.png)
- [Harbour again](https://harbour.example/?a=1)
- [Another note](Other.md)
"""
REEL = """---
type: reel
summary: "Fold a \\"paper\\" boat"
categories:
  - "[[Reels]]"
topic: Boats
source: "https://www.instagram.com/reel/Example0001/"
captured: "2026-01-02"
status: rewatch
---

[Reel](https://www.instagram.com/reel/Example0001/)
"""


class NoteLinksTests(unittest.TestCase):
    def read(self, text: str) -> list[dict]:
        with tempfile.TemporaryDirectory() as folder:
            note = Path(folder) / "Note.md"
            note.write_text(text, encoding="utf-8")
            return links_in(note, "Bookmarks", "2026-03-04")

    def test_each_link_of_a_list_counts_once_with_its_heading(self):
        found = self.read(BOOKMARKS)
        self.assertEqual(
            [
                (one["name"], one["values"]["url"], one["values"].get("reason"))
                for one in found
            ],
            [
                ("the intro", "https://intro.example/", None),
                (
                    "[Draft] Knots | part 1",
                    "https://blog.example/knots_(easy)",
                    "Boats",
                ),
                ("Harbour", "https://harbour.example/?a=1", "Boats"),
            ],
        )
        self.assertEqual(found[0]["values"]["saved_at"], "2026-03-04")
        self.assertEqual(found, self.read(BOOKMARKS))

    def test_a_reel_note_is_one_link_with_its_day_topic_and_state(self):
        (found,) = self.read(REEL)
        self.assertEqual(found["name"], 'Fold a "paper" boat')
        self.assertEqual(
            found["values"],
            {
                "url": "https://www.instagram.com/reel/Example0001/",
                "source": "iPhone",
                "reason": "Boats",
                "saved_at": "2026-01-02",
                "status": "kept",
            },
        )
        self.assertEqual(self.read(REEL.replace("source: ", "other: ")), [])


if __name__ == "__main__":
    unittest.main()
