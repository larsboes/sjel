"""Correct finance data by hand: categories, investment rules, planned steps, typed account values,
the class of a security and the target weights.

`edit apply` checks every change in memory first. Then it writes all files as one change with an undo entry.
"""

import json
import re
import tomllib
from collections import defaultdict
from copy import deepcopy
from dataclasses import replace
from datetime import date
from decimal import Decimal
from pathlib import Path

import accounts_file
import changes
from accounts_file import tables, text
from categorize import _direction, _matches, _uncategorized, fold, key_regex, tokens
from guide import (
    PERCENTS,
    STEP_STATES,
    _load_positions,
    guide_file,
    percent_rule,
)
from importers import BankRow
from ledger_store import load_vault_ledger, replace_files, save_years
from networth import _read_account
from planning import target_weights
from policy import FILE as POLICY_FILE
from rules import ClassificationRule, RulesConfig, classify_row, load_rules_config
from sale_plan import _fields, _number
from targets import class_name, currency, group_name, load_instruments, ter

ZERO = Decimal(0)
CATEGORY = re.compile(
    r"(?:expenses|income|transfers|equity)(?::[^\W_]+(?:[-_][^\W_]+)*)+"
)
# Two words name a merchant. The third only separates merchants that share two words.
KEY_SIZES = (2, 3)
ONLY_THIS = "Change only this payment instead."
ISIN = re.compile(r"[A-Z0-9][A-Z0-9.-]{0,19}")
HEADER = re.compile(r"\s*(\[\[?)([^\[\]]+)\]\]?\s*(?:#.*)?")
VALUE = re.compile(
    r"""(\s*([A-Za-z0-9_-]+|"[^"\\]*")\s*=\s*)("[^"\\]*"|'[^']*'|[^\s#"'\[{]+)(\s*)(#.*)?"""
)


# --- Input values ---------------------------------------------------------------------------


def _amount(value, label, *, places=2, positive=True):
    """Read a decimal from JSON text, so no float touches the money."""
    if not isinstance(value, str) or not re.fullmatch(
        rf"-?[0-9]{{1,12}}(\.[0-9]{{1,{places}}})?", value
    ):
        raise ValueError(
            f'{label} must be text like "12.34" with at most {places} decimals.'
        )
    return _number(Decimal(value) + 0, label, positive)


def _index(value, label):
    if type(value) is not int or value < 0:
        raise ValueError(f"{label} must be a number from 0.")
    return value


def _item(entries, index, what):
    if index >= len(entries):
        raise ValueError(f"The list of {what} changed. Reload it and try again.")
    return entries[index]


def _plain(number):
    return format(number, "f")


def _eur(number):
    """At least two decimals. A price with more keeps them."""
    number = Decimal(number)
    return _plain(number if number.as_tuple().exponent < -2 else number.quantize(Decimal("0.01")))  # fmt: skip


# --- TOML -----------------------------------------------------------------------------------


def _literal(value):
    if isinstance(value, date):
        return value.isoformat()
    if isinstance(value, Decimal):
        return _plain(value.to_integral_value() if value == value.to_integral_value() else value)  # fmt: skip
    # JSON escapes are valid TOML. Only DEL needs an escape in TOML but not in JSON.
    return json.dumps(value, ensure_ascii=False).replace("\x7f", "\\u007f")


def _key(name):
    """A key as TOML writes it. A name with a space needs quotes."""
    return name if re.fullmatch(r"[A-Za-z0-9_-]+", name) else _literal(name)


class TomlFile:
    """Line edits that keep comments and order.

    The line scan is simple on purpose. `_commit` parses the result and compares all data with the
    expected data, so a layout that the scan misreads is refused and never written.
    """

    def __init__(self, path, *, create=False):
        self.path = path
        if not create and not path.exists():
            raise ValueError(f"There is no {path.name} yet. Create it first.")
        self.before = path.read_bytes() if path.exists() else None
        self.text = (self.before or b"").decode("utf-8")
        self.newline = "\r\n" if "\r\n" in self.text else "\n"
        self.data = self._parse(self.text)

    @staticmethod
    def _parse(content):
        return tomllib.loads(content, parse_float=Decimal)

    @property
    def after(self):
        return self.text.encode("utf-8")

    def refuse(self):
        return ValueError(
            f"Sjel cannot edit this layout of {self.path.name} safely. Change it by hand."
        )

    def _lines(self):
        return self.text.splitlines(keepends=True)

    def _commit(self, lines, expected):
        content = "".join(lines)
        try:
            same = self._parse(content) == expected
        except tomllib.TOMLDecodeError:
            same = False
        if not same:
            raise self.refuse()
        self.text, self.data = content, expected

    def _sections(self, lines):
        """Return (name, first line, line after the last content line) for each table."""
        starts = [("", -1)]
        for number, line in enumerate(lines):
            if found := HEADER.fullmatch(line.rstrip("\r\n")):
                starts.append((re.sub(r"\s", "", found[2]), number))
        sections = []
        ends = [start for _, start in starts[1:]] + [len(lines)]
        for (name, start), end in zip(starts, ends):
            # Comments and blank lines above the next header belong to that header.
            while end > start + 1 and lines[end - 1].strip()[:1] in ("", "#"):
                end -= 1
            sections.append((name, start, end))
        return sections

    def _find(self, lines, name, index=0, inner=None, inner_index=0):
        """Find the table `name`, or the table `inner` inside it."""
        seen = inside = -1
        for section in self._sections(lines):
            if section[0] == name:
                seen += 1
                if seen == index and inner is None:
                    return section
            elif seen == index and section[0] == inner:
                inside += 1
                if inside == inner_index:
                    return section
        raise self.refuse()

    def _ended(self, lines):
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += self.newline
        return lines

    def set(self, values, expected, *where):
        """Set keys of one table. A key that already has the value keeps its spelling."""
        self._commit(self._set(self._lines(), values, *where), expected)

    def _set(self, lines, values, *where):
        lines = self._ended(lines)
        for key, value in values.items():
            _, start, end = self._find(lines, *where) if where else self._sections(lines)[0]  # fmt: skip
            for number in range(start + 1, end):
                body = lines[number].rstrip("\r\n")
                found = VALUE.fullmatch(body)
                if not found or found[2] != _key(key):
                    continue
                if self._parse(f"x = {found[3]}")["x"] != value:
                    new, gap = _literal(value), found[4]
                    if found[5]:  # keep the comment in its column
                        gap = " " * max(1, len(found[3]) + len(gap) - len(new))
                    lines[number] = (
                        found[1] + new + gap + (found[5] or "") + lines[number][len(body) :]
                    )  # fmt: skip
                break
            else:
                lines.insert(end, f"{_key(key)} = {_literal(value)}{self.newline}")
        return lines

    def replace_table(self, name, values):
        """Make one table hold exactly these keys. Add the table when the file has none."""
        expected = deepcopy(self.data)
        old = expected.get(name, {})
        expected[name] = values
        lines = self._ended(self._lines())
        if name not in self.data:
            if lines and lines[-1].strip():
                lines.append(self.newline)
            lines.append(f"[{name}]{self.newline}")
        gone = {_key(key) for key in old.keys() - values.keys()}
        _, start, end = self._find(lines, name)
        lines[start + 1 : end] = [
            line
            for line in lines[start + 1 : end]
            if not (found := VALUE.fullmatch(line.rstrip("\r\n")))
            or found[2] not in gone
        ]
        self._commit(self._set(lines, values, name), expected)

    def append(self, name, entry):
        """Add an entry to an array of tables, after its last one."""
        expected = deepcopy(self.data)
        entries = expected.setdefault(name, [])
        if not isinstance(entries, list):
            raise self.refuse()
        entries.append(entry)
        lines = self._ended(self._lines())
        own = [
            index
            for index, section in enumerate(self._sections(lines))
            if section[0] == name or section[0].startswith(name + ".")
        ]
        end = self._sections(lines)[own[-1]][2] if own else len(lines)
        block = [f"[[{name}]]", *(f"{key} = {_literal(value)}" for key, value in entry.items())]  # fmt: skip
        if end and lines[end - 1].strip():
            block.insert(0, "")
        lines[end:end] = [line + self.newline for line in block]
        self._commit(lines, expected)

    def remove(self, name, index):
        """Remove one entry. Comments above it and after it stay."""
        expected = deepcopy(self.data)
        del expected[name][index]
        if not expected[name]:
            del expected[name]
        lines = self._lines()
        _, start, end = self._find(lines, name, index)
        if start == 0 or not lines[start - 1].strip():
            while end < len(lines) and not lines[end].strip():
                end += 1
        del lines[start:end]
        self._commit(lines, expected)


# --- Payments ------------------------------------------------------------------------------


def _load_rules(path):
    if not path.exists():
        return RulesConfig()
    try:
        config = load_rules_config(path)
        for rule in config.rules:
            re.compile(rule.match)
    except (KeyError, TypeError, AttributeError, re.error):
        raise ValueError(
            f"{path.name} has a rule Sjel cannot read. Check it with categorize-suggest."
        ) from None
    return config


class Payments:
    """The ledger rows in memory, with the rule that each merchant would get."""

    def __init__(self, ledger_dir):
        if ledger_dir.is_file():
            raise ValueError("Use a directory for the yearly ledger.")
        self.ledger_dir = ledger_dir
        self.rules_path = ledger_dir / "rules.toml"
        self.original = load_vault_ledger(ledger_dir)
        if any(row.currency != "EUR" for row in self.original):
            raise ValueError("The ledger has non-EUR rows. edit changes EUR rows only.")
        self.rows = list(self.original)
        self.position = {row.source_id: n for n, row in enumerate(self.rows)}
        self.rules_file = None
        self._config = None
        self._words = None
        self._winners, self._found = {}, {}

    @property
    def config(self):
        if self._config is None:
            self._config = _load_rules(self.rules_path)
        return self._config

    def _winner(self, number):
        """Return the first rule that matches a row, as an import would use it."""
        if number not in self._winners:
            row = self.rows[number]
            self._winners[number] = next(
                (rule for rule in self.config.rules if _matches(rule, row)), None
            )
        return self._winners[number]

    def _index_words(self):
        self._words, self._spellings = defaultdict(set), defaultdict(set)
        for number, row in enumerate(self.rows):
            for word in re.findall(r"[^\W_]+", row.description):
                self._words[fold(word)].add(number)
            found = tokens(row.description)
            for size in range(1, min(max(KEY_SIZES), len(found)) + 1):
                key = _direction(row.amount), tuple(norm for norm, _ in found[:size])
                self._spellings[key].add(tuple(raw for _, raw in found[:size]))

    def _key_rule(self, direction, key):
        """Return the rule for a merchant key and the rows it matches."""
        if (direction, key) not in self._found:
            rule = ClassificationRule(
                match=key_regex(self._spellings[direction, key]),
                account="",
                sign=direction,
                name=" ".join(key),
            )
            # Only a row that holds every word can match. This keeps `--all` fast.
            near = set.intersection(*(self._words[word] for word in key))
            self._found[direction, key] = rule, [n for n in sorted(near) if _matches(rule, self.rows[n])]  # fmt: skip
        return self._found[direction, key]

    def merchant(self, number):
        """Return the merchant rule, the rows to change and the categories of its other rows.

        The rule is None when the text names no merchant or its payments have several categories.
        The choice does not depend on the new category, so the count shown before is the count changed.
        """
        if self._words is None:
            self._index_words()
        row = self.rows[number]
        direction = _direction(row.amount)
        names = tuple(norm for norm, _ in tokens(row.description))
        if direction and names:
            for size in sorted({min(size, len(names)) for size in KEY_SIZES}):
                rule, matched = self._key_rule(direction, names[:size])
                used = {
                    self.rows[n].category
                    for n in matched
                    if n != number and not _uncategorized(self.rows[n])
                }
                if number in matched and len(used) <= 1:
                    winner = self._winner(number)
                    members = [
                        n
                        for n in matched
                        if n == number
                        or (_uncategorized(self.rows[n]) and self._winner(n) is winner)
                    ]
                    return rule, members, used
        return None, [number], set()

    def categorize(self, source_id, category, scope):
        if source_id not in self.position:
            raise ValueError("This payment is no longer in the ledger. Reload the list.")  # fmt: skip
        number = self.position[source_id]
        members = [number]
        if scope == "merchant":
            members = self._merchant_scope(number, category)
        old = self.rows[number]
        for n in members:
            self.rows[n] = replace(self.rows[n], category=category)
        return old, [self.rows[n] for n in members]

    def _merchant_scope(self, number, category):
        if category.endswith(":uncategorized"):
            raise ValueError(f"A merchant rule needs a real category. {ONLY_THIS}")
        rule, members, used = self.merchant(number)
        winner = self._winner(number)
        if winner:
            if winner.account.lower() != category:
                raise ValueError(
                    f'The earlier rule "{winner.name}" sorts this payment to '
                    f"{winner.account.lower()}. {ONLY_THIS}"
                )
            return members  # imports already get this category
        if rule is None:
            raise ValueError(f"No safe rule fits this merchant. {ONLY_THIS}")
        if used - {category}:
            raise ValueError(
                f'Other payments of "{rule.name}" have the category {used.pop()}. {ONLY_THIS}'
            )
        rule = replace(rule, account=category)
        config = replace(self.config, rules=[*self.config.rules, rule])
        # An import can fill payee and description, or only one of them.
        texts = [(self.rows[n], self.rows[n].description) for n in members]
        texts.append((self.rows[number], ""))
        for row, payee in texts:
            bank_row = BankRow(0, row.txn_date, payee, row.description, row.amount, row.currency)  # fmt: skip
            if classify_row(bank_row, config)[0] != category:
                raise ValueError(f"The new rule would not win. {ONLY_THIS}")
        if self.rules_file is None:
            self.rules_file = TomlFile(self.rules_path, create=True)
        self.rules_file.append(
            "rules",
            {key: getattr(rule, key) for key in ("name", "match", "account", "sign")},
        )
        self._config = config
        self._winners = {n: rule for n, rule in self._winners.items() if rule}
        return members

    def changed(self):
        """Return the changed row count and the full rows of each year with a change."""
        moved = [new for old, new in zip(self.original, self.rows) if old != new]
        years = {row.txn_date.year: [] for row in moved}
        for row in self.rows:
            if row.txn_date.year in years:
                years[row.txn_date.year].append(row)
        return len(moved), years


def _names(accounts_path):
    """Return the name of each ledger account in accounts.toml."""
    if not accounts_path.exists():
        return {}
    entries = accounts_file.load(accounts_path)[0]["accounts"]
    return {e["ledger"].lower(): e["name"] for e in entries if "ledger" in e}


def payments(ledger_dir, accounts_path, *, every=False):
    book = Payments(ledger_dir)
    names = _names(accounts_path)
    found = []
    for number, row in enumerate(book.rows):
        if not every and not _uncategorized(row):
            continue
        rule, members, _ = book.merchant(number)
        total = sum((book.rows[n].amount for n in members), ZERO)
        entry = {
            "id": row.source_id,
            "date": row.txn_date.isoformat(),
            "description": row.description,
            "account": row.account,
            "account_name": names.get(row.account),
            "amount_eur": _eur(row.amount),
            "category": row.category,
            "uncategorized": _uncategorized(row),
            "merchant": rule and rule.name,
            "same_merchant": {"count": len(members), "total_eur": _eur(total)},
        }
        found.append((row, entry))
    found.sort(key=lambda pair: (pair[0].txn_date, abs(pair[0].amount)), reverse=True)
    if not every:
        found.sort(key=lambda pair: -abs(pair[0].amount))
    return {
        "categories": sorted({row.category for row in book.rows}),
        "payments": [entry for _, entry in found],
    }


# --- Rules, steps and accounts --------------------------------------------------------------


def _check_guide(data):
    """Check the entries that edit shows or changes, and return the loaded positions."""
    for key in ("reserve", "keep"):
        if key in data:
            _fields(data[key], {"eur", "account"}, {"eur", "account"}, key.capitalize())
            _number(data[key]["eur"], f"{key.capitalize()}: eur")
    for name in PERCENTS:
        percent_rule(data, name)
    for number, entry in enumerate(tables(data.get("pending", []), "pending"), 1):
        label = f"Pending {number}"
        _fields(entry, {"name", "eur"}, {"name", "eur"}, label)
        text(entry["name"], f"{label}: name")
        _number(entry["eur"], f"{label}: eur")
    return _load_positions(data.get("positions", []))


def values(guide_path, accounts_path):
    report = {"rules": None, "pending": [], "steps": [], "accounts": []}
    if guide_path.exists():
        data = TomlFile(guide_path).data
        positions = _check_guide(data)
        report["rules"] = {
            **{
                name: _plain(Decimal(data[name])) if name in data else None
                for name in PERCENTS
            },
            "reserve_eur": _eur(data["reserve"]["eur"]) if "reserve" in data else None,
            "keep_eur": _eur(data["keep"]["eur"]) if "keep" in data else None,
        }
        report["pending"] = [
            {"index": n, "name": entry["name"], "amount_eur": _eur(entry["eur"])}
            for n, entry in enumerate(data.get("pending", []))
        ]
        report["steps"] = [
            {
                "position": n,
                "step": m,
                "name": position["name"],
                "when": step["when"],
                "price_eur": _eur(step["price"]),
                "quantity": None if step["quantity"] is None else _plain(step["quantity"]),
                "state": step["state"],
            }
            for n, position in enumerate(positions)
            for m, step in enumerate(position["steps"])
        ]  # fmt: skip
    if accounts_path.exists():
        config, sources = accounts_file.load(accounts_path)
        report["accounts"] = [
            {
                "id": entry["id"],
                "name": entry["name"],
                "value_eur": _eur(_number(entry["value_eur"], entry["id"], False)),
                "as_of": entry["as_of"].isoformat(),
            }
            for entry, source in zip(config["accounts"], sources)
            if source == "value_eur"
        ]
    return report


class Batch:
    """Apply the changes in order to the content in memory, then write once."""

    def __init__(self, ledger_dir, accounts_path, guide_path, today):
        self.ledger_dir, self.today = ledger_dir, today
        self.accounts_path, self.guide_path = accounts_path, guide_path
        self.policy_path = accounts_path.parent / POLICY_FILE
        self._payments = self._guide = self._accounts = self._policy = None
        self.labels = []
        # What each change does, in the words of the owner: {label, before, after, unit}.
        self.preview = []

    @property
    def payments(self):
        self._payments = self._payments or Payments(self.ledger_dir)
        return self._payments

    @property
    def guide(self):
        if self._guide is None:
            self._guide = TomlFile(self.guide_path)
            _check_guide(self._guide.data)
        return self._guide

    @property
    def accounts(self):
        if self._accounts is None:
            self._accounts = TomlFile(self.accounts_path)
            accounts_file.load(self.accounts_path)
        return self._accounts

    def show(self, label, before, after, unit="text", **more):
        """`before` and `after` are text, or None when there is no value."""
        self.preview.append(
            {"label": label, "before": before, "after": after, "unit": unit, **more}
        )

    def category(self, op):
        _fields(op, {"op", "id", "category", "scope"}, {"id", "category", "scope"}, "category")  # fmt: skip
        name = op["category"]
        if not isinstance(name, str) or name != name.lower() or not CATEGORY.fullmatch(name):  # fmt: skip
            raise ValueError("Write the category like expenses:food:groceries. It starts with expenses, income, transfers or equity.")  # fmt: skip
        if op["scope"] not in ("one", "merchant"):
            raise ValueError("scope must be one or merchant.")
        old, rows = self.payments.categorize(text(op["id"], "id"), name, op["scope"])
        self.show(
            old.description,
            old.category,
            name,
            "category",
            count=len(rows),
            total_eur=_eur(sum((row.amount for row in rows), ZERO)),
        )

    def rules(self, op):
        keys = {*PERCENTS, "reserve_eur", "keep_eur"}
        _fields(op, {"op"} | keys, set(), "rules")
        if not keys & set(op):
            raise ValueError("rules: supply at least one value.")
        for name in PERCENTS:
            if name not in op:
                continue
            value = percent_rule({name: _amount(op[name], name)}, name)
            expected = deepcopy(self.guide.data)
            old = expected.get(name)
            label = {"limit_pct": "Limit per company", "band_pp": "Distance from a target"}[name]  # fmt: skip
            self.show(label, None if old is None else _plain(Decimal(old)), _plain(value), "pct")  # fmt: skip
            expected[name] = value
            self.guide.set({name: value}, expected)
        for name in ("reserve", "keep"):
            if f"{name}_eur" not in op:
                continue
            value = _amount(op[f"{name}_eur"], f"{name}_eur")
            expected = deepcopy(self.guide.data)
            if name not in expected:
                raise ValueError(f"{self.guide_path.name} has no [{name}] with an account. Add it by hand first.")  # fmt: skip
            label = {"reserve": "Emergency reserve", "keep": "Kept for card bills"}[name]  # fmt: skip
            self.show(label, _eur(expected[name]["eur"]), _eur(value), "eur")
            expected[name]["eur"] = value
            self.guide.set({"eur": value}, expected, name)
        self.labels.append("Change the rules")

    def pending_add(self, op):
        _fields(op, {"op", "name", "amount_eur"}, {"name", "amount_eur"}, "pending_add")
        name = text(op["name"], "name")
        if not name.isprintable() or len(name) > 100:
            raise ValueError("name must be one line of at most 100 characters.")
        entry = {"name": name, "eur": _amount(op["amount_eur"], "amount_eur")}
        self.guide.append("pending", entry)
        self.show(name, None, _eur(entry["eur"]), "eur")
        self.labels.append("Add a pending charge")

    def pending_remove(self, op):
        _fields(op, {"op", "index", "name"}, {"index", "name"}, "pending_remove")
        index = _index(op["index"], "index")
        entry = _item(self.guide.data.get("pending", []), index, "pending charges")
        if entry["name"] != op["name"]:
            raise ValueError("The list of pending charges changed. Reload it and try again.")  # fmt: skip
        self.guide.remove("pending", index)
        self.show(entry["name"], _eur(entry["eur"]), None, "eur")
        self.labels.append("Remove a pending charge")

    def step(self, op):
        keys = {"price_eur", "quantity", "state"}
        _fields(op, {"op", "position", "step", "name", "when"} | keys, {"position", "step"}, "step")  # fmt: skip
        if not keys & set(op):
            raise ValueError("step: supply at least one value.")
        numbers = _index(op["position"], "position"), _index(op["step"], "step")
        expected = deepcopy(self.guide.data)
        position = _item(expected.get("positions", []), numbers[0], "planned steps")
        step = _item(position.get("steps", []), numbers[1], "planned steps")
        if (
            op.get("name", position["name"].strip()) != position["name"].strip()
            or op.get("when", step["when"]) != step["when"]
        ):
            raise ValueError("The list of planned steps changed. Reload it and try again.")  # fmt: skip
        new = {}
        if "price_eur" in op:
            new["price_eur"] = _amount(op["price_eur"], "price_eur", places=4)
        if "quantity" in op:
            new["quantity"] = _amount(op["quantity"], "quantity", places=8)
        if "state" in op:
            if op["state"] not in STEP_STATES:
                raise ValueError(f"state must be one of {', '.join(STEP_STATES)}.")
            new["state"] = op["state"]
        labels = {"price_eur": "price", "quantity": "quantity", "state": "state"}
        for key, value in new.items():
            old, money = step.get(key, "proposed" if key == "state" else None), key == "price_eur"  # fmt: skip
            write = _eur if money else str if key == "state" else _plain
            self.show(
                f"{position['name'].strip()}, step {numbers[1] + 1}: {labels[key]}",
                None if old is None else write(old if key == "state" else Decimal(old)),
                write(value),
                "eur" if money else "text",
            )
        step.update(new)
        self.guide.set(new, expected, "positions", numbers[0], "positions.steps", numbers[1])  # fmt: skip
        self.labels.append("Change a planned step")

    def account_value(self, op):
        _fields(op, {"op", "id", "value_eur", "as_of"}, {"id", "value_eur", "as_of"}, "account_value")  # fmt: skip
        expected = deepcopy(self.accounts.data)
        index, entry = next(
            ((n, e) for n, e in enumerate(expected["accounts"]) if e["id"] == op["id"]),
            (None, None),
        )
        if entry is None or "value_eur" not in entry:
            raise ValueError("This account has no typed value to change.")
        try:
            day = date.fromisoformat(op["as_of"])
        except (TypeError, ValueError):
            raise ValueError("as_of must be a date like 2026-03-31.") from None
        accounts_file.past_date(day, entry["id"], self.today)
        new = {
            "value_eur": _amount(op["value_eur"], "value_eur", positive=False),
            "as_of": day,
        }
        self.show(entry["name"], _eur(entry["value_eur"]), _eur(new["value_eur"]), "eur")  # fmt: skip
        entry.update(new)
        # networth owns the sign rule for debts.
        _read_account(entry, "value_eur", None, None, None)
        self._accounts.set(new, expected, "accounts", index)
        self.labels.append("Update an account value")

    def instrument(self, op):
        """What a security is: its class, yearly cost, currency, sector and region."""
        keys = {"class", "ter_pct", "currency", "sector", "region"}
        _fields(op, {"op", "isin"} | keys, {"isin"}, "instrument")
        isin = op["isin"]
        if not isinstance(isin, str) or not ISIN.fullmatch(isin):
            raise ValueError("isin must be the ISIN of a holding, in capital letters.")
        if not keys & set(op):
            raise ValueError("instrument: supply at least one value.")
        new = {}
        if "class" in op:
            new["class"] = class_name(op["class"])
        if "ter_pct" in op:
            new["ter_pct"] = ter(_amount(op["ter_pct"], "ter_pct", places=3, positive=False))  # fmt: skip
        if "currency" in op:
            new["currency"] = currency(op["currency"])
        for key in ("sector", "region"):
            if key in op:
                new[key] = group_name(op[key], key)
        entries = self.accounts.data.get("instruments", [])
        load_instruments(entries)
        index = next(
            (n for n, e in enumerate(entries) if e["isin"].strip().upper() == isin),
            None,
        )
        old = {} if index is None else entries[index]
        for key, label in (("class", "Class"), ("ter_pct", "Yearly cost"), ("currency", "Currency"), ("sector", "Sector"), ("region", "Region")):  # fmt: skip
            if key not in new:
                continue
            before, unit = old.get(key), "pct" if key == "ter_pct" else "text"
            write = str if key != "ter_pct" else lambda value: _plain(Decimal(value))
            self.show(label, None if before is None else write(before), write(new[key]), unit, isin=isin)  # fmt: skip
        if index is None:
            self.accounts.append("instruments", {"isin": isin, **new})
        else:
            expected = deepcopy(self.accounts.data)
            expected["instruments"][index].update(new)
            self.accounts.set(new, expected, "instruments", index)
        self.labels.append("Describe a security")

    def targets(self, op):
        """The whole split of the plan. The weights are percent and add up to 100."""
        _fields(op, {"op", "targets"}, {"targets"}, "targets")
        given = op["targets"]
        if not isinstance(given, dict):
            raise ValueError("targets must map each class to its percent.")
        if self._policy is None:
            self._policy = TomlFile(self.policy_path, create=True)
        old = self._policy.data.get("targets", {})
        if not isinstance(old, dict):
            raise self._policy.refuse()
        # A class keeps the spelling that the file has.
        spelling = {name.strip().lower(): name for name in old}
        new = {}
        for name, value in given.items():
            name = class_name(name, "Each class")
            name = spelling.get(name, name)
            if name in new:
                raise ValueError("targets: a class appears twice.")
            new[name] = _amount(value, name, positive=False)
        if sum(new.values()) != 100:
            raise ValueError("The target weights must add up to 100.")
        target_weights(new)
        # A file may write the weights as parts of 1.
        scale = 100 if old and sum(old.values()) == 1 else 1
        for name in [*new, *(key for key in old if key not in new)]:
            before, after = old.get(name), new.get(name)
            self.show(
                f"Target for {name}",
                None if before is None else _plain((Decimal(before) * scale).normalize() + 0),
                None if after is None else _plain(after),
                "pct",
            )  # fmt: skip
        self._policy.replace_table("targets", new)
        self.labels.append("Change the target weights")

    def touched(self):
        """Every path that `write` would change."""
        _, years = self._payments.changed() if self._payments else (0, {})
        paths = [self.ledger_dir / f"{year:04d}.csv" for year in years]
        return paths + [file.path for file in self._changed_files()]

    def _changed_files(self):
        rules_file = self._payments and self._payments.rules_file
        return [
            file
            for file in (rules_file, self._guide, self._accounts, self._policy)
            if file and file.after != (file.before or b"")
        ]

    def summary(self):
        """One line for the list of changes."""
        rows = self._payments.changed()[0] if self._payments else 0
        labels = list(dict.fromkeys(self.labels))
        if rows:
            labels.insert(0, f"Categorize {rows} payment{'s' if rows > 1 else ''}")
        elif self._payments and self._payments.rules_file:
            labels.insert(0, "Add a merchant rule")
        rest = [label[:1].lower() + label[1:] for label in labels[1:]]
        return ", ".join(labels[:1] + rest)

    def write(self, kind="edit", done=None):
        """Save everything as one change. `done` is a file that the change uses up."""
        rows, years = self._payments.changed() if self._payments else (0, {})
        rules_file = self._payments and self._payments.rules_file
        files = self._changed_files()
        added = 0
        if rules_file:
            old = rules_file._parse((rules_file.before or b"").decode("utf-8"))
            added = len(rules_file.data["rules"]) - len(old.get("rules", []))
        paths = self.touched() + ([done] if done else [])
        change_id = None
        if paths:
            with changes.recorded(kind, self.summary(), paths) as change:
                if years:
                    save_years(self.ledger_dir, self._payments.original, years)
                replace_files({file.path: (file.before, file.after) for file in files})
                if done:
                    done.unlink()
            change_id = change["id"]
        return {"change_id": change_id, "changed_rows": rows, "added_rules": added}


OPS = {
    "category": Batch.category,
    "rules": Batch.rules,
    "pending_add": Batch.pending_add,
    "pending_remove": Batch.pending_remove,
    "step": Batch.step,
    "account_value": Batch.account_value,
    "instrument": Batch.instrument,
    "targets": Batch.targets,
}


def prepare(ops, ledger_dir, accounts_path, guide_path, today):
    """Check every change in memory. Nothing is saved until `write`."""
    if not isinstance(ops, list) or not ops:
        raise ValueError("changes must be a list with at least one change.")
    batch = Batch(ledger_dir, accounts_path, guide_path, today)
    for number, op in enumerate(ops, 1):
        try:
            name = op.get("op") if isinstance(op, dict) else None
            if not isinstance(name, str) or name not in OPS:
                raise ValueError(f"op must be one of {', '.join(OPS)}.")
            OPS[name](batch, op)
        except ValueError as exc:
            if len(ops) == 1:
                raise
            raise ValueError(f"Change {number}: {exc} Nothing was saved.") from exc
    return batch


def apply(request, ledger_dir, accounts_path, guide_path, today):
    _fields(request, {"changes"}, {"changes"}, "Input")
    return prepare(
        request["changes"], ledger_dir, accounts_path, guide_path, today
    ).write()


# --- Command -------------------------------------------------------------------------------


def add_parser(sub, parents):
    parser = sub.add_parser(
        "edit",
        help="Correct categories, rules, planned steps, account values, classes and target weights, with undo",
    )
    actions = parser.add_subparsers(dest="edit_command", required=True)
    p_pay = actions.add_parser(
        "payments", parents=parents, help="List payments without a category"
    )
    p_pay.add_argument("--all", action="store_true", help="List every payment")
    p_values = actions.add_parser(
        "values", parents=parents, help="List the other values that edit can change"
    )
    p_apply = actions.add_parser(
        "apply", parents=parents, help="Save a list of changes, all or none"
    )
    p_apply.add_argument("--input", required=True, help="JSON file with the changes")
    actions.add_parser("history", parents=parents, help="List the newest saved changes")
    p_undo = actions.add_parser(
        "undo", parents=parents, help="Take the newest change back"
    )
    p_undo.add_argument("change_id", help="ID from edit history")
    for command in (p_pay, p_values, p_apply):
        command.add_argument(
            "--ledger-dir",
            help="Ledger directory holding YYYY.csv (default: $SJEL_FINANCE_DATA, else the Sjel data folder)",
        )
    for command in (p_values, p_apply):
        command.add_argument(
            "--accounts",
            help="Accounts file (default: accounts.toml in the ledger directory)",
        )
        command.add_argument(
            "--guide", help="Rules file (default: guide.toml beside the accounts file)"
        )


def _run(args):
    if args.edit_command == "history":
        return {"changes": changes.history()}
    if args.edit_command == "undo":
        return changes.undo(args.change_id)
    if args.edit_command == "payments":
        args.accounts = None
        return payments(*accounts_file.paths(args), every=args.all)
    ledger_dir, accounts = accounts_file.paths(args)
    guide = guide_file(args, accounts)
    if args.edit_command == "values":
        return values(guide, accounts)
    try:
        request = json.loads(Path(args.input).expanduser().read_text(encoding="utf-8"))
    except ValueError:
        raise ValueError("The input file is not valid JSON.") from None
    return apply(request, ledger_dir, accounts, guide, date.today())


def _render(command, report):
    if command == "payments":
        return "\n".join(
            f"{row['date']}  {row['amount_eur']:>12}  {row['category']}  {row['description']}"
            for row in report["payments"]
        )
    if command == "history":
        return "\n".join(
            f"{row['id']}  {row['label']}{' (undone)' if row['undone'] else ''}"
            for row in report["changes"]
        )
    if command == "undo":
        return f"Undone: {report['label']}"
    if command == "apply":
        return (
            f"Changed {report['changed_rows']} payments and added {report['added_rules']} rules. "
            f"Change: {report['change_id'] or 'none'}"
        )
    return json.dumps(report, indent=2, ensure_ascii=False)


def cmd_edit(args):
    report = _run(args)
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(_render(args.edit_command, report))
    return 0
