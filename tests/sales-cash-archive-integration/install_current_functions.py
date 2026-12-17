#!/usr/bin/env python3
"""Build live function definitions for isolated PostgreSQL tests.
No Supabase credentials, production network or production database connection.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
SQL02 = (ROOT / "db/review/20261215_02_monthly_archival_DEPLOY_ONLY_AFTER_TEST.sql").read_text()
SQL07 = (ROOT / "db/review/20261215_07_archive_prior_drafts_preserve_editing_PATCH.sql").read_text()

def original_definition(source: str, name: str) -> str:
    anchor = f"CREATE OR REPLACE FUNCTION public.{name}("
    start = source.find(anchor)
    if start < 0 or source.find(anchor, start + 1) >= 0:
        raise ValueError(f"Missing or duplicate function: {name}")
    end = source.find("\n$function$;", start)
    if end < 0:
        raise ValueError(f"Unclosed SQL function: {name}")
    return source[start:end + len("\n$function$;")]

# Install only one copy per function, including the newest 07 version of archive.
for src, fn in [
    (SQL07, "archive_sales_cash_before_month"),
    (SQL02, "save_sales_cash_day_input"),
    (SQL02, "confirm_sales_cash_ledger"),
    (SQL02, "get_closing_readiness"),
]:
    sys.stdout.write(original_definition(src, fn) + "\n\n")
