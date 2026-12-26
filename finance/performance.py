"""Daily, cash-flow-neutral returns from complete EUR closing valuations."""

import csv
import json
from datetime import date
from decimal import Decimal
from pathlib import Path

from finance_io import eur_amount, quantize_money


COLUMNS = "date,close_eur,inflow_eur,outflow_eur,benchmark_index".split(",")


def _pct(value):
    return f"{quantize_money(value * 100):.2f}"


def compare_returns(path):
    first = previous = None
    prior_close = Decimal(0)  # set from each row; read only from the second row on
    factor = peak = benchmark_peak = Decimal(1)
    drawdown = benchmark_drawdown = flows = Decimal(0)
    with Path(path).expanduser().open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.reader(stream, strict=True)
        if next(reader, []) != COLUMNS:
            raise ValueError("Expected columns: " + ",".join(COLUMNS))
        for day, close, incoming, outgoing, level in reader:
            day = date.fromisoformat(day)
            close = eur_amount(close, "Close")
            incoming = eur_amount(incoming, "Inflow")
            outgoing = eur_amount(outgoing, "Outflow")
            level = Decimal(level)
            if not level.is_finite() or level <= 0 or close < 1:
                raise ValueError(
                    f"Check the closing value and benchmark at row {reader.line_num}."
                )
            if previous is None:
                if incoming or outgoing:
                    raise ValueError(
                        "Start with a funded closing valuation and zero flows."
                    )
                first, initial, initial_index = day, close, level
            else:
                if (day - previous).days != 1:
                    raise ValueError(
                        "Supply consecutive calendar days in increasing order."
                    )
                # Portfolio Performance: deposits before the return, withdrawals after it.
                factor *= (close + outgoing) / (prior_close + incoming)
                flows += incoming - outgoing
                benchmark = level / initial_index
                peak = max(peak, factor)
                benchmark_peak = max(benchmark_peak, benchmark)
                drawdown = min(drawdown, factor / peak - 1)
                benchmark_drawdown = min(
                    benchmark_drawdown, benchmark / benchmark_peak - 1
                )
            previous, prior_close = day, close
    if previous == first:
        raise ValueError("Supply at least two daily closes.")
    return {
        "from": first.isoformat(),
        "to": previous.isoformat(),
        "days": (previous - first).days,
        "net_contributions_eur": f"{flows:.2f}",
        "gain_eur": f"{close - initial - flows:.2f}",
        "return_pct": _pct(factor - 1),
        "benchmark_pct": _pct(benchmark - 1),
        "difference_pp": _pct(factor - benchmark),
        "max_drawdown_pct": _pct(drawdown),
        "benchmark_max_drawdown_pct": _pct(benchmark_drawdown),
    }


def cmd_performance(args):
    result = compare_returns(args.valuations)
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print(
            f"{result['from']} to {result['to']} | net contributions {result['net_contributions_eur']} EUR"
            f" | gain {result['gain_eur']} EUR"
        )
        print(
            f"Time-weighted return {result['return_pct']}% vs benchmark {result['benchmark_pct']}%"
            f" ({result['difference_pp']} pp)"
        )
        print(
            f"Maximum drawdown {result['max_drawdown_pct']}% vs benchmark {result['benchmark_max_drawdown_pct']}%"
        )
    return 0
