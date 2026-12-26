"""Suggest categorization rules from categorized ledger rows. Read-only: the owner reviews and appends."""

import json
import math
import re
import unicodedata
from collections import Counter, defaultdict
from decimal import Decimal
from pathlib import Path

from ledger_store import default_ledger_dir, load_vault_ledger
from rules import ClassificationRule, load_rules_config, rule_matches

MAX_KEY_WORDS = 3
MIN_HINT_SCORE = 0.5
# Card processors put the merchant after "<processor> *".
PROCESSOR_RE = re.compile(
    r"^\s*(?:paypal|sum\s*up|sq|iz|izettle|zettle|ztl)\s*\*\s*", re.IGNORECASE
)
# Legal forms, web noise and card-terminal words carry no merchant identity.
STOPWORDS = frozenset(
    "ag bv co com de eg ev eu gmbh inc kg lsv ltd llc net ohg org sa sarl se srl ug www "
    "visa mastercard sagt danke".split()
)
_NOISE = r"\w*\d\w*|\w|" + "|".join(sorted(STOPWORDS))
_JOIN = rf"[\W_]+(?:(?:{_NOISE})[\W_]+)*?"
_DIAERESIS = "\u0308"


def fold(text):
    """Casefold, spell umlauts out and drop accents, so ZÜRICH, Zuerich and zürich agree."""
    decomposed = unicodedata.normalize("NFKD", text.casefold())
    return "".join(
        "e" if c == _DIAERESIS else c
        for c in decomposed
        if c == _DIAERESIS or not unicodedata.combining(c)
    )


def tokens(description):
    """Return (normalized, raw) merchant tokens from the first description segment."""
    segment = PROCESSOR_RE.sub("", description.split(" · ", 1)[0])
    out = []
    for raw in re.findall(r"[^\W_]+", segment):
        norm = fold(raw)
        if len(norm) < 2 or any(c.isdigit() for c in norm) or norm in STOPWORDS:
            continue
        out.append(
            (norm, raw.lower())
        )  # lower(), not casefold(): IGNORECASE does not match ß with ss
    return out


def merchant_key(description, size=MAX_KEY_WORDS):
    return " ".join(norm for norm, _ in tokens(description)[:size])


def key_regex(variants):
    """Build a regex from the raw spellings seen at each key position."""
    parts = []
    for position in zip(*variants):
        spellings = sorted(set(position))
        escaped = [re.escape(s) for s in spellings]
        parts.append(
            escaped[0] if len(escaped) == 1 else "(?:" + "|".join(escaped) + ")"
        )
    return r"\b" + _JOIN.join(parts) + r"\b"


def _direction(amount):
    return "debit" if amount < 0 else "credit" if amount > 0 else None


def _uncategorized(row):
    return row.category.endswith(":uncategorized")


def _matches(rule, row):
    return rule_matches(rule, row.description, row.description, row.amount)


def _money(rows):
    return f"{sum((r.amount for r in rows), Decimal(0)):.2f}"


def _hint(row, docs, idf, unseen):
    """Weighted token overlap with the closest categorized description of the same sign."""
    mine = {norm for norm, _ in tokens(row.description)}
    if not mine:
        return None
    best, cats = 0.0, set()
    for direction, theirs, category in docs:
        if direction != _direction(row.amount) or not mine & theirs:
            continue
        shared = sum(idf.get(t, unseen) for t in mine & theirs)
        score = shared / sum(idf.get(t, unseen) for t in mine | theirs)
        if score > best + 1e-9:
            best, cats = score, {category}
        elif abs(score - best) <= 1e-9:
            cats.add(category)
    return (
        (cats.pop(), round(best, 2))
        if best >= MIN_HINT_SCORE and len(cats) == 1
        else None
    )


def check_rules(rows, rules):
    """Report invalid, dead and shadowed rules, and rules that disagree with categorized rows."""
    invalid, usable = [], []
    for rule in rules:
        try:
            re.compile(rule.match)
            usable.append(rule)
        except re.error as exc:
            invalid.append({"name": rule.name, "error": str(exc)})
    hits, wins, shadowed_by = Counter(), Counter(), defaultdict(Counter)
    disagree, pending = defaultdict(Counter), Counter()
    for row in rows:
        matched = [i for i, rule in enumerate(usable) if _matches(rule, row)]
        if not matched:
            continue
        winner = usable[matched[0]]
        wins[matched[0]] += 1
        for i in matched:
            hits[i] += 1
            if i != matched[0]:
                shadowed_by[i][winner.name] += 1
        if _uncategorized(row):
            pending[matched[0]] += 1
        elif winner.account.lower() != row.category:
            disagree[matched[0]][row.category] += 1
    return {
        "rules": len(rules),
        "invalid": invalid,
        "dead": [rule.name for i, rule in enumerate(usable) if not hits[i]],
        "shadowed": [
            {"name": rule.name, "matches": hits[i], "by": dict(shadowed_by[i])}
            for i, rule in enumerate(usable)
            if hits[i] and not wins[i]
        ],
        "disagreeing": [
            {
                "name": rule.name,
                "account": rule.account.lower(),
                "rows": sum(disagree[i].values()),
                "categories": dict(disagree[i]),
            }
            for i, rule in enumerate(usable)
            if disagree[i]
        ],
        "pending_uncategorized": sum(pending.values()),
    }


def suggest(rows, rules=(), *, year=None, min_support=2, top=15):
    """Propose one rule per merchant key. Only unanimous, verified keys reach `high` confidence."""
    history = [r for r in rows if not _uncategorized(r)]
    targets = [
        r
        for r in rows
        if _uncategorized(r) and (year is None or r.txn_date.year == year)
    ]
    usable = [rule for rule in rules if _compiles(rule.match)]
    pending = [r for r in targets if any(_matches(rule, r) for rule in usable)]
    open_rows = [r for r in targets if not any(_matches(rule, r) for rule in usable)]

    index, spellings = defaultdict(Counter), defaultdict(set)
    for row in history:
        toks = tokens(row.description)
        for k in range(1, min(MAX_KEY_WORDS, len(toks)) + 1):
            key = (_direction(row.amount), tuple(n for n, _ in toks[:k]))
            index[key][row.category] += 1
            spellings[key].add(tuple(raw for _, raw in toks[:k]))

    groups, conflicts, leftovers = defaultdict(list), defaultdict(list), []
    for row in open_rows:
        toks, direction = tokens(row.description), _direction(row.amount)
        norms = tuple(n for n, _ in toks)
        # A first word of two letters is often a terminal code (SP, LS). Keep it with its neighbour.
        floor = 2 if norms and len(norms[0]) <= 2 and len(norms) >= 2 else 1
        found = next(
            (
                k
                for k in range(min(MAX_KEY_WORDS, len(norms)), floor - 1, -1)
                if direction and (direction, norms[:k]) in index
            ),
            0,
        )
        if not found:
            leftovers.append(row)
            continue
        cats = index[direction, norms[:found]]
        if len(cats) > 1:
            conflicts[direction, norms[:found]].append(row)
            continue
        (category,) = cats
        # Widen the key while history still agrees. Widen to one word only if it has 4 letters or more.
        floor = max(floor, 1 if len(norms[0]) >= 4 else min(2, found))
        size = found
        while size > floor and set(index.get((direction, norms[: size - 1]), ())) == {
            category
        }:
            size -= 1
        groups[direction, norms[:size], category].append(row)
        spellings[direction, norms[:size]].add(tuple(raw for _, raw in toks[:size]))

    proposals = []
    for (direction, key, category), covered in groups.items():
        rule = ClassificationRule(
            match=key_regex(spellings[direction, key]),
            account=category,
            sign=direction,
            name=f"suggested: {' '.join(key)}",
        )
        agree = sum(1 for h in history if _matches(rule, h) and h.category == category)
        clash = sum(1 for h in history if _matches(rule, h) and h.category != category)
        missed = sum(1 for r in covered if not _matches(rule, r))
        support = index[direction, key][category]
        reasons = [
            text
            for failed, text in (
                (support < min_support, f"support {support} < {min_support}"),
                (clash, f"regex matches {clash} rows of other categories"),
                (missed, f"regex misses {missed} grouped rows"),
            )
            if failed
        ]
        proposals.append(
            {
                "key": " ".join(key),
                "category": category,
                "sign": direction,
                "rows": len(covered),
                "total_eur": _money(covered),
                "confidence": "review" if reasons else "high",
                "support": support,
                "history_agree": agree,
                "history_disagree": clash,
                "reasons": reasons,
                "rule": rule,
                "covered": covered,
            }
        )
    proposals.sort(key=lambda p: (-p["rows"], -abs(Decimal(p["total_eur"])), p["key"]))

    emitted = [p["rule"] for p in proposals if p["confidence"] == "high"]
    resolved = [r for r in open_rows if any(_matches(rule, r) for rule in emitted)]
    resolved_ids = {r.source_id for r in resolved}

    docs = {
        (
            _direction(h.amount),
            frozenset(n for n, _ in tokens(h.description)),
            h.category,
        )
        for h in history
    }
    docs = [d for d in docs if d[0] and d[1]]
    df = Counter(t for _, toks, _ in docs for t in toks)
    idf = {t: math.log((len(docs) + 1) / (n + 1)) + 1 for t, n in df.items()}
    unseen = math.log(len(docs) + 1) + 1
    hints = defaultdict(list)
    for row in leftovers:
        found = _hint(row, docs, idf, unseen)
        if found:
            hints[merchant_key(row.description), found[0], found[1]].append(row)

    unresolved = defaultdict(list)
    for row in open_rows:
        if row.source_id not in resolved_ids:
            unresolved[merchant_key(row.description, 2) or row.description[:24]].append(
                row
            )

    return {
        "ledger_rows": len(rows),
        "history_rows": len(history),
        "year": year,
        "uncategorized": len(targets),
        "already_matched_by_rules": len(pending),
        "open": len(open_rows),
        "min_support": min_support,
        "proposals": proposals,
        "high_confidence_rules": len(emitted),
        "resolved_by_high_rules": len(resolved),
        "conflicts": sorted(
            (
                {
                    "key": " ".join(key),
                    "sign": direction,
                    "rows": len(covered),
                    "total_eur": _money(covered),
                    "categories": dict(index[direction, key].most_common()),
                }
                for (direction, key), covered in conflicts.items()
            ),
            key=lambda c: (-c["rows"], c["key"]),
        ),
        "hints": sorted(
            (
                {
                    "key": key,
                    "category": category,
                    "score": score,
                    "rows": len(covered),
                    "total_eur": _money(covered),
                }
                for (key, category, score), covered in hints.items()
            ),
            key=lambda h: (-h["rows"], h["key"]),
        ),
        "unresolved": sorted(
            (
                {
                    "key": key,
                    "rows": len(covered),
                    "total_eur": _money(covered),
                    "match": key_regex(
                        {
                            tuple(raw for _, raw in tokens(r.description)[:2])
                            for r in covered
                        }
                    )
                    if tokens(covered[0].description)
                    else None,
                }
                for key, covered in unresolved.items()
            ),
            key=lambda u: (-abs(Decimal(u["total_eur"])), u["key"]),
        )[:top],
        "rules_check": check_rules(rows, list(rules)) if rules else None,
    }


def _compiles(pattern):
    try:
        re.compile(pattern)
        return True
    except re.error:
        return False


def rules_toml(report):
    """Render high-confidence proposals in the rules.toml format that load_rules_config reads.

    Repeated unresolved merchants follow as commented-out templates without an account.
    """
    blocks = []
    for p in report["proposals"]:
        if p["confidence"] != "high":
            continue
        rule = p["rule"]
        blocks.append(
            f"# {p['rows']} rows, {p['total_eur']} EUR, {p['support']} agreeing history rows\n"
            "[[rules]]\n"
            f"name = {json.dumps(rule.name, ensure_ascii=False)}\n"
            f"match = {json.dumps(rule.match, ensure_ascii=False)}\n"
            f"account = {json.dumps(rule.account, ensure_ascii=False)}\n"
            f"sign = {json.dumps(rule.sign)}\n"
        )
    for u in report["unresolved"]:
        if u["rows"] < 2 or not u["match"]:
            continue
        blocks.append(
            f"# Unresolved: {u['rows']} rows, {u['total_eur']} EUR. Choose an account, then uncomment.\n"
            "# [[rules]]\n"
            f"# name = {json.dumps(u['key'], ensure_ascii=False)}\n"
            f"# match = {json.dumps(u['match'], ensure_ascii=False)}\n"
            '# account = ""\n'
        )
    return "\n".join(blocks)


def _public(report):
    out = dict(report)
    out["proposals"] = [
        {k: v for k, v in p.items() if k not in {"rule", "covered"}}
        | {"match": p["rule"].match}
        for p in report["proposals"]
    ]
    return out


def _table(headers, rows, numeric=()):
    widths = [
        max([len(h)] + [len(str(r[i])) for r in rows]) for i, h in enumerate(headers)
    ]

    def line(cells):
        return (
            "  "
            + "  ".join(
                str(c).rjust(w) if i in numeric else str(c).ljust(w)
                for i, (c, w) in enumerate(zip(cells, widths))
            ).rstrip()
        )

    return [line(headers)] + [line(r) for r in rows]


def _clip(text, width=32):
    return text if len(text) <= width else text[: width - 1] + "…"


def render(report):
    scope = f"year {report['year']}" if report["year"] else "all years"
    lines = [
        f"Categorize suggestions ({scope}). Read-only. Learned from {report['history_rows']} categorized rows.",
        f"Uncategorized: {report['uncategorized']} rows. Existing rules already match "
        f"{report['already_matched_by_rules']}. Open: {report['open']}.",
        f"High-confidence rules: {report['high_confidence_rules']}. "
        f"They resolve {report['resolved_by_high_rules']} of {report['open']} open rows.",
    ]
    if report["proposals"]:
        lines += ["", "Proposed rules (merchant key -> category):"]
        lines += _table(
            ("Key", "Category", "Rows", "EUR", "Support", "Confidence"),
            [
                (
                    _clip(p["key"]),
                    p["category"],
                    p["rows"],
                    p["total_eur"],
                    p["support"],
                    p["confidence"]
                    + (f" ({'; '.join(p['reasons'])})" if p["reasons"] else ""),
                )
                for p in report["proposals"]
            ],
            numeric={2, 3, 4},
        )
    if report["conflicts"]:
        lines += ["", "Ambiguous keys, not guessed:"]
        lines += _table(
            ("Key", "Rows", "EUR", "History categories"),
            [
                (
                    _clip(c["key"]),
                    c["rows"],
                    c["total_eur"],
                    ", ".join(f"{k} {n}" for k, n in c["categories"].items()),
                )
                for c in report["conflicts"]
            ],
            numeric={1, 2},
        )
    if report["hints"]:
        lines += ["", "Token-overlap hints, low confidence, never emitted:"]
        lines += _table(
            ("Key", "Category", "Score", "Rows", "EUR"),
            [
                (
                    _clip(h["key"]),
                    h["category"],
                    f"{h['score']:.2f}",
                    h["rows"],
                    h["total_eur"],
                )
                for h in report["hints"]
            ],
            numeric={2, 3, 4},
        )
    if report["unresolved"]:
        lines += ["", "Largest merchants without a high-confidence rule:"]
        lines += _table(
            ("Key", "Rows", "EUR"),
            [
                (_clip(u["key"]), u["rows"], u["total_eur"])
                for u in report["unresolved"]
            ],
            numeric={1, 2},
        )
    check = report["rules_check"]
    if check:
        lines += [
            "",
            f"Rules check ({check['rules']} rules, {check['pending_uncategorized']} uncategorized rows "
            "already matched; run recategorize --apply):",
        ]
        lines += [f"  invalid  {r['name']}: {r['error']}" for r in check["invalid"]]
        lines += [f"  dead     {name}: matches no ledger row" for name in check["dead"]]
        lines += [
            f"  shadowed {r['name']}: every match goes to {', '.join(r['by'])}"
            for r in check["shadowed"]
        ]
        lines += [
            f"  disagree {r['name']} ({r['account']}): {r['rows']} categorized rows say "
            + ", ".join(f"{k} {n}" for k, n in r["categories"].items())
            for r in check["disagreeing"]
        ]
        if not (
            check["invalid"]
            or check["dead"]
            or check["shadowed"]
            or check["disagreeing"]
        ):
            lines.append("  No problems found.")
    lines += ["", "Add --emit-rules to print the high-confidence rules as TOML."]
    return "\n".join(lines)


def add_parser(sub, parents):
    p = sub.add_parser(
        "categorize-suggest",
        parents=parents,
        help="Propose rules for uncategorized ledger rows from categorized history (read-only)",
    )
    p.add_argument(
        "--ledger-dir",
        help="Ledger directory holding YYYY.csv (default: $SJEL_FINANCE_DATA, else the Sjel data folder)",
    )
    p.add_argument(
        "--year",
        type=int,
        help="Suggest for one year's uncategorized rows. History always uses all years.",
    )
    p.add_argument(
        "--rules",
        help="Rules file to check and to skip rows it already matches (default: rules.toml in the ledger directory)",
    )
    p.add_argument(
        "--min-support",
        type=int,
        default=2,
        help="Agreeing history rows needed for high confidence (default: 2)",
    )
    p.add_argument(
        "--top", type=int, default=15, help="Unresolved merchants to list (default: 15)"
    )
    p.add_argument(
        "--emit-rules",
        action="store_true",
        help="Print high-confidence proposals as [[rules]] TOML",
    )


def cmd_categorize_suggest(args):
    ledger_dir = (
        Path(args.ledger_dir).expanduser() if args.ledger_dir else default_ledger_dir()
    )
    directory = ledger_dir.parent if ledger_dir.is_file() else ledger_dir
    rules_path = (
        Path(args.rules).expanduser() if args.rules else directory / "rules.toml"
    )
    rules = (
        load_rules_config(rules_path).rules
        if args.rules or rules_path.is_file()
        else []
    )
    report = suggest(
        load_vault_ledger(ledger_dir),
        rules,
        year=args.year,
        min_support=args.min_support,
        top=args.top,
    )
    report["rules_file"] = str(rules_path) if rules else None
    if args.json:
        public = _public(report)
        if args.emit_rules:
            public["rules_toml"] = rules_toml(report)
        print(json.dumps(public, indent=2, ensure_ascii=False))
    elif args.emit_rules:
        print(rules_toml(report))
    else:
        print(render(report))
    return 0
