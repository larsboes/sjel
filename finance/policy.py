"""Check the investment policy, and say why an allocation is not ready to act on."""

import argparse
import difflib
import json
import tomllib
from datetime import date
from decimal import Decimal, DecimalException
from pathlib import Path

import accounts_file
from finance_io import eur_amount
from planning import REQUIRED, compute_contribution_plan

SNAPSHOT_MAX_DAYS = 35
FILE = "policy.toml"
# What the owner decides. The planner checks its own required fields.
DECISIONS = ("goals", "tolerable_loss_eur", "custodians", "review_by")
# Every missing decision in the words of the owner, in the order to decide.
QUESTIONS = {
    "tolerable_loss_eur": "How much loss you accept, in euros",
    "goals": "What the money is for, and when you need it",
    "targets": "How to split your securities between classes",
    "monthly_contribution": "How much you invest each month",
    "monthly_living_expenses": "What you spend in a month",
    "target_reserve_months": "How many months of spending to keep as a reserve",
    "cash_reserve": "How much reserve you have now",
    "upcoming_expenses": "Which large expenses come soon",
    "custodians": "Which institutions hold your assets",
    "review_by": "When to look at the plan again",
}
PLANNER_KEYS = (
    "currency",
    "cash_reserve",
    "monthly_living_expenses",
    "target_reserve_months",
    "upcoming_expenses",
    "monthly_contribution",
    "min_order_eur",
    "order_fee_eur",
    "savings_plan_fee_eur",
    "targets",
    "savings_plan",
)
GOAL_KEYS = ("name", "needed_by", "amount_eur")


def today():
    return date.today()


def load_policy(path):
    text = Path(path).expanduser().read_text(encoding="utf-8")
    return tomllib.loads(text, parse_float=Decimal)


def _unknown_keys(table, known, where):
    for key in sorted(table.keys() - set(known)):
        close = difflib.get_close_matches(key, known, n=1)
        hint = f" Did you mean {close[0]}?" if close else ""
        yield f"Unknown field {key} in {where}.{hint}"


def _goal_blockers(goals, day):
    if not isinstance(goals, list) or not goals:
        yield "Add at least one [[goals]] entry with name and needed_by."
        return
    for index, goal in enumerate(goals, 1):
        if not isinstance(goal, dict):
            yield f"Goal {index} must be a [[goals]] table."
            continue
        yield from _unknown_keys(goal, GOAL_KEYS, f"goal {index}")
        if not str(goal.get("name", "")).strip():
            yield f"Goal {index} has no name."
        # A TOML date-time is also a date, but it does not compare with one.
        if type(goal.get("needed_by")) is not date:
            yield f"Goal {index} needs a needed_by date, such as 2035-01-01."
        elif goal["needed_by"] <= day:
            yield f"Goal {index} has a needed_by date that has passed."
        if "amount_eur" in goal:
            try:
                eur_amount(goal["amount_eur"], f"Goal {index} amount_eur")
            except (ValueError, DecimalException):
                yield f"Goal {index} needs amount_eur in euros and cents."


def _planner_blocker(policy):
    """Run the planner on one euro per target, so both commands accept the same policy."""
    targets = policy.get("targets")
    names = targets if isinstance(targets, dict) else {}
    try:
        compute_contribution_plan(
            policy, {k.strip().lower(): Decimal(1) for k in names}
        )
    except (ValueError, DecimalException) as exc:
        return str(exc) or "The planner cannot read a number in the policy."
    return None


def policy_blockers(policy, day):
    """Every reason not to act on this policy. Empty when it is complete."""
    blockers = list(_unknown_keys(policy, PLANNER_KEYS + DECISIONS, "the policy"))
    blockers += [f"Missing decision: {k}." for k in DECISIONS if k not in policy]
    if "goals" in policy:
        blockers += _goal_blockers(policy["goals"], day)
    if "tolerable_loss_eur" in policy:
        try:
            if not eur_amount(policy["tolerable_loss_eur"], "tolerable_loss_eur"):
                blockers.append("Set tolerable_loss_eur above zero.")
        except (ValueError, DecimalException):
            blockers.append("Set tolerable_loss_eur in euros and cents.")
    if "custodians" in policy and not _custodians(policy):
        blockers.append("List each institution that holds assets in custodians.")
    if "review_by" in policy:
        if type(policy["review_by"]) is not date:
            blockers.append("Set review_by to a date, such as 2027-12-31.")
        elif policy["review_by"] < day:
            blockers.append("The review_by date has passed. Review the policy.")
    planner = _planner_blocker(policy)
    return blockers + ([planner] if planner else [])


def missing_decisions(policy):
    """The decisions the policy does not hold yet, as {key, text}."""
    open_keys = {k for k in DECISIONS + REQUIRED if k not in policy}
    return [{"key": k, "text": t} for k, t in QUESTIONS.items() if k in open_keys]


def _custodians(policy):
    names = policy.get("custodians")
    if not isinstance(names, list) or not all(isinstance(n, str) for n in names):
        return set()
    return {n.strip().casefold() for n in names if n.strip()}


def custodian_blockers(policy, brokers):
    """Where the institutions of the holdings and of the policy differ."""
    expected = _custodians(policy)
    if not expected:
        return []
    held = {name.strip().casefold() for name in brokers}
    return [
        *(f"No holdings from custodian {name}." for name in sorted(expected - held)),
        *(
            f"Holdings from {name or 'an unnamed broker'}, which custodians omits."
            for name in sorted(held - expected)
        ),
    ]


def allocation_blockers(policy, holdings, position_check, budget_check):
    """Every reason to withhold order amounts."""
    day = today()
    blockers = policy_blockers(policy, day)
    if not position_check["matched"]:
        blockers.append("Positions are not checked. Supply --check-positions.")
    else:
        age = (day - date.fromisoformat(position_check["as_of"])).days
        if age < 0:
            blockers.append("The position statement has a future date.")
        elif age > SNAPSHOT_MAX_DAYS:
            blockers.append(
                f"The position statement is {age} days old. The limit is {SNAPSHOT_MAX_DAYS}."
            )
    if budget_check is None:
        blockers.append(
            "The budget is not checked. Supply --statements, --from and --to."
        )
    return blockers + custodian_blockers(policy, {h.broker for h in holdings})


def _decided(policy):
    """What the owner decided, for a complete policy."""
    weights = {k.strip(): Decimal(str(v)) for k, v in policy["targets"].items()}
    scale = Decimal(100) / sum(weights.values())
    reserve = (
        Decimal(policy["monthly_living_expenses"]) * policy["target_reserve_months"]
    )
    return {
        "tolerable_loss_eur": f"{policy['tolerable_loss_eur']:.2f}",
        "review_by": policy["review_by"].isoformat(),
        "reserve_eur": f"{reserve + policy['upcoming_expenses']:.2f}",
        "monthly_eur": f"{policy['monthly_contribution']:.2f}",
        "targets": [
            {"name": name, "weight_pct": f"{weight * scale:.1f}"}
            for name, weight in weights.items()
        ],
        "goals": [
            {
                "name": goal["name"].strip(),
                "needed_by": goal["needed_by"].isoformat(),
                "amount_eur": f"{goal['amount_eur']:.2f}"
                if "amount_eur" in goal
                else None,
            }
            for goal in policy["goals"]
        ],
    }


def policy_beside(accounts):
    """The owner's policy. No file is the same as no decision yet."""
    path = accounts.parent / FILE
    return load_policy(path) if path.exists() else {}


def cmd_policy_check(args: argparse.Namespace) -> int:
    """Exit 0 when the policy is complete, 1 when something blocks it."""
    if args.policy:
        policy = load_policy(args.policy)
    else:
        _, accounts = accounts_file.paths(args)
        policy = policy_beside(accounts)
    blockers = policy_blockers(policy, today())
    if args.json:
        report = {
            "ready": not blockers,
            "blockers": blockers,
            "decided": None if blockers else _decided(policy),
        }
        print(json.dumps(report, indent=2, ensure_ascii=False))
    elif blockers:
        print("The policy is not ready:")
        for text in blockers:
            print(f"- {text}")
    else:
        print("The policy is complete.")
    return 1 if blockers else 0
