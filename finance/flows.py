"""Where money came from and where it went, as balanced flows for a Sankey diagram.

Income and refunds stand on one side, spending, investments and the rest on the other.
"""

import json
import sys
from collections import defaultdict
from datetime import date
from decimal import Decimal

import accounts_file
from ledger_store import load_vault_ledger
from overview import Paint, _money, table, top_level, use_color, windows
from summary import classify_cashflow_bucket

ZERO = Decimal(0)
PERIODS = (("year", 12), ("half_year", 6), ("month", 1))
MAX_GROUPS = 8
MAX_PARTS = 3
INVESTED = "transfers:investment"


def _name(key):
    return (
        "Not categorized"
        if key == "uncategorized"
        else key.replace("-", " ").capitalize()
    )


def _largest(totals, limit):
    """The largest entries, with the tail joined when it has more than one entry."""
    ranked = sorted(totals.items(), key=lambda item: (-item[1], item[0]))
    if len(ranked) <= limit + 1:
        return ranked
    return [
        *ranked[:limit],
        ("Other", sum((value for _, value in ranked[limit:]), ZERO)),
    ]


def _period(rows, start, end):
    totals = defaultdict(Decimal)
    for row in rows:
        if start <= row.txn_date <= end:
            totals[row.category] += row.amount

    sources, groups, invested = defaultdict(Decimal), defaultdict(dict), ZERO
    for category, amount in totals.items():
        bucket = classify_cashflow_bucket(category)
        if category.startswith(INVESTED):
            invested -= amount
        elif bucket == "income":
            if amount > 0:
                sources[_name(category.rsplit(":", 1)[-1])] += amount
            elif amount < 0:
                groups["Income corrections"][
                    _name(category.rsplit(":", 1)[-1])
                ] = -amount
        elif bucket in ("fixed", "discretionary"):
            # A category with more money back than spent is a source, so no flow is negative.
            if amount > 0:
                sources["Refunds"] += amount
            elif amount < 0:
                parts = groups[_name(top_level(category))]
                part = _name(
                    category.split(":")[2] if category.count(":") > 1 else "general"
                )
                parts[part] = parts.get(part, ZERO) - amount

    spent = {name: sum(parts.values(), ZERO) for name, parts in groups.items()}
    if invested < 0:
        sources["Investments sold"] = -invested
    rest = sum(sources.values(), ZERO) - sum(spent.values(), ZERO) - max(invested, ZERO)
    kinds = {"Refunds": "refund", "Investments sold": "invested"}
    incoming = [
        {"name": name, "kind": kinds.get(name, "income"), "eur": _money(value)}
        for name, value in _largest(sources, 5)
    ]
    if rest < 0:
        incoming.append(
            {"name": "From savings", "kind": "savings", "eur": _money(-rest)}
        )
    outgoing = []
    if rest > 0:
        outgoing.append(
            {"name": "Kept", "kind": "savings", "eur": _money(rest), "parts": []}
        )
    if invested > 0:
        outgoing.append({"name": "Invested", "kind": "invested", "eur": _money(invested), "parts": []})  # fmt: skip
    for name, value in _largest(spent, MAX_GROUPS):
        parts = _largest(groups.get(name, {}), MAX_PARTS)
        outgoing.append(
            {
                "name": name,
                "kind": "spending",
                "eur": _money(value),
                "parts": [{"name": part, "eur": _money(eur)} for part, eur in parts]
                if len(parts) > 1
                else [],
            }
        )
    unknown = spent.get("Not categorized", ZERO)
    total_spent = sum(spent.values(), ZERO)
    return {
        "from": start.isoformat(),
        "to": end.isoformat(),
        "total_eur": _money(sum((Decimal(row["eur"]) for row in incoming), ZERO)),
        "uncategorized_pct": f"{unknown / total_spent * 100:.1f}"
        if total_spent
        else None,
        "incoming": incoming,
        "outgoing": outgoing,
    }


def flows(rows, as_of):
    if any(row.currency != "EUR" for row in rows):
        raise ValueError("The ledger has non-EUR rows. flows adds EUR only.")
    periods = []
    for name, months in PERIODS:
        (start, end), _ = windows(as_of, months)
        periods.append({"id": name, "months": months} | _period(rows, start, end))
    return {"as_of": as_of.isoformat(), "periods": periods}


def render(report, paint):
    out = [paint(f"Money flows as of {report['as_of']}", "bold")]
    for period in report["periods"]:
        out += ["", paint(f"{period['from']} to {period['to']}", "bold", "cyan")]
        cells = [["in", row["name"], row["eur"]] for row in period["incoming"]]
        for row in period["outgoing"]:
            cells.append(["out", row["name"], row["eur"]])
            cells += [["", f"  {part['name']}", part["eur"]] for part in row["parts"]]
        out += table(["", "Flow", "EUR"], cells, paint, align="llr")
    return "\n".join(out)


def cmd_flows(args):
    ledger_dir, _ = accounts_file.paths(args)
    report = flows(load_vault_ledger(ledger_dir), date.today())
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
