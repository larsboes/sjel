"""Holdings snapshots and position checks, independent of the cash ledger."""

import csv
import io
from collections import defaultdict
from dataclasses import dataclass
from datetime import date
from decimal import Decimal
from pathlib import Path
from typing import Any, Sequence

from scalable import payload
from finance_io import (
    _read_csv_text,
    detect_csv_delimiter,
    parse_decimal_amount,
    parse_money_with_currency,
    quantize_money,
)


@dataclass
class Holding:
    isin: str
    name: str
    shares: Decimal
    market_value: Decimal
    cost_basis: Decimal | None
    currency: str = "EUR"
    asset_class: str = "unclassified"
    broker: str = ""
    outdated: bool = False  # the snapshot marks its quote as outdated


def _parse_opt_decimal(val: Any, *, units=False) -> Decimal | None:
    if val is None:
        return None
    if isinstance(val, (int, float, Decimal)):
        return Decimal(str(val))
    text = str(val).strip()
    if not text or text.lower() in {"-", "n/a", "none", "null"}:
        return None
    if any(symbol in text for symbol in ("$", "£", "¥", "USD", "GBP", "CHF", "JPY")):
        raise ValueError("Convert foreign holdings to EUR before import.")
    if units and text.count(",") == 1 and "." not in text:
        return Decimal(text.replace(",", "."))
    return parse_decimal_amount(text)


def _is_unheld_coin(coin: Any) -> bool:
    position = coin.get("position") if isinstance(coin, dict) else None
    return isinstance(position, dict) and all(
        position.get(key) == 0 for key in ("filled", "pending")
    )


def load_holdings_file(
    path: Path, broker_override: str = "", *, outdated_ok: bool = False
) -> list[Holding]:
    """Load holdings from Scalable CLI JSON, Portfolio Performance CSV, or generic CSV/JSON.

    An outdated quote stops the import. With `outdated_ok` it only marks the holding.
    """
    broker_default = broker_override.strip() or path.stem
    suffix = path.suffix.lower()
    text = _read_csv_text(path)

    if suffix == ".json" or text.lstrip().startswith(("{", "[")):
        data = payload(text, "broker.holdings")
        file_currency = "EUR"
        if isinstance(data, dict):
            # sc lists every tradable coin. One with an explicit zero position is not held.
            coins = data.get("crypto_items") or []
            unheld = isinstance(coins, list) and all(_is_unheld_coin(c) for c in coins)
            if (
                not unheld
                or (data.get("crypto_count") or 0) != len(coins)
                or data.get("crypto")
                or data.get("cursor")
                or data.get("next_cursor")
            ):
                raise ValueError(
                    "Incomplete snapshot. Resolve crypto positions and pagination first."
                )
            keys = [
                k for k in ("holdings", "positions", "securities", "items") if k in data
            ]
            if len(keys) != 1:
                raise ValueError("Expected one holdings collection.")
            raw_items = data[keys[0]]
            if not isinstance(raw_items, list) or any(
                data[key] != len(raw_items)
                for key in ("count", "security_count", "total")
                if key in data
            ):
                raise ValueError("Check snapshot totals and pagination.")
            file_broker = str(
                data.get("broker")
                or data.get("account")
                or data.get("portfolio_id")
                or broker_default
            )
            file_currency = str(data.get("currency", "EUR")).strip().upper()
        else:
            raw_items = data
            file_broker = broker_default
        if not isinstance(raw_items, list) or not raw_items or file_currency != "EUR":
            raise ValueError("Expected a nonempty EUR holdings list.")

        holdings: list[Holding] = []
        for item in raw_items:
            if not isinstance(item, dict):
                raise ValueError("Malformed holding.")
            isin = (
                str(item.get("isin") or item.get("ISIN") or item.get("symbol") or "")
                .strip()
                .upper()
            )
            name = str(
                item.get("name")
                or item.get("title")
                or item.get("security_name")
                or item.get("securityName")
                or isin
                or "Unknown"
            ).strip()
            shares = _parse_opt_decimal(
                item.get("shares")
                if "shares" in item
                else item.get("quantity", item.get("units", 0)),
                units=True,
            ) or Decimal("0")
            mv = _parse_opt_decimal(
                item.get("market_value")
                if "market_value" in item
                else item.get("marketValue", item.get("valuation", item.get("value")))
            )
            if mv is None or not isin:
                raise ValueError("A position lacks an instrument ID or market value.")
            cb = _parse_opt_decimal(
                item.get("cost_basis")
                if "cost_basis" in item
                else item.get(
                    "costBasis", item.get("purchase_value", item.get("invested"))
                )
            )
            # sc reports the average cost per unit of the lots still held, not the total.
            unit_cost = _parse_opt_decimal(item.get("fifo_price"))
            if cb is None and unit_cost and item.get("quote_currency", "EUR") == "EUR":
                cb = unit_cost * shares
            curr = (
                str(item.get("valuation_currency", item.get("currency", file_currency)))
                .strip()
                .upper()
            )
            if "currency" in item and str(item["currency"]).strip().upper() != curr:
                raise ValueError("Conflicting valuation currencies.")
            outdated = False
            if item.get("kind") == "security" or "valuation_currency" in item:
                if _parse_opt_decimal(item.get("pending_quantity"), units=True):
                    raise ValueError(
                        "A position has pending units. Fetch again after the order settles."
                    )
                if "valuation_currency" not in item or not shares:
                    raise ValueError("Check filled units and valuation currency.")
                outdated = bool(item.get("quote_is_outdated"))
                if outdated and not outdated_ok:
                    raise ValueError("A position has an outdated quote. Fetch again.")
            ac = (
                str(
                    item.get("asset_class")
                    or item.get("assetClass")
                    or item.get("category")
                    or "unclassified"
                )
                .strip()
                .lower()
            )
            br = str(item.get("broker") or file_broker).strip()
            holdings.append(
                Holding(
                    isin=isin,
                    name=name,
                    shares=shares,
                    market_value=quantize_money(mv),
                    cost_basis=quantize_money(cb) if cb is not None else None,
                    currency=curr,
                    asset_class=ac or "unclassified",
                    broker=br,
                    outdated=outdated,
                )
            )
        return holdings

    # CSV (Portfolio Performance or generic)
    lines = [ln for ln in text.splitlines() if ln.strip()]
    if not lines:
        return []
    delim = detect_csv_delimiter(lines)
    reader = csv.DictReader(io.StringIO("\n".join(lines)), delimiter=delim)
    if not reader.fieldnames:
        return []
    low_map = {h.strip().lower(): h for h in reader.fieldnames}

    def pick(*names: str) -> str | None:
        for n in names:
            if n in low_map:
                return low_map[n]
        return None

    isin_col = pick("isin", "wkn", "symbol", "ticker")
    name_col = pick("name", "wertpapier", "security", "bezeichnung", "title")
    shares_col = pick("stück", "stueck", "anteile", "shares", "quantity", "units")
    mv_col = pick(
        "marktwert", "market value", "market_value", "current value", "wert", "value"
    )
    cb_col = pick(
        "einstandswert",
        "kaufwert",
        "cost basis",
        "cost_basis",
        "purchase value",
        "invested",
    )
    curr_col = pick("währung", "waehrung", "currency")
    ac_col = pick(
        "asset_class",
        "asset class",
        "anlageklasse",
        "klassifizierung",
        "category",
        "kategorie",
    )
    broker_col = pick("broker", "depot", "konto", "account")

    if not mv_col:
        raise ValueError(
            f"Holdings CSV missing market value column (headers: {reader.fieldnames})"
        )

    holdings = []
    for raw in reader:
        mv_raw = (raw.get(mv_col) or "").strip()
        if not mv_raw or None in raw or None in raw.values():
            raise ValueError("Missing or malformed holding value.")
        mv, detected_curr = parse_money_with_currency(mv_raw, "EUR")
        curr = (
            (raw.get(curr_col) or "").strip().upper() if curr_col else ""
        ) or detected_curr
        isin = (raw.get(isin_col) or "").strip().upper() if isin_col else ""
        name = (
            ((raw.get(name_col) or "").strip() if name_col else "") or isin or "Unknown"
        )
        if not isin or curr != "EUR" or detected_curr != "EUR":
            raise ValueError("Missing instrument ID or conflicting currencies.")
        shares = (
            _parse_opt_decimal(raw.get(shares_col), units=True)
            if shares_col
            else Decimal("0")
        )
        cb = _parse_opt_decimal(raw.get(cb_col)) if cb_col else None
        ac = (
            (raw.get(ac_col) or "").strip().lower() if ac_col else ""
        ) or "unclassified"
        br = (
            (raw.get(broker_col) or "").strip() if broker_col else ""
        ) or broker_default
        holdings.append(
            Holding(
                isin=isin,
                name=name,
                shares=shares or Decimal("0"),
                market_value=quantize_money(mv),
                cost_basis=quantize_money(cb) if cb is not None else None,
                currency=curr,
                asset_class=ac,
                broker=br,
            )
        )
    return holdings


def _validate_holdings(holdings):
    if not holdings:
        raise ValueError("No holdings to evaluate.")
    classes = {}
    seen = set()
    for h in holdings:
        if h.currency != "EUR":
            raise ValueError("Convert every holding to EUR before consolidation.")
        if (
            not h.isin
            or h.isin == "UNKNOWN"
            or not h.market_value.is_finite()
            or not h.shares.is_finite()
            or h.market_value < 0
            or h.shares < 0
        ):
            raise ValueError("Use identified long positions with nonnegative values.")
        if h.cost_basis is not None and (
            not h.cost_basis.is_finite() or h.cost_basis < 0
        ):
            raise ValueError("Acquisition costs cannot be negative.")
        key = (h.isin, h.broker)
        if key in seen:
            raise ValueError(
                "Duplicate position. Use one snapshot row per instrument and account."
            )
        seen.add(key)
        if (
            h.asset_class != "unclassified"
            and classes.setdefault(h.isin, h.asset_class) != h.asset_class
        ):
            raise ValueError(
                "Conflicting asset classifications for the same instrument."
            )


def consolidate_holdings(
    holdings: Sequence[Holding],
    *,
    concentration_limit_pct: Decimal = Decimal("25"),
    etf_lookthrough: dict[str, dict[str, float]] | None = None,
) -> dict[str, Any]:
    """Merge holdings across brokers by ISIN, compute weights, P&L, and optional ETF look-through."""
    _validate_holdings(holdings)
    if not 0 < concentration_limit_pct <= 100:
        raise ValueError(
            "Concentration limit must be above zero and at most 100 percent."
        )
    merged: dict[str, dict[str, Any]] = {}
    for h in holdings:
        key = h.isin.strip().upper()
        if key not in merged:
            merged[key] = {
                "isin": key,
                "name": h.name,
                "shares": Decimal("0"),
                "market_value": Decimal("0"),
                "cost_basis": Decimal("0"),
                "cost_known": True,
                "currency": h.currency,
                "asset_class": h.asset_class,
                "brokers": set(),
            }
        entry = merged[key]
        entry["shares"] += h.shares
        entry["market_value"] += h.market_value
        if h.cost_basis is None or h.cost_basis == 0:
            entry["cost_known"] = False
        else:
            entry["cost_basis"] += h.cost_basis
        if entry["asset_class"] == "unclassified" and h.asset_class != "unclassified":
            entry["asset_class"] = h.asset_class
        if h.broker:
            entry["brokers"].add(h.broker)

    total_mv = quantize_money(
        sum((e["market_value"] for e in merged.values()), Decimal("0"))
    )
    all_cost_known = bool(merged) and all(e["cost_known"] for e in merged.values())
    total_cost = (
        quantize_money(sum((e["cost_basis"] for e in merged.values()), Decimal("0")))
        if all_cost_known
        else None
    )

    positions: list[dict[str, Any]] = []
    by_asset_class: dict[str, Decimal] = defaultdict(Decimal)
    concentration_warnings: list[str] = []

    for e in sorted(merged.values(), key=lambda x: x["market_value"], reverse=True):
        mv = quantize_money(e["market_value"])
        weight = (
            quantize_money((mv / total_mv) * Decimal("100"))
            if total_mv > 0
            else Decimal("0.00")
        )
        by_asset_class[e["asset_class"]] += mv
        if weight > concentration_limit_pct:
            concentration_warnings.append(
                f"{e['name']} ({e['isin']}) is {weight:.1f}% of portfolio (limit {concentration_limit_pct:.0f}%)"
            )
        gain: str | None = None
        gain_pct: str | None = None
        cb_str: str | None = None
        if e["cost_known"] and e["cost_basis"] > 0:
            cb = quantize_money(e["cost_basis"])
            cb_str = f"{cb:.2f}"
            g = quantize_money(mv - cb)
            gain = f"{g:.2f}"
            gain_pct = f"{quantize_money((g / cb) * Decimal('100')):.2f}"
        positions.append(
            {
                "isin": e["isin"],
                "name": e["name"],
                "shares": format(e["shares"].normalize(), "f")
                if e["shares"] != 0
                else "0",
                "market_value": f"{mv:.2f}",
                "weight_pct": f"{weight:.2f}",
                "cost_basis": cb_str,
                "unrealized_gain": gain,
                "unrealized_gain_pct": gain_pct,
                "performance_known": e["cost_known"] and e["cost_basis"] > 0,
                "currency": e["currency"],
                "asset_class": e["asset_class"],
                "brokers": sorted(e["brokers"]),
            }
        )

    allocation = [
        {
            "asset_class": ac,
            "market_value": f"{quantize_money(val):.2f}",
            "weight_pct": f"{quantize_money((val / total_mv) * Decimal('100')):.2f}"
            if total_mv > 0
            else "0.00",
        }
        for ac, val in sorted(
            by_asset_class.items(), key=lambda kv: kv[1], reverse=True
        )
    ]

    exposure = (
        _exposure(positions, total_mv, etf_lookthrough)
        if etf_lookthrough is not None
        else None
    )
    lookthrough = exposure["rows"] if exposure else []

    total_gain = (
        quantize_money(total_mv - total_cost) if total_cost is not None else None
    )
    total_gain_pct = (
        quantize_money((total_gain / total_cost) * Decimal("100"))
        if total_gain is not None and total_cost and total_cost > 0
        else None
    )

    return {
        "positions_count": len(positions),
        "total_market_value": f"{total_mv:.2f}",
        "total_cost_basis": f"{total_cost:.2f}" if total_cost is not None else None,
        "total_unrealized_gain": f"{total_gain:.2f}"
        if total_gain is not None
        else None,
        "total_unrealized_gain_pct": f"{total_gain_pct:.2f}"
        if total_gain_pct is not None
        else None,
        "performance_known": all_cost_known,
        "allocation": allocation,
        "positions": positions,
        "concentration_warnings": concentration_warnings,
        "lookthrough": lookthrough,
        "overlap": [row for row in lookthrough if len(row["instruments"]) > 1],
        "lookthrough_coverage_pct": exposure["coverage_pct"] if exposure else None,
    }


def _exposure(positions, total_mv, weights_by_id):
    """Report only the part of the portfolio explained by supplied weights."""
    amounts = defaultdict(Decimal)
    instruments = defaultdict(list)
    if not isinstance(weights_by_id, dict):
        raise ValueError("Map instrument IDs to percentage weights.")
    for position in positions:
        isin = position["isin"]
        mapping = weights_by_id.get(isin, {})
        if not isinstance(mapping, dict):
            raise ValueError("Map component names to percentage weights.")
        weights = {k: Decimal(str(v)) for k, v in mapping.items()}
        if (
            any(not k.strip() or not v.is_finite() or v < 0 for k, v in weights.items())
            or sum(weights.values()) > 100
        ):
            raise ValueError(
                "Name every component. Use nonnegative weights totaling at most 100 percent."
            )
        for component, pct in weights.items():
            value = Decimal(position["market_value"]) * pct / 100
            if value:
                amounts[component] += value
                instruments[component].append(isin)
    rows = [
        {
            "component": comp,
            "instruments": sorted(instruments[comp]),
            "value": f"{quantize_money(value):.2f}",
            "weight_pct": f"{quantize_money(value * 100 / total_mv):.2f}",
        }
        for comp, value in sorted(
            amounts.items(), key=lambda pair: pair[1], reverse=True
        )
    ]
    coverage = (
        f"{quantize_money(sum(amounts.values()) * 100 / total_mv):.2f}"
        if total_mv
        else None
    )
    return {"rows": rows, "coverage_pct": coverage}


def fund_diagnostics(report, data):
    if (
        not isinstance(data, dict)
        or not data
        or data.keys() - {"country_pct", "sector_pct", "annual_fee_pct"}
    ):
        raise ValueError("Supply country_pct, sector_pct or annual_fee_pct maps.")
    positions = report["positions"]
    total = Decimal(report["total_market_value"])
    if total <= 0:
        raise ValueError("Fund diagnostics require a positive portfolio value.")
    result = {
        key: _exposure(positions, total, data[key])
        for key in ("country_pct", "sector_pct")
        if key in data
    }
    if "annual_fee_pct" in data:
        fees = data["annual_fee_pct"]
        if not isinstance(fees, dict):
            raise ValueError("Map instrument IDs to annual fees in percent.")
        covered = cost = Decimal(0)
        for position in positions:
            if position["isin"] not in fees:
                continue
            rate = Decimal(str(fees[position["isin"]]))
            if not rate.is_finite() or not 0 <= rate <= 100:
                raise ValueError("Use annual fees from 0 to 100 percent.")
            value = Decimal(position["market_value"])
            covered += value
            cost += value * rate / 100
        result["fees"] = {
            "coverage_pct": f"{quantize_money(covered * 100 / total):.2f}",
            "known_annual_eur": f"{quantize_money(cost):.2f}" if covered else None,
            "weighted_pct": f"{cost * 100 / total:.4f}" if covered == total else None,
        }
    return result


def read_holdings(paths, *, outdated_ok=False):
    if not paths:
        raise ValueError("Supply the holdings snapshots.")
    holdings = []
    seen = set()
    for path in paths:
        file = Path(path).expanduser().resolve()
        if file in seen:
            raise ValueError("Duplicate holdings file.")
        seen.add(file)
        rows = load_holdings_file(file, outdated_ok=outdated_ok)
        if not rows:
            raise ValueError(f"No supported holdings in {file.name}.")
        holdings.extend(rows)
    _validate_holdings(holdings)
    return holdings


def check_positions(holdings, path):
    """Compare every account and instrument with an independent, dated statement."""
    if not path:
        return {"matched": False, "as_of": None}
    actual = {(h.broker, h.isin): (h.shares, h.market_value) for h in holdings}
    expected = {}
    dates = set()
    with Path(path).open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.reader(stream, strict=True)
        if next(reader, []) != [
            "as_of",
            "broker",
            "isin",
            "shares",
            "market_value",
            "currency",
        ]:
            raise ValueError(
                "Expected columns: as_of,broker,isin,shares,market_value,currency"
            )
        for day, broker, isin, shares, value, currency in reader:
            dates.add(date.fromisoformat(day))
            key = broker.strip(), isin.strip().upper()
            if key in expected or currency != "EUR" or Decimal(shares) <= 0:
                raise ValueError(f"Check statement position at row {reader.line_num}.")
            expected[key] = Decimal(shares), Decimal(value)
    if len(dates) != 1 or not actual or expected != actual:
        raise ValueError(
            "Statement date, positions, units or values do not match. Check each broker."
        )
    return {"matched": True, "as_of": dates.pop().isoformat()}
