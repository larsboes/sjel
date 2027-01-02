"""Target against actual weights, running cost, and the sectors, regions and currencies that the securities depend on.

It compares the holdings of `networth` with the [targets] of the policy. It never names an amount to buy.
"""

import json
import re
import sys
from datetime import date
from decimal import Decimal

import accounts_file
from finance_io import quantize_money
from networth import _money, _share, net_worth
from overview import Paint, table, use_color
from planning import target_weights
from policy import missing_decisions, policy_beside, policy_blockers
from risk import _merge, risk
from sale_plan import _fields, _number

ZERO = Decimal(0)
FIELDS = {"isin", "class", "ter_pct", "currency", "sector", "region"}
# What `depends` adds up. Each one names a fact about a security.
GROUPS = ("sector", "region", "currency")
# An index fund can hold many currencies.
MIXED = "mixed"
CURRENCY = re.compile(rf"[A-Z]{{3}}|{MIXED}")
MAX_CLASS = 40


def class_name(value, label="class"):
    name = accounts_file.text(value, label).lower()
    if not name.isprintable() or len(name) > MAX_CLASS:
        raise ValueError(f"{label} must be one line of at most {MAX_CLASS} characters.")
    if name == "unclassified":
        raise ValueError(f"{label} must name a class, such as equity or bonds.")
    return name


def group_name(value, label):
    """A sector or a region: one word or a few, or "mixed" for a broad fund."""
    name = class_name(value, label)
    if name == "unknown":
        raise ValueError(f"{label}: leave it out while you do not know it.")
    return name


def ter(value, label="ter_pct"):
    number = _number(value, label, positive=False)
    if not 0 <= number <= 100:
        raise ValueError(f"{label} must be from 0 to 100.")
    return number


def currency(value, label="currency"):
    if not isinstance(value, str) or not CURRENCY.fullmatch(value):
        raise ValueError(f'{label} must be a code such as EUR, or "{MIXED}".')
    return value


def load_instruments(entries):
    """Return what the owner wrote about each ISIN."""
    found = {}
    for number, entry in enumerate(accounts_file.tables(entries, "instruments"), 1):
        label = f"Instrument {number}"
        _fields(entry, FIELDS, {"isin"}, label)
        isin = accounts_file.text(entry["isin"], f"{label}: isin").upper()
        if isin in found:
            raise ValueError(f"{label}: duplicate ISIN.")
        checks = {"class": class_name, "ter_pct": ter, "currency": currency, "sector": group_name, "region": group_name}  # fmt: skip
        found[isin] = {
            key: check(entry[key], f"{label}: {key}")
            for key, check in checks.items()
            if key in entry
        }
    return found


def instrument_classes(accounts_path):
    """Return the class that the owner gave each ISIN. An accounts file that does not exist names none."""
    if not accounts_path.is_file():
        return {}
    config, _ = accounts_file.load(accounts_path)
    known = load_instruments(config.get("instruments", []))
    return {isin: entry["class"] for isin, entry in known.items() if "class" in entry}


def _points(value):
    return f"{value.quantize(Decimal('0.1')) + ZERO:.1f}"


def _classes(held, targets, total, *, exact_drift=False):
    """One row per class: those of the plan in its order, then the others by value."""
    format_drift = str if exact_drift else _points
    values, counts = dict.fromkeys(targets or {}, ZERO), {}
    for row in held:
        if name := row["class"]:
            values[name] = values.get(name, ZERO) + row["value"]
            counts[name] = counts.get(name, 0) + 1
    extra = sorted(values.keys() - (targets or {}).keys(), key=lambda k: -values[k])
    rows = []
    for name in [*(targets or {}), *extra]:
        # Without a plan there is no target. With one, a class outside it has the target 0.
        target = None if targets is None else targets.get(name, ZERO) * 100
        actual = values[name] * 100 / total if total else None
        known = target is not None and actual is not None
        rows.append(
            {
                "name": name,
                "in_plan": name in (targets or {}),
                "value_eur": _money(values[name]),
                "positions": counts.get(name, 0),
                "actual_pct": None if actual is None else _points(actual),
                "target_pct": None if target is None else _points(target),
                "drift_pp": format_drift(actual - target) if known else None,
            }
        )
    return rows


def all_classed(report):
    """Whether each euro of the securities has a class. Only then are the shares complete."""
    classed = sum((Decimal(row["value_eur"]) for row in report["classes"]), ZERO)
    return classed > 0 and classed == Decimal(report["securities_eur"])


def shares_after(classes, changes):
    """The share of each class after these euros come in or go out. Nothing without a value left."""
    values = {
        row["name"]: Decimal(row["value_eur"]) + changes.get(row["name"], ZERO)
        for row in classes
    }
    total = sum(values.values(), ZERO)
    if total <= 0:
        return {}
    return {name: _points(value * 100 / total) for name, value in values.items()}


def _currencies(held, total):
    values = {}
    for row in held:
        if code := row["currency"]:
            values[code] = values.get(code, ZERO) + row["value"]
    ranked = sorted(values.items(), key=lambda pair: (-pair[1], pair[0]))
    return [
        {"currency": code, "value_eur": _money(value), "share_pct": _share(value, total)}
        for code, value in ranked
    ]  # fmt: skip


def _depends(held, derivatives, total):
    """Shares of the securities by sector, region and currency. A certificate counts with the amount that it moves."""
    exposure = {row["isin"]: Decimal(row["exposure_eur"]) for row in derivatives}
    moved = [(row, exposure.get(row["isin"], row["value"])) for row in held]
    # A securities account with a total only has no facts at all.
    unlisted = max(total - sum((row["value"] for row in held), ZERO), ZERO)
    everything = sum((amount for _, amount in moved), unlisted)
    report = {}
    for group in GROUPS:
        values, count = {}, {}
        for row, amount in moved:
            if name := row[group]:
                values[name] = values.get(name, ZERO) + amount
                count[name] = count.get(name, 0) + 1
        ranked = sorted(values.items(), key=lambda pair: (-pair[1], pair[0]))
        report[group] = {
            # Of everything that moves, so 100 means that each security has this fact.
            "known_pct": _share(sum(values.values(), ZERO), everything),
            # Of the securities, as the limit for one company. Certificates can bring the sum over 100.
            "rows": [
                {
                    "name": name,
                    "exposure_pct": _share(amount, total),
                    "positions": count[name],
                }
                for name, amount in ranked
            ],
        }
    return report


def _cost(held, total):
    known = [row for row in held if row["ter_pct"] is not None]
    covered = sum((row["value"] for row in known), ZERO)
    yearly = sum((row["value"] * row["ter_pct"] / 100 for row in known), ZERO)
    complete = bool(covered) and covered == total
    return {
        "known_pct": _share(covered, total),
        "known_annual_eur": _money(yearly) if known else None,
        # An average over a part would look like the cost of everything.
        "weighted_pct": f"{quantize_money(yearly * 100 / total):.2f}" if complete else None,
    }  # fmt: skip


def targets(accounts_path, ledger_dir, today, worth=None, *, exact_drift=False):
    """Reuse the detailed net worth report. The band check needs class drift before display rounding."""
    config, _ = accounts_file.load(accounts_path)
    known = load_instruments(config.get("instruments", []))
    worth = worth or net_worth(accounts_path, ledger_dir, today, detail=True)
    report = risk(accounts_path, ledger_dir, today, worth)
    total = Decimal(report["securities_eur"])
    held = [
        row | {key: known.get(row["isin"], {}).get(key) for key in FIELDS - {"isin"}}
        for row in _merge(worth["positions"], {})
    ]

    policy = policy_beside(accounts_path)
    problems = [
        text for text in policy_blockers(policy, today) if not text.startswith("Missing")
    ]  # fmt: skip
    missing = missing_decisions(policy)
    try:
        weights = target_weights(policy["targets"]) if "targets" in policy else None
    except (ValueError, ArithmeticError) as exc:
        weights = None
        if str(exc) not in problems:
            problems.append(str(exc) or "The target weights are not numbers.")

    classed = sum((row["value"] for row in held if row["class"]), ZERO)
    rows = _classes(held, weights, total, exact_drift=exact_drift)
    drifts = [abs(Decimal(row["drift_pp"])) for row in rows if row["drift_pp"]]
    complete = bool(held) and classed == total
    company = next((row for row in report["companies"] if not row["fund"]), None)
    return {
        "as_of": today.isoformat(),
        "securities_eur": report["securities_eur"],
        "policy": {
            "ready": not problems and not missing,
            "missing": missing,
            "problems": problems,
        },
        "classes": rows,
        # Half the sum of the differences, as in `allocate`. Unknown while a part has no class.
        "drift_pp": _points(sum(drifts, ZERO) / 2) if drifts and complete else None,
        "unmapped_pct": _share(total - classed, total),
        # Largest first. A holding with the class null is not in `classes`.
        "holdings": [
            {
                "isin": row["isin"],
                "name": row["name"],
                "value_eur": _money(row["value"]),
                "share_pct": _share(row["value"], total),
                "class": row["class"],
                "ter_pct": None if row["ter_pct"] is None else f"{row['ter_pct']:f}",
                "currency": row["currency"],
                "sector": row["sector"],
                "region": row["region"],
            }
            for row in held
        ],
        "class_names": sorted(
            {row["name"] for row in rows}
            | {entry["class"] for entry in known.values() if "class" in entry}
        ),
        "currencies": _currencies(held, total),
        "currency_known_pct": _share(
            sum((row["value"] for row in held if row["currency"]), ZERO), total
        ),
        "depends": _depends(held, report["derivatives"], total),
        "cost": _cost(held, total),
        "largest_company": company
        and {key: company[key] for key in ("name", "exposure_eur", "exposure_pct")},
        "gaps": report["gaps"],
    }


def render(report, paint):
    out = [
        paint(f"Target and actual as of {report['as_of']}", "bold"),
        f"Securities {report['securities_eur']} EUR"
        f" | distance from the plan {report['drift_pp'] or 'unknown'} pp",
    ]
    if report["classes"]:
        out += ["", *table(
            ["Class", "Target", "Actual", "Difference", "EUR"],
            [
                [
                    row["name"],
                    f"{row['target_pct']}%" if row["target_pct"] else "–",
                    f"{row['actual_pct']}%" if row["actual_pct"] else "–",
                    f"{row['drift_pp']} pp" if row["drift_pp"] else "–",
                    row["value_eur"],
                ]
                for row in report["classes"]
            ],
            paint,
        )]  # fmt: skip
    if unmapped := [row for row in report["holdings"] if not row["class"]]:
        out += ["", paint(f"Without a class: {report['unmapped_pct']}%", "yellow")]
        out += [f"  {row['isin']}  {row['name']}" for row in unmapped]
    if report["currencies"]:
        shares = ", ".join(
            f"{row['currency']} {row['share_pct']}%" for row in report["currencies"]
        )
        out += ["", f"Currencies: {shares}"]
    for group in ("sector", "region"):
        if rows := report["depends"][group]["rows"]:
            shares = ", ".join(f"{row['name']} {row['exposure_pct']}%" for row in rows)
            out.append(f"By {group}, with leverage: {shares}")
    if cost := report["cost"]["known_annual_eur"]:
        out.append(
            f"Running cost: {cost} EUR a year on {report['cost']['known_pct']}% of the securities"
        )
    policy = report["policy"]
    if policy["missing"] or policy["problems"]:
        out += ["", paint("The plan is not complete", "yellow")]
        out += [f"  {row['text']} ({row['key']})" for row in policy["missing"]]
        out += [f"  {text}" for text in policy["problems"]]
    if report["gaps"]:
        out += ["", paint("Gaps", "bold")]
        out += [f"  {gap['text']}" for gap in report["gaps"]]
    return "\n".join(out)


def cmd_targets(args):
    ledger_dir, accounts = accounts_file.paths(args)
    report = targets(accounts, ledger_dir, date.today())
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
