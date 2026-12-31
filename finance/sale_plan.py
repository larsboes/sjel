"""Compare the German withholding tax of planned sales across banks and years."""

import json
import tomllib
from decimal import Decimal
from pathlib import Path

from finance_io import eur_amount

ZERO = Decimal(0)
TOP = {"allowance_eur", "church_tax_pct", "tax_years", "positions", "scenarios"}
TAX_YEAR = {
    "institution",
    "year",
    "order_eur",
    "used_eur",
    "stock_loss_eur",
    "other_loss_eur",
}
POSITION = {
    "id",
    "institution",
    "pot",
    "exempt_pct",
    "price_eur",
    "lots",
    "value_eur",
    "gain_eur",
    "isin",  # only sale-steps uses it, to find the holding
}


def _number(value, label, positive=True):
    if isinstance(value, bool) or not isinstance(value, (int, Decimal)):
        raise ValueError(f"{label} must be a number.")
    number = Decimal(value)
    if not number.is_finite() or (positive and number <= 0):
        raise ValueError(f"{label} must be a positive number.")
    return number


def _fields(entry, allowed, required, label):
    if not isinstance(entry, dict):
        raise ValueError(f"{label} must be a table.")
    if unknown := set(entry) - allowed:
        raise ValueError(f"{label}: unknown fields: {', '.join(sorted(unknown))}.")
    if missing := required - set(entry):
        raise ValueError(f"{label}: missing fields: {', '.join(sorted(missing))}.")


def fifo_gain(lots, units, price):
    """Return the gain on the oldest units. Lots are (date, units, unit cost)."""
    left, gain = units, ZERO
    for _, held, cost in sorted(lots, key=lambda lot: lot[0]):
        taken = min(left, held)
        gain += taken * (price - cost)
        left -= taken
    if left:
        raise ValueError("The sale exceeds the units held.")
    return gain


def withholding_rate(church_pct):
    """Return income tax, solidarity surcharge and church tax as one share of the gain."""
    church = church_pct / 100
    return (1 + Decimal("0.055") + church) / (4 + church)


def settle_year(stock, other, order, rate):
    """Settle one bank and year. Losses come first, then the exemption order.

    A stock loss offsets stock gains only. Any other loss also offsets stock gains.
    """
    if other < 0 < stock:
        offset = min(-other, stock)
        stock, other = stock - offset, other + offset
    base = max(stock, ZERO) + max(other, ZERO)
    used = min(base, order)
    return {
        "base": base,
        "used": used,
        "tax": (base - used) * rate,
        "stock_loss": max(-stock, ZERO),
        "other_loss": max(-other, ZERO),
    }


def _load_years(entries, allowance):
    years, assigned = {}, {}
    for entry in entries:
        _fields(entry, TAX_YEAR, {"institution", "year", "order_eur"}, "Tax year")
        key = entry["institution"], entry["year"]
        if type(key[1]) is not int or key in years:
            raise ValueError("Supply one tax_years entry per institution and year.")
        amounts = {
            name: eur_amount(entry.get(name, 0), name)
            for name in TAX_YEAR - {"institution", "year"}
        }
        if amounts["used_eur"] > amounts["order_eur"]:
            raise ValueError(f"{key[0]} {key[1]}: usage exceeds the order.")
        years[key] = amounts
        assigned[key[1]] = assigned.get(key[1], ZERO) + amounts["order_eur"]
    for year, total in assigned.items():
        if total > allowance:
            raise ValueError(f"{year}: orders exceed the allowance.")
    for institution, year in years:
        first = min(y for name, y in years if name == institution)
        if year > first and any(
            years[institution, year][name]
            for name in ("stock_loss_eur", "other_loss_eur")
        ):
            raise ValueError(
                f"{institution} {year}: enter loss balances for the first year only."
            )
    return years


def _load_positions(entries):
    positions = {}
    for entry in entries:
        _fields(entry, POSITION, {"id", "institution", "pot"}, "Position")
        name = entry["id"]
        if name in positions:
            raise ValueError(f"{name}: duplicate position.")
        if entry["pot"] not in ("stock", "other"):
            raise ValueError(f"{name}: pot must be stock or other.")
        exempt = _number(entry.get("exempt_pct", 0), "exempt_pct", positive=False)
        if not 0 <= exempt <= 100 or (exempt and entry["pot"] == "stock"):
            raise ValueError(f"{name}: exempt_pct applies to funds, from 0 to 100.")
        position = {
            "institution": entry["institution"],
            "pot": entry["pot"],
            "taxable": 1 - exempt / 100,
        }
        given = set(entry) & {"price_eur", "lots", "value_eur", "gain_eur"}
        if given == {"price_eur", "lots"}:
            position["price"] = _number(entry["price_eur"], "price_eur")
            position["lots"] = [
                (day, _number(units, "Lot units"), _number(cost, "Lot cost"))
                for day, units, cost in entry["lots"]
            ]
            position["units"] = sum((lot[1] for lot in position["lots"]), ZERO)
        elif given == {"value_eur", "gain_eur"}:
            position["value"] = eur_amount(entry["value_eur"], "value_eur")
            position["gain"] = _number(entry["gain_eur"], "gain_eur", positive=False)
        else:
            raise ValueError(
                f"{name}: supply price_eur with lots, or value_eur with gain_eur."
            )
        positions[name] = position
    return positions


def _sale(position, units, name):
    """Return the proceeds and the gain before partial exemption."""
    if "lots" not in position:
        if units != "all":
            raise ValueError(f"{name}: a partial sale needs lots.")
        return position["value"], position["gain"]
    count = position["units"] if units == "all" else _number(units, "Units")
    price = position["price"]
    return count * price, fifo_gain(position["lots"], count, price)


def run_scenario(years, positions, sales, allowance, rate):
    gains, sold, proceeds, gained, moved = {}, set(), ZERO, ZERO, []
    for sale in sales:
        if not isinstance(sale, list) or len(sale) != 4:
            raise ValueError("Each sale needs an id, units, a year and an institution.")
        name, units, year, institution = sale
        if name not in positions:
            raise ValueError(f"{name}: unknown position.")
        if name in sold:
            raise ValueError(f"{name}: sell each position once per scenario.")
        if (institution, year) not in years:
            raise ValueError(f"{institution} {year}: missing tax year.")
        sold.add(name)
        position = positions[name]
        if institution != position["institution"]:
            moved.append(name)
        value, gain = _sale(position, units, name)
        proceeds += value
        gained += gain
        key = institution, year, position["pot"]
        gains[key] = gains.get(key, ZERO) + gain * position["taxable"]

    carried, results = {}, []
    for (institution, year), start in sorted(
        years.items(), key=lambda item: item[0][1]
    ):
        stock_loss, other_loss = carried.get(
            institution, (start["stock_loss_eur"], start["other_loss_eur"])
        )
        settled = settle_year(
            gains.get((institution, year, "stock"), ZERO) - stock_loss,
            gains.get((institution, year, "other"), ZERO)
            + start["used_eur"]
            - other_loss,
            start["order_eur"],
            rate,
        )
        carried[institution] = settled["stock_loss"], settled["other_loss"]
        results.append({"institution": institution, "year": year, **settled})

    # The tax return applies the whole allowance once. Losses stay with their bank.
    final = ZERO
    for year in {row["year"] for row in results}:
        base = sum(row["base"] for row in results if row["year"] == year)
        final += max(base - allowance, ZERO) * rate
    return {
        "proceeds": proceeds,
        "gain": gained,  # before partial exemption, losses and the order
        "withheld": sum((row["tax"] for row in results), ZERO),
        "after_return": final,
        "transfer_first": moved,
        "not_sold": [name for name in positions if name not in sold],
        "years": results,
    }


def compare(plan):
    _fields(plan, TOP, TOP - {"church_tax_pct"}, "Plan")
    allowance = eur_amount(plan["allowance_eur"], "Allowance")
    church = _number(plan.get("church_tax_pct", 0), "church_tax_pct", positive=False)
    if church not in (0, 8, 9):
        raise ValueError("church_tax_pct must be 0, 8 or 9.")
    if not isinstance(plan["scenarios"], dict) or not plan["scenarios"]:
        raise ValueError("Supply at least one scenario.")
    years = _load_years(plan["tax_years"], allowance)
    positions = _load_positions(plan["positions"])
    rate = withholding_rate(church)
    return {
        name: run_scenario(years, positions, sales, allowance, rate)
        for name, sales in plan["scenarios"].items()
    }


def cmd_sale_plan(args):
    report = compare(
        tomllib.loads(
            Path(args.plan).expanduser().read_text(encoding="utf-8"),
            parse_float=Decimal,
        )
    )
    if args.json:
        print(
            json.dumps(
                report,
                indent=2,
                ensure_ascii=False,
                default=lambda value: f"{value:.2f}",
            )
        )
        return 0
    print(
        "Estimated tax in EUR. Later years use today's prices. Order fees are excluded."
    )
    for name, result in report.items():
        print(
            f"\n{name}: proceeds {result['proceeds']:.2f} | tax withheld {result['withheld']:.2f}"
            f" | after tax return {result['after_return']:.2f}"
        )
        for row in result["years"]:
            print(
                f"  {row['year']} {row['institution']}: taxable {row['base']:.2f}"
                f" | allowance used {row['used']:.2f} | tax {row['tax']:.2f}"
                f" | losses left: stock {row['stock_loss']:.2f}, other {row['other_loss']:.2f}"
            )
        if result["transfer_first"]:
            print(f"  Transfer first: {', '.join(result['transfer_first'])}")
        if result["not_sold"]:
            print(f"  Not sold: {', '.join(result['not_sold'])}")
    return 0
