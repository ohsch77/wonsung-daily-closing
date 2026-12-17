-- 판매시재 월별 정리 함수 보완 후 검증: 조회 전용
WITH body AS (
  SELECT lower(regexp_replace(
    pg_get_functiondef(to_regprocedure('public.archive_sales_cash_before_month(date,text)')),
    '\s+', ' ', 'g'
  )) AS src
)
SELECT
  src IS NOT NULL AS function_exists,
  strpos(src,'delete from public.sales_cash_audit_logs')=0 AS audit_log_delete_removed,
  strpos(src,'delete from public.sales_cash_entries')>0 AS daily_entry_cleanup_kept,
  strpos(src,'delete from public.sales_cash_daily')>0 AS old_daily_cleanup_kept,
  strpos(src,'later.status=''confirmed''')>0 AS confirmed_child_reference_guard_kept,
  strpos(src,'status <> ''confirmed''')>0 AS unfinished_prior_day_guard_kept,
  strpos(src,'sales_cash_retention_checkpoint')>0 AS retention_checkpoint_kept,
  strpos(src,'where business_date >= v_month_start and business_date < (v_month_start + interval ''1 month'')::date and status = ''confirmed''')=0 AS old_retry_block_removed,
  (SELECT count(*) FROM public.sales_cash_audit_logs) AS audit_log_count,
  (SELECT count(*) FROM public.sales_cash_monthly_balances) AS archived_month_count
FROM body;
