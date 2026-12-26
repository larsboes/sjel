"""Illustrative real-wealth paths with explicit rates, contributions and shocks."""

import json
import tomllib
from decimal import Decimal
from pathlib import Path

from finance_io import eur_amount, quantize_money


def _factor(value):
    rate = Decimal(str(value))
    if not rate.is_finite() or not -100 < rate <= 100:
        raise ValueError("Enter an annual percentage above -100 and at most 100.")
    return 1 + rate / 100


def project(config):
    required = {"initial_eur", "goal_today_eur", "years", "inflation_pct", "scenarios"}
    if set(config) != required:
        raise ValueError("Expected projection fields: " + ", ".join(sorted(required)))
    years = config["years"]
    if type(years) is not int or not 1 <= years <= 100:
        raise ValueError("Choose a horizon of 1 to 100 whole years.")
    initial = eur_amount(config["initial_eur"], "Initial portfolio")
    goal = eur_amount(config["goal_today_eur"], "Goal")
    inflation = _factor(config["inflation_pct"])
    scenarios = config["scenarios"]
    if not goal or not isinstance(scenarios, dict) or not scenarios:
        raise ValueError("Supply a positive goal and at least one scenario.")
    results = {}
    for name, spec in scenarios.items():
        if (
            not name.strip()
            or not isinstance(spec, dict)
            or set(spec) != {"monthly_eur", "annual_return_pct"}
        ):
            raise ValueError("Each scenario needs monthly_eur and annual_return_pct.")
        schedules = []
        for field in ("monthly_eur", "annual_return_pct"):
            value = spec[field]
            series = value if isinstance(value, list) else [value] * years
            if len(series) != years:
                raise ValueError(f"{name}: supply one {field} value per year.")
            schedules.append(series)
        balance = initial
        contributed = Decimal(0)
        path = []
        for year, (payment, rate) in enumerate(zip(*schedules), 1):
            monthly = eur_amount(payment, "Monthly investment")
            growth = _factor(rate) ** (Decimal(1) / 12)
            for _ in range(12):
                balance = balance * growth + monthly
                contributed += monthly
            real = quantize_money(balance / inflation**year)
            path.append(
                {
                    "year": year,
                    "nominal_eur": f"{balance:.2f}",
                    "today_eur": f"{real:.2f}",
                    "gap_eur": f"{goal - real:.2f}",
                }
            )
        results[name] = {"contributions_eur": f"{contributed:.2f}", "years": path}
    return results


def cmd_project(args):
    config = tomllib.loads(
        Path(args.config).expanduser().read_text(encoding="utf-8"), parse_float=Decimal
    )
    results = project(config)
    if args.json:
        print(json.dumps(results, indent=2))
    else:
        print("Illustrations in today’s EUR. A positive gap means a shortfall.")
        for name, row in results.items():
            end = row["years"][-1]
            print(
                f"{name}: {end['today_eur']} after {end['year']} years | goal gap {end['gap_eur']}"
            )
    return 0
