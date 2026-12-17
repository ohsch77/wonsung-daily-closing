-- 원성점 판매시재 월별 이월/삭제 적용 후 검증 (READ ONLY)
-- 반드시 테스트 DB에서 우선 실행한 뒤 운영 적용 여부 결정
WITH cutoff AS (
  SELECT archived_before FROM public.sales_cash_retention_checkpoint WHERE id=1
),
latest_carryover AS (
  SELECT month_start,opening_balance,closing_balance,last_confirmed_date
  FROM public.sales_cash_monthly_balances
  ORDER BY month_start DESC LIMIT 1
),
checks AS (
  SELECT
    (SELECT archived_before FROM cutoff) AS archived_before,
    (SELECT count(*) FROM public.sales_cash_monthly_balances) AS archived_month_count,
    (SELECT count(*) FROM public.sales_cash_archived_confirmed_days) AS archived_confirmed_day_count,
    (SELECT count(*) FROM public.sales_cash_daily d WHERE d.business_date < (SELECT archived_before FROM cutoff)) AS old_daily_rows_remaining,
    (SELECT count(*) FROM public.sales_cash_entries e
      JOIN public.sales_cash_daily d ON d.id=e.daily_id
      WHERE d.business_date < (SELECT archived_before FROM cutoff)) AS old_entry_rows_remaining,
    (SELECT count(*) FROM public.sales_cash_audit_logs l
      WHERE l.business_date < (SELECT archived_before FROM cutoff)
        AND l.entity_type IN ('daily','entry')) AS old_audit_rows_remaining,
    (SELECT count(*) FROM public.sales_cash_daily d
      WHERE d.opening_source_daily_id IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM public.sales_cash_daily src WHERE src.id=d.opening_source_daily_id)) AS broken_opening_sources,
    (SELECT row_to_json(x) FROM latest_carryover x) AS latest_carryover
)
SELECT *,
 CASE
   WHEN archived_before IS NULL THEN 'NOT_ARCHIVED_YET'
   WHEN old_daily_rows_remaining=0
     AND old_entry_rows_remaining=0
     AND old_audit_rows_remaining=0
     AND broken_opening_sources=0 THEN 'PASS'
   ELSE 'REVIEW_REQUIRED'
 END AS validation_result
FROM checks;
