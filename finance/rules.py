"""Classification rules: rules files, rule matching and Amex category hints."""

from __future__ import annotations

import json
import re
import tomllib
from dataclasses import dataclass, field as dc_field
from decimal import Decimal
from pathlib import Path

from importers import BankRow, _collapse_ws

# Amex `Kategorie` values ("Group-Subgroup") to ledger categories. Sjel looks up the full value,
# then the group before the first "-". An empty value means "no hint". `[amex_categories]` in
# rules.toml overrides or extends this table. The label names below come from memory, not from a
# source, and are unverified. The only label seen in a real export is "Miscellaneous-Other"
# (2026-09 export), which deliberately has no hint.
AMEX_CATEGORY_HINTS = {
    "restaurant": "expenses:food:dining-out",
    "restaurant-bar & café": "expenses:going-out:bars",
    "merchandise & supplies": "expenses:shopping",
    "merchandise & supplies-groceries": "expenses:food:groceries",
    "merchandise & supplies-pharmacies": "expenses:health:pharmacy",
    "travel": "expenses:travel",
    "travel-airline": "expenses:travel:flights",
    "travel-lodging": "expenses:travel:lodging",
    "travel-rail services": "expenses:travel:rail",
    "transportation": "expenses:transport",
    "entertainment": "expenses:leisure",
    "communications": "expenses:subscriptions:telecom",
    "fees & adjustments": "expenses:banking:fees",
}


@dataclass
class ClassificationRule:
    match: str
    account: str
    payee: str = ""
    field: str = "any"  # any | payee | description
    sign: str = "any"  # any | debit | credit
    min_amount: Decimal | None = None
    max_amount: Decimal | None = None
    tags: list[str] = dc_field(default_factory=list)
    name: str = ""


@dataclass
class RulesConfig:
    default_account: str = "Assets:Bank:Checking"
    default_expense: str = "Expenses:Uncategorized"
    default_income: str = "Income:Uncategorized"
    currency: str = "EUR"
    columns: dict[str, str] = dc_field(default_factory=dict)
    rules: list[ClassificationRule] = dc_field(default_factory=list)
    amex_categories: dict[str, str] = dc_field(
        default_factory=dict
    )  # Overrides AMEX_CATEGORY_HINTS.


# ---------------------------------------------------------------------------
# Rules loading (JSON or TOML)
# ---------------------------------------------------------------------------


def load_rules_config(path: Path) -> RulesConfig:
    suffix = path.suffix.lower()
    raw_bytes = path.read_bytes()
    if suffix == ".toml":
        data = tomllib.loads(raw_bytes.decode("utf-8"))
    elif suffix == ".json":
        data = json.loads(raw_bytes.decode("utf-8"))
    else:
        # Try JSON first, then TOML
        text = raw_bytes.decode("utf-8")
        try:
            data = json.loads(text)
        except json.JSONDecodeError:
            data = tomllib.loads(text)

    rules: list[ClassificationRule] = []
    for item in data.get("rules", []):
        rules.append(
            ClassificationRule(
                match=str(item["match"]),
                account=str(item["account"]),
                payee=str(item.get("payee", "")),
                field=str(item.get("field", "any")).lower(),
                sign=str(item.get("sign", "any")).lower(),
                min_amount=Decimal(str(item["min_amount"]))
                if "min_amount" in item
                else None,
                max_amount=Decimal(str(item["max_amount"]))
                if "max_amount" in item
                else None,
                tags=[str(t) for t in item.get("tags", [])],
                name=str(item.get("name", item["match"])),
            )
        )

    columns = {str(k).lower(): str(v) for k, v in data.get("columns", {}).items()}
    amex_categories = data.get("amex_categories", {})
    if not isinstance(amex_categories, dict) or not all(
        isinstance(v, str) for v in amex_categories.values()
    ):
        raise ValueError(
            "[amex_categories] must map Amex category labels to ledger categories."
        )
    return RulesConfig(
        default_account=str(data.get("default_account", "Assets:Bank:Checking")),
        default_expense=str(data.get("default_expense", "Expenses:Uncategorized")),
        default_income=str(data.get("default_income", "Income:Uncategorized")),
        currency=str(data.get("currency", "EUR")),
        columns=columns,
        rules=rules,
        amex_categories={
            str(k).strip().casefold(): v.strip().lower()
            for k, v in amex_categories.items()
        },
    )


def amex_category_hint(label: str, config: RulesConfig) -> str:
    """Return the ledger category for an Amex `Kategorie` label, or "" when none applies."""
    table = {**AMEX_CATEGORY_HINTS, **config.amex_categories}
    key = _collapse_ws(label).casefold()
    if not key:
        return ""
    return table.get(key, table.get(key.split("-", 1)[0].strip(), ""))


# ---------------------------------------------------------------------------
# Classification
# ---------------------------------------------------------------------------


def rule_matches(
    rule: ClassificationRule, payee: str, description: str, amount: Decimal
) -> bool:
    if rule.sign == "debit" and amount >= 0:
        return False
    if rule.sign == "credit" and amount <= 0:
        return False
    if rule.min_amount is not None and abs(amount) < rule.min_amount:
        return False
    if rule.max_amount is not None and abs(amount) > rule.max_amount:
        return False
    if rule.field == "payee":
        haystack = payee
    elif rule.field == "description":
        haystack = description
    else:
        haystack = f"{payee} {description}".strip()
    return re.search(rule.match, haystack, re.IGNORECASE) is not None


def classify_row(row: BankRow, config: RulesConfig) -> tuple[str, str, str, list[str]]:
    """Return (counter_account, normalized_payee, matched_rule_name, tags)."""
    for rule in config.rules:
        if rule_matches(rule, row.payee, row.description, row.amount):
            payee = rule.payee or row.payee or row.description or "Unknown"
            return rule.account, payee, rule.name or rule.match, list(rule.tags)

    fallback_account = (
        config.default_expense if row.amount < 0 else config.default_income
    )
    payee = row.payee or row.description or "Unknown"
    return fallback_account, payee, "", []
