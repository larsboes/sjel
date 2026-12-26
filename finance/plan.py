"""The account plan: a map of places and money flows, and the open decisions.

plan.toml holds the plan. Values come from the accounts file and the ledger.
"""

import json
import sys
import tomllib
from datetime import date, timedelta
from decimal import Decimal
from pathlib import Path, PurePosixPath

import accounts_file
from accounts_file import tables, text, text_list
from ledger_store import load_vault_ledger
from networth import _money, net_worth
from overview import Paint, table, use_color
from sale_plan import _fields

ZERO = Decimal(0)
YEAR_DAYS = 365  # including today
MAX_COLUMN = 4
NODE_STATES = ("active", "closing", "planned")
LINK_STATES = ("active", "ending", "planned")
DECISION_STATES = ("open", "later", "decided")  # in output order


def _state(entry, states, label):
    if entry["state"] not in states:
        raise ValueError(f"{label}: state must be one of {', '.join(states)}.")
    return entry["state"]


def _unique_id(entry, used, label):
    name = text(entry["id"], f"{label}: id")
    if name in used:
        raise ValueError(f"{name}: duplicate id in {label.split()[0].lower()}s.")
    used.add(name)
    return name


def _load_nodes(entries):
    nodes, used = [], set()
    required = {"id", "name", "role", "state", "column"}
    for number, entry in enumerate(tables(entries, "nodes"), 1):
        label = f"Node {number}"
        _fields(entry, required | {"accounts"}, required, label)
        label = _unique_id(entry, used, label)
        column = entry["column"]
        if type(column) is not int or not 0 <= column <= MAX_COLUMN:
            raise ValueError(
                f"{label}: column must be a whole number from 0 to {MAX_COLUMN}."
            )
        accounts = text_list(entry.get("accounts", []), f"{label}: accounts")
        if len(set(accounts)) != len(accounts):
            raise ValueError(f"{label}: an account appears more than once.")
        nodes.append(
            {
                "id": label,
                "name": text(entry["name"], f"{label}: name"),
                "role": text(entry["role"], f"{label}: role"),
                "state": _state(entry, NODE_STATES, label),
                "column": column,
                "accounts": accounts,
            }
        )
    return nodes


def _load_links(entries, node_ids):
    links = []
    required = {"from", "to", "label", "state"}
    for number, entry in enumerate(tables(entries, "links"), 1):
        label = f"Link {number}"
        _fields(entry, required | {"ledger", "categories"}, required, label)
        ends = [text(entry[key], f"{label}: {key}") for key in ("from", "to")]
        for end in ends:
            if end not in node_ids:
                raise ValueError(f"{label}: unknown node {end}.")
        if ends[0] == ends[1]:
            raise ValueError(f"{label}: from and to must be different nodes.")
        if ("ledger" in entry) != ("categories" in entry):
            raise ValueError(f"{label}: supply ledger and categories together.")
        ledger, categories = None, set()
        if "ledger" in entry:
            ledger = text(entry["ledger"], f"{label}: ledger").lower()
            names = text_list(entry["categories"], f"{label}: categories")
            if not names:
                raise ValueError(f"{label}: categories must not be empty.")
            categories = {name.lower() for name in names}
        links.append(
            {
                "from": ends[0],
                "to": ends[1],
                "label": text(entry["label"], f"{label}: label"),
                "state": _state(entry, LINK_STATES, label),
                "ledger": ledger,
                "categories": categories,
            }
        )
    return links


def _load_options(entries, label):
    options = []
    for number, entry in enumerate(tables(entries, f"{label}: options"), 1):
        where = f"{label}, option {number}"
        _fields(entry, {"name", "recommended", "pros", "cons"}, {"name"}, where)
        recommended = entry.get("recommended", False)
        if type(recommended) is not bool:
            raise ValueError(f"{where}: recommended must be true or false.")
        options.append(
            {
                "name": text(entry["name"], f"{where}: name"),
                "recommended": recommended,
                "pros": text_list(entry.get("pros", []), f"{where}: pros"),
                "cons": text_list(entry.get("cons", []), f"{where}: cons"),
            }
        )
    if sum(option["recommended"] for option in options) > 1:
        raise ValueError(f"{label}: recommend at most one option.")
    return options


def _note(value, label):
    note = text(value, f"{label}: note")
    path = PurePosixPath(note)
    if path.is_absolute() or ".." in path.parts or note.startswith("~"):
        raise ValueError(
            f'{label}: note must be a path inside the vault, without "..".'
        )
    return note


def _load_decisions(entries, today):
    decisions, used = [], set()
    required = {"id", "title", "state"}
    allowed = required | {"due", "choice", "note", "options"}
    for number, entry in enumerate(tables(entries, "decisions"), 1):
        label = f"Decision {number}"
        _fields(entry, allowed, required, label)
        label = _unique_id(entry, used, label)
        state = _state(entry, DECISION_STATES, label)
        due = entry.get("due")
        if due is not None and type(due) is not date:
            raise ValueError(f"{label}: due must be a date.")
        if state == "decided" and "choice" not in entry:
            raise ValueError(f"{label}: a decided decision needs a choice.")
        decisions.append(
            {
                "id": label,
                "title": text(entry["title"], f"{label}: title"),
                "state": state,
                "due": due and due.isoformat(),
                "days_left": None if due is None else (due - today).days,
                "choice": text(entry["choice"], f"{label}: choice")
                if "choice" in entry
                else None,
                "note": _note(entry["note"], label) if "note" in entry else None,
                "options": _load_options(entry.get("options", []), label),
            }
        )

    def order(row):
        # Only open decisions sort by date. The sort keeps the file order otherwise.
        dated = row["state"] == "open" and row["due"]
        return DECISION_STATES.index(row["state"]), dated or date.max.isoformat()

    return sorted(decisions, key=order)


def _node_values(nodes, accounts_path, ledger_dir, today):
    """Return the value of each node by id, and a gap for each account without one."""
    if not any(node["accounts"] for node in nodes):
        return {}, []
    report = net_worth(accounts_path, ledger_dir, today)
    known = {row["id"]: row["value_eur"] for row in report["accounts"]}
    reasons = {
        gap["account"]: gap["text"]
        for gap in report["gaps"]
        if gap["reason"] == "missing"
    }
    values, gaps = {}, []
    for node in nodes:
        for name in node["accounts"]:
            if name not in known:
                raise ValueError(f"{node['id']}: unknown account id {name}.")
            if known[name] is None:
                gaps.append(f"{node['name']}: value unknown. {reasons[name]}")
        own = [known[name] for name in node["accounts"]]
        if own and None not in own:
            values[node["id"]] = sum(map(Decimal, own), ZERO)
    return values, gaps


def _flow(link, rows):
    """Return the net amount and row count of one link, unknown without a ledger account."""
    if link["ledger"] is None:
        return {"year_eur": None, "count": None}
    own = [
        row
        for row in rows
        if row.account == link["ledger"] and row.category in link["categories"]
    ]
    if any(row.currency != "EUR" for row in own):
        raise ValueError(f"{link['label']}: the ledger account has non-EUR rows.")
    total = sum((row.amount for row in own), ZERO)
    return {"year_eur": _money(abs(total)), "count": len(own)}


def plan(plan_path, accounts_path, ledger_dir, today):
    start = today - timedelta(days=YEAR_DAYS - 1)
    report = {"as_of": today.isoformat(), "from": start.isoformat()}
    if not plan_path.exists():
        gap = {"text": f"No plan file. Create {plan_path}."}
        return report | {"nodes": [], "links": [], "decisions": [], "gaps": [gap]}

    config = tomllib.loads(plan_path.read_text(encoding="utf-8"))
    _fields(config, {"nodes", "links", "decisions"}, set(), "Plan")
    nodes = _load_nodes(config.get("nodes", []))
    links = _load_links(config.get("links", []), {node["id"] for node in nodes})
    decisions = _load_decisions(config.get("decisions", []), today)

    values, gaps = _node_values(nodes, accounts_path, ledger_dir, today)
    rows = []
    if any(link["ledger"] for link in links):
        rows = [
            row
            for row in load_vault_ledger(ledger_dir)
            if start <= row.txn_date <= today
        ]
    gaps += [
        f"{row['title']}: the decision was due on {row['due']}."
        for row in decisions
        if row["state"] == "open" and row["due"] and row["days_left"] < 0
    ]
    return report | {
        "nodes": [
            {
                key: node[key]
                for key in ("id", "name", "role", "state", "column", "accounts")
            }
            | {"value_eur": _money(values.get(node["id"]))}
            for node in nodes
        ],
        "links": [
            {key: link[key] for key in ("from", "to", "label", "state")}
            | _flow(link, rows)
            for link in links
        ],
        "decisions": decisions,
        "gaps": [{"text": gap} for gap in gaps],
    }


def render(report, paint):
    def known(value):
        return "–" if value is None else value

    names = {row["id"]: row["name"] for row in report["nodes"]}
    out = [paint(f"Plan as of {report['as_of']}", "bold")]
    if report["nodes"]:
        out += ["", *table(
            ["Place", "Role", "State", "EUR"],
            [
                [row["name"], row["role"], row["state"], known(row["value_eur"])]
                for row in sorted(report["nodes"], key=lambda row: row["column"])
            ],
            paint,
            align="lllr",
        )]  # fmt: skip
    if report["links"]:
        out += ["", *table(
            ["From", "To", "Flow", "State", "EUR in a year", "Rows"],
            [
                [
                    names[row["from"]],
                    names[row["to"]],
                    row["label"],
                    row["state"],
                    known(row["year_eur"]),
                    known(row["count"]),
                ]
                for row in report["links"]
            ],
            paint,
            align="llllrr",
        )]  # fmt: skip
        out += [f"  Amounts are net, from {report['from']} to {report['as_of']}."]
    if report["decisions"]:
        out += ["", *table(
            ["Decision", "State", "Due", "Days left", "Choice"],
            [
                [
                    row["title"],
                    row["state"],
                    known(row["due"]),
                    known(row["days_left"]),
                    known(row["choice"]),
                ]
                for row in report["decisions"]
            ],
            paint,
            align="lllrl",
        )]  # fmt: skip
    for row in report["decisions"]:
        if not (row["options"] or row["note"]):
            continue
        out += ["", paint(row["title"], "bold")]
        if row["note"]:
            out.append(f"  Note: {row['note']}")
        for option in row["options"]:
            mark = " (recommended)" if option["recommended"] else ""
            out.append(f"  {option['name']}{mark}")
            out += [f"    + {item}" for item in option["pros"]]
            out += [f"    - {item}" for item in option["cons"]]
    if report["gaps"]:
        out += ["", paint("Gaps", "bold")]
        out += [f"  {gap['text']}" for gap in report["gaps"]]
    return "\n".join(out)


def cmd_plan(args):
    ledger_dir, accounts = accounts_file.paths(args)
    path = Path(args.plan).expanduser() if args.plan else accounts.parent / "plan.toml"
    report = plan(path.resolve(), accounts, ledger_dir, date.today())
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
