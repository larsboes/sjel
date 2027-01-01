"""Compare what exists with the rules that the owner wrote: targets, limit, reserve, price steps,
review date and exemption orders.

It recommends nothing. Each figure comes from the report that owns it. Old or incomplete data gives
"unknown", never "ok". A limit that is reached exactly still holds, except for a price step.
"""

import json
import sys
from datetime import date
from decimal import Decimal

import accounts_file
from guide import STALE_DAYS as PRICE_DAYS
from guide import guide, guide_file, live_market
from networth import net_worth, securities_gaps
from overview import STALE_DAYS, Paint, use_color
from policy import policy_beside
from risk import risk
from targets import all_classed, targets
from tax_year import tax_year

# "reached" needs a look, "near" does soon, "unknown" cannot be judged.
STATES = ("reached", "unknown", "near", "ok")
LABELS = {
    "reached": "Needs a look",
    "unknown": "Cannot say",
    "near": "Soon",
    "ok": "Within",
}
WEEK = 7
NEAR_ORDER_PCT = 90
NEAR_REVIEW_DAYS = 30
# What the owner can set, and where.
SETTINGS = {
    "targets": ("How to split your securities between classes", "policy.toml, [targets]"),
    "band_pp": ("How far a class may move away from its target", "guide.toml, band_pp"),
    "limit_pct": ("The largest share of one company", "guide.toml, limit_pct"),
    "steps": ("Prices at which you want to look again", "guide.toml, [[positions.steps]]"),
    "reserve": ("Your emergency reserve", "guide.toml, [reserve]"),
    "review_by": ("When to look at the plan again", "policy.toml, review_by"),
    "allowance_eur": ("Your annual tax allowance", "accounts.toml, allowance_eur"),
    "tax": ("Your exemption orders", "accounts.toml, [[tax]]"),
}  # fmt: skip


def _row(kind, state, rule, unit, value=None, limit=None, **more):
    """`rule` holds the text {limit}, so each reader writes the figure in its own format."""
    return {
        "kind": kind,
        "state": state,
        "rule": rule,
        "unit": unit,
        "value": value,
        "limit": limit,
        "company": None,
        "since": None,  # a day, or the first day of a week for a price step
        "since_or_earlier": False,
        "note": None,
    } | more


def _joined(texts):
    return " ".join(texts) or None


def _drift_text(drift, limit):
    """Show enough digits to keep the value on the correct side of the limit."""
    side = abs(drift).compare(limit)
    places = 1
    while abs(shown := round(drift, places)).compare(limit) != side:
        places += 1
    return f"{shown:+f}" if shown else "0.0"


def _classes(mix, band, gaps):
    """One row per class. A class outside the plan has the target 0."""
    rows = []
    if Decimal(mix["securities_eur"]) and not all_classed(mix):
        gaps = [*gaps, f"{mix['unmapped_pct']}% of the securities have no class."]
    for item in mix["classes"]:
        drift, target = item["drift_pp"], item["target_pct"]
        state = "unknown"
        if drift is not None:
            value, limit = Decimal(drift), Decimal(band)
            if not gaps:
                state = "reached" if abs(value) > limit else "ok"
            drift = _drift_text(value, limit)
        name = item["name"][:1].upper() + item["name"][1:]
        rule = f"{name} at most {{limit}} away from your target of {target.removesuffix('.0')}%"
        rows.append(
            _row("band", state, rule, "pp", drift, band, note=_joined(gaps) or (None if drift else "There are no securities."))
        )  # fmt: skip
    return rows


def _companies(guided, exposure, worth):
    """One row for each company over the limit, or one row for all of them."""
    limit = guided["limit_pct"]
    # An old cash account says nothing about the share of a company.
    cash = {gap["text"] for gap in worth["gaps"]} - set(securities_gaps(worth))
    gaps = [gap["text"] for gap in exposure["gaps"] if gap["text"] not in cash]
    if over := guided["over_limit"]:
        state = "unknown" if gaps else "reached"
        return [
            _row(
                "company",
                state,
                f"{item['company']} at most {{limit}} of your securities",
                "pct",
                item["exposure_pct"],
                limit,
                company=item["company"],
                note=_joined(gaps),
            )
            for item in over
        ]
    largest = next((row for row in exposure["companies"] if not row["fund"]), None)
    if not exposure["companies"]:
        gaps = gaps or ["There are no positions."]
    note = _joined(gaps) or (f"The largest is {largest['name']}." if largest else None)
    return [
        _row(
            "company",
            "unknown" if gaps else "ok",
            "Each company at most {limit} of your securities",
            "pct",
            largest and largest["exposure_pct"],
            limit,
            company=largest and largest["name"],
            note=note,
        )
    ]


def _step_note(step, today):
    """Why this price cannot decide, or None."""
    if step["reached"] is None:
        return "There is no price."
    if step["seen_on"] is None:
        return "The price has no date."
    days = (today - date.fromisoformat(step["seen_on"])).days
    if days > PRICE_DAYS + (WEEK if step["when"] == "below" else 0):
        return f"The price is from {step['seen_on']}."
    return None


def _steps(guided, today):
    rows = []
    for position in guided["positions"]:
        # A certificate follows the price of its share.
        name = position["chart"]["name"]
        for step in position["steps"]:
            if step["state"] == "done":
                continue
            note = _step_note(step, today)
            state = "unknown" if note else "reached" if step["reached"] else "ok"
            wording = "at or above" if step["when"] == "above" else "closes a week at or below"  # fmt: skip
            rows.append(
                _row(
                    "step",
                    state,
                    f"{name} {wording} {{limit}}",
                    "eur",
                    step["seen_eur"],
                    step["price_eur"],
                    company=position["company"],
                    since=step["since"] if state == "reached" else None,
                    since_or_earlier=step["since_or_earlier"],
                    note=note or step["note"],
                )
            )
    return rows


def _reserves(money):
    rows = []
    for key, purpose in (("reserve", "in reserve"), ("keep", "for card bills")):
        if not (rule := money and money[key]):
            continue
        note = None
        if rule["have_eur"] is None:
            note = f"{rule['account']} has no value."
        elif rule["stale"]:
            note = f"The value of {rule['account']} is old."
        state = "unknown" if note else "reached" if Decimal(rule["missing_eur"]) else "ok"  # fmt: skip
        text = f"At least {{limit}} {purpose}, in {rule['account']}"
        rows.append(_row("reserve", state, text, "eur", rule["have_eur"], rule["target_eur"], note=note))  # fmt: skip
    return rows


def _review(day, today):
    text = "Look at the plan again by {limit}"
    if type(day) is not date:
        return _row("review", "unknown", text, "date", note="review_by is not a date.")
    left = (day - today).days
    state = "reached" if left < 0 else "near" if left <= NEAR_REVIEW_DAYS else "ok"
    since = day.isoformat() if left < 0 else None
    return _row("review", state, text, "date", limit=day.isoformat(), since=since)


def _orders(tax, today):
    """One row for each exemption order, and one for all of them together."""
    year, rows, unknown, any_old = tax["year"], [], False, False
    for item in tax["institutions"]:
        text = f"{item['name']}: income in {year} within the exemption order of {{limit}}"  # fmt: skip
        if item["order_eur"] is None:
            # The gap about the order comes after the one about the income.
            own = [g["text"] for g in tax["gaps"] if g["institution"] == item["name"]]
            text = f"{item['name']}: income in {year} within the exemption order"
            rows.append(
                _row(
                    "order",
                    "unknown",
                    text,
                    "eur",
                    note=own[-1].removeprefix(f"{item['name']}: "),
                )
            )
            unknown = True
            continue
        order, used = Decimal(item["order_eur"]), Decimal(item["used_eur"])
        old = (today - date.fromisoformat(item["status_as_of"])).days > STALE_DAYS
        any_old |= old
        if not order:
            continue
        state = (
            "unknown" if old
            else "reached" if used >= order
            else "near" if used * 100 >= order * NEAR_ORDER_PCT
            else "ok"
        )  # fmt: skip
        note = f"The status is from {item['status_as_of']}." if old else None
        rows.append(_row("order", state, text, "eur", item["used_eur"], item["order_eur"], note=note))  # fmt: skip
    if tax["allowance_eur"] is not None:
        over = Decimal(tax["unassigned_eur"]) < 0
        # An unknown order only adds to the sum.
        unsure = any_old or (unknown and not over)
        state = "unknown" if unsure else "reached" if over else "ok"
        note = "An order is unknown or old." if unsure else None
        text = f"All exemption orders for {year} together at most {{limit}}"
        rows.append(_row("allowance", state, text, "eur", tax["ordered_eur"], tax["allowance_eur"], note=note))  # fmt: skip
    return rows


def rules_check(guide_path, accounts_path, ledger_dir, today, market):
    worth = net_worth(accounts_path, ledger_dir, today, detail=True)
    mix = targets(accounts_path, ledger_dir, today, worth, exact_drift=True)
    guided = guide(guide_path, accounts_path, ledger_dir, today, market)
    tax = tax_year(accounts_path, ledger_dir, today.year, today)
    policy = policy_beside(accounts_path)
    ordered = any(item["order_eur"] is not None for item in tax["institutions"])

    given = {
        "targets": "targets" in policy,
        "band_pp": guided["band_pp"] is not None,
        "limit_pct": guided["limit_pct"] is not None,
        "steps": any(position["steps"] for position in guided["positions"]),
        "reserve": bool(guided["money"] and guided["money"]["reserve"]),
        "review_by": "review_by" in policy,
        "allowance_eur": tax["allowance_eur"] is not None,
        "tax": ordered or bool(accounts_file.load(accounts_path)[0].get("tax")),
    }
    rows = _steps(guided, today) + _reserves(guided["money"])
    if given["targets"] and given["band_pp"]:
        if any(item["target_pct"] is None for item in mix["classes"]) or not mix["classes"]:  # fmt: skip
            note = _joined(mix["policy"]["problems"])
            text = "Each class at most {limit} away from its target"
            rows.append(_row("band", "unknown", text, "pp", limit=guided["band_pp"], note=note))  # fmt: skip
        else:
            rows += _classes(mix, guided["band_pp"], securities_gaps(worth))
    if given["limit_pct"]:
        rows += _companies(guided, risk(accounts_path, ledger_dir, today, worth), worth)
    if given["review_by"]:
        rows.append(_review(policy["review_by"], today))
    if given["tax"]:
        rows += _orders(tax, today)
    return {
        "as_of": today.isoformat(),
        "rules": sorted(rows, key=lambda row: STATES.index(row["state"])),
        "not_set": [
            {"key": key, "text": text, "where": where}
            for key, (text, where) in SETTINGS.items()
            if not given[key]
        ],
    }


UNITS = {"eur": " EUR", "pct": "%", "pp": " pp", "date": ""}


def render(report, paint):
    out = [paint(f"Your rules, checked on {report['as_of']}", "bold")]
    for row in report["rules"]:
        unit = UNITS[row["unit"]]
        parts = [row["rule"].replace("{limit}", f"{row['limit']}{unit}", 1)]
        if row["value"] is not None:
            parts.append(f"now {row['value']}{unit}")
        if row["since"]:
            earlier = " or earlier" if row["since_or_earlier"] else ""
            week = "the week of " if row["kind"] == "step" else ""
            parts.append(f"since {week}{row['since']}{earlier}")
        if row["note"]:
            parts.append(row["note"])
        out.append(f"  {LABELS[row['state']]:<13}{' | '.join(parts)}")
    if report["not_set"]:
        out += ["", paint("Not set", "bold")]
        out += [f"  {row['text']} ({row['where']})" for row in report["not_set"]]
    return "\n".join(out)


def cmd_rules_check(args):
    ledger_dir, accounts = accounts_file.paths(args)
    path = guide_file(args, accounts)
    report = rules_check(path, accounts, ledger_dir, date.today(), live_market())
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
