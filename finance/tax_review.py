"""Compare reported exemption orders without estimating tax or netting losses."""

import csv
import json
from datetime import date
from decimal import Decimal
from pathlib import Path

from finance_io import eur_amount


COLUMNS = "as_of,institution,order_eur,used_eur,stock_loss_eur,other_loss_eur".split(
    ","
)


def review_orders(path, allowance):
    limit = eur_amount(allowance, "Allowance")
    if not limit:
        raise ValueError("Enter the applicable positive annual allowance.")
    dates = set()
    institutions = {}
    assigned = used = Decimal(0)
    with Path(path).expanduser().open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.reader(stream, strict=True)
        if next(reader, []) != COLUMNS:
            raise ValueError("Expected columns: " + ",".join(COLUMNS))
        for as_of, institution, order, taken, stock, other in reader:
            dates.add(date.fromisoformat(as_of))
            name = " ".join(institution.casefold().split())
            if not name or name in institutions:
                raise ValueError("Supply one row per institution.")
            amount = eur_amount(order, "Exemption order")
            consumed = eur_amount(taken, "Used amount")
            if consumed > amount:
                raise ValueError(f"Usage exceeds the order at row {reader.line_num}.")
            assigned += amount
            used += consumed
            institutions[name] = {
                "order_eur": f"{amount:.2f}",
                "used_eur": f"{consumed:.2f}",
                "unused_order_eur": f"{amount - consumed:.2f}",
                "stock_loss_eur": f"{eur_amount(stock, 'Stock loss balance'):.2f}",
                "other_loss_eur": f"{eur_amount(other, 'Other loss balance'):.2f}",
            }
    if len(dates) != 1:
        raise ValueError("Supply statements for one reporting date.")
    if assigned > limit:
        raise ValueError(
            f"Orders exceed the supplied allowance by {assigned - limit:.2f} EUR."
        )
    return {
        "as_of": dates.pop().isoformat(),
        "institutions": institutions,
        "allowance_eur": f"{limit:.2f}",
        "assigned_eur": f"{assigned:.2f}",
        "used_eur": f"{used:.2f}",
        "unassigned_eur": f"{limit - assigned:.2f}",
        "unused_orders_eur": f"{assigned - used:.2f}",
    }


def cmd_tax_review(args):
    report = review_orders(args.controls, args.allowance_eur)
    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(
            f"Reported exemption orders on {report['as_of']} (EUR). Check for omitted institutions."
        )
        print(
            f"Used: {report['used_eur']} | unused within orders: {report['unused_orders_eur']}"
            f" | unassigned: {report['unassigned_eur']}"
        )
        for name, row in report["institutions"].items():
            print(
                f"{name}: {row['used_eur']} of {row['order_eur']} used"
                f" | stock losses {row['stock_loss_eur']} | other losses {row['other_loss_eur']}"
            )
    return 0
