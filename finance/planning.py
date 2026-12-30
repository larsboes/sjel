"""Compare contribution scenarios in EUR without placing orders."""

from decimal import Decimal, ROUND_DOWN, ROUND_HALF_UP

from finance_io import CENT, eur_amount

ZERO = Decimal(0)
REQUIRED = (
    "cash_reserve",
    "monthly_living_expenses",
    "target_reserve_months",
    "upcoming_expenses",
    "monthly_contribution",
    "targets",
)


def target_weights(raw):
    """Return each target class with its share of 1."""
    if not isinstance(raw, dict) or not raw:
        raise ValueError("Supply the target weights in [targets].")
    weights = {k.strip().lower(): Decimal(str(v)) for k, v in raw.items()}
    if (
        len(weights) != len(raw)
        or "" in weights
        or "unclassified" in weights
        or any(not v.is_finite() or v < 0 for v in weights.values())
    ):
        raise ValueError("Use distinct, named targets with nonnegative weights.")
    total = sum(weights.values())
    if total not in (1, 100):
        raise ValueError("Target weights must sum to 1 or 100.")
    return {k: v / total for k, v in weights.items()}


def _drift(values, targets):
    total = sum(values.values())
    if not total:
        return None
    distance = sum(abs(values[key] / total - share) for key, share in targets.items())
    return f"{(distance * 50).quantize(CENT, rounding=ROUND_HALF_UP):.2f}"


def _split(budget, weights):
    """Split whole cents by largest remainder."""
    total = sum(weights.values())
    orders = {}
    if total and budget:
        ideal = {k: budget * v / total for k, v in weights.items() if v}
        orders = {k: v.quantize(CENT, rounding=ROUND_DOWN) for k, v in ideal.items()}
        remainder = int((budget - sum(orders.values())) / CENT)
        for k in sorted(orders, key=lambda k: (orders[k] - ideal[k], k))[:remainder]:
            orders[k] += CENT
    return orders


def _scenario(base, targets, budget, minimum, envelopes, fee):
    orders = {
        k: v - fee for k, v in envelopes.items() if v > fee and v - fee >= minimum
    }
    fees = fee * len(orders)
    after = {k: v + orders.get(k, ZERO) for k, v in base.items()}
    return {
        "orders": {k: f"{v:.2f}" for k, v in sorted(orders.items())},
        "fees": f"{fees:.2f}",
        "unspent": f"{budget - fees - sum(orders.values()):.2f}",
        "after_drift_pct": _drift(after, targets),
    }


def compute_contribution_plan(policy, current_by_bucket):
    if str(policy.get("currency", "EUR")).upper() != "EUR":
        raise ValueError(
            "Convert the policy and holdings to EUR before comparing scenarios."
        )
    missing = [k for k in REQUIRED if k not in policy]
    if missing:
        raise ValueError("Missing policy fields: " + ", ".join(missing))
    reserve = eur_amount(policy["cash_reserve"], "Cash reserve")
    living = eur_amount(policy["monthly_living_expenses"], "Monthly spending")
    months = policy["target_reserve_months"]
    if not living or type(months) is not int or months < 0:
        raise ValueError(
            "Use positive monthly spending and a nonnegative integer for reserve months."
        )
    required_cash = living * months + eur_amount(
        policy["upcoming_expenses"], "Upcoming expenses"
    )
    contribution = eur_amount(policy["monthly_contribution"], "Contribution")
    minimum = eur_amount(policy.get("min_order_eur", 25), "Minimum order")
    targets = target_weights(policy["targets"])
    if not current_by_bucket or current_by_bucket.keys() - targets.keys():
        raise ValueError(
            "Map every holding to a target. Use zero weight for an intentional exclusion."
        )
    base = {k: eur_amount(current_by_bucket.get(k, ZERO), "Holding") for k in targets}
    current = sum(base.values())
    if not current:
        raise ValueError("No positive portfolio value. Check the snapshot.")
    gap = max(ZERO, required_cash - reserve)
    held = min(contribution, gap)
    budget = contribution - held
    deficits = {
        k: max(ZERO, (current + budget) * share - base[k])
        for k, share in targets.items()
    }
    before = _drift(base, targets)
    fee = eur_amount(policy.get("order_fee_eur", 0), "Order fee")
    scenarios = {
        "keep_cash": {
            "new_cash_reserve": f"{reserve + contribution:.2f}",
            "runway_months": f"{(reserve + contribution) / living:.1f}",
            "after_drift_pct": before,
        },
        "pro_rata": _scenario(
            base, targets, budget, minimum, _split(budget, targets), fee
        ),
        "buy_only_rebalance": _scenario(
            base, targets, budget, minimum, _split(budget, deficits), fee
        ),
    }
    if "savings_plan" in policy:
        scheduled = policy["savings_plan"]
        if not isinstance(scheduled, dict) or not scheduled:
            raise ValueError("Supply gross scheduled amounts in [savings_plan].")
        gross = {
            k.strip().lower(): eur_amount(v, "Scheduled payment")
            for k, v in scheduled.items()
        }
        if len(gross) != len(scheduled) or gross.keys() - targets.keys():
            raise ValueError("Use distinct target names for the savings plan.")
        plan_fee = eur_amount(
            policy.get("savings_plan_fee_eur", fee), "Savings plan fee"
        )
        if sum(gross.values()) > budget:
            raise ValueError(
                "Scheduled payments exceed the budget after the reserve holdback."
            )
        if any(v and (v <= plan_fee or v - plan_fee < minimum) for v in gross.values()):
            raise ValueError("A scheduled order falls below the minimum after fees.")
        scenarios["savings_plan"] = _scenario(
            base, targets, budget, minimum, gross, plan_fee
        )
    elif "savings_plan_fee_eur" in policy:
        raise ValueError("Supply [savings_plan] before setting its fee.")
    return {
        "currency": "EUR",
        "cash_reserve": f"{reserve:.2f}",
        "required_cash": f"{required_cash:.2f}",
        "reserve_gap": f"{gap:.2f}",
        "monthly_contribution": f"{contribution:.2f}",
        "cash_holdback": f"{held:.2f}",
        "investable": f"{budget:.2f}",
        "current_portfolio_total": f"{current:.2f}",
        "before_drift_pct": before,
        "scenarios": scenarios,
    }
