-- READ ONLY · 원성점 판매시재 다음달 정리 예상 상태 점검
-- 이 파일은 실제 데이터를 수정/삭제/확정하지 않습니다.
-- 현재 기준 다음달 첫 시재확정을 가정한 시뮬레이션입니다.
WITH params AS (
  SELECT (now() AT TIME ZONE 'Asia/Seoul')::date AS inspected_on,
         (date_trunc('month', now() AT TIME ZONE 'Asia/Seoul') + interval '1 month')::date AS hypothetical_next_month
), cutoff AS (
  SELECT max(archived_before) AS archived_before
  FROM public.sales_cash_retention_checkpoint
), prior_summary AS (
  SELECT count(*)::bigint AS prior_daily_count,
         count(*) FILTER (WHERE status='confirmed')::bigint AS prior_confirmed_count,
         count(*) FILTER (WHERE status<>'confirmed')::bigint AS prior_unconfirmed_count,
         count(*) FILTER (WHERE status='confirmed' AND confirmed_closing_balance IS NULL)::bigint AS invalid_confirmed_balance_count,
         count(DISTINCT date_trunc('month',business_date)::date)::bigint AS prior_month_count
  FROM public.sales_cash_daily d CROSS JOIN params p
  WHERE d.business_date < p.hypothetical_next_month
), next_summary AS (
  SELECT count(*) FILTER (WHERE status='confirmed')::bigint AS next_month_already_confirmed
  FROM public.sales_cash_daily d CROSS JOIN params p
  WHERE d.business_date >= p.hypothetical_next_month
    AND d.business_date < (p.hypothetical_next_month + interval '1 month')::date
), referenced_later AS (
  SELECT count(*)::bigint AS confirmed_child_references_to_prior
  FROM public.sales_cash_daily later
  JOIN public.sales_cash_daily older ON older.id=later.opening_source_daily_id
  CROSS JOIN params p
  WHERE older.business_date < p.hypothetical_next_month
    AND later.business_date >= p.hypothetical_next_month
    AND later.status='confirmed'
), entry_summary AS (
  SELECT count(*)::bigint AS prior_entries_would_be_deleted
  FROM public.sales_cash_entries e JOIN public.sales_cash_daily d ON d.id=e.daily_id
  CROSS JOIN params p
  WHERE d.business_date < p.hypothetical_next_month
), audit_summary AS (
  SELECT count(*)::bigint AS prior_audit_rows_would_be_deleted
  FROM public.sales_cash_audit_logs a CROSS JOIN params p
  WHERE a.business_date < p.hypothetical_next_month AND a.entity_type IN ('daily','entry')
), last_confirmed AS (
  SELECT business_date,confirmed_closing_balance
  FROM public.sales_cash_daily d CROSS JOIN params p
  WHERE d.business_date < p.hypothetical_next_month
    AND d.status='confirmed' AND d.confirmed_closing_balance IS NOT NULL
  ORDER BY d.business_date DESC LIMIT 1
), last_archived AS (
  SELECT last_confirmed_date,closing_balance
  FROM public.sales_cash_monthly_balances m CROSS JOIN params p
  WHERE m.month_start < p.hypothetical_next_month
  ORDER BY m.month_start DESC LIMIT 1
), unexpected_fks AS (
  SELECT count(*)::bigint AS unexpected_fk_count
  FROM pg_constraint con JOIN pg_class child ON child.oid=con.conrelid
  JOIN pg_namespace ns ON ns.oid=child.relnamespace
  WHERE con.contype='f' AND con.confrelid=to_regclass('public.sales_cash_daily')
    AND NOT (ns.nspname='public' AND child.relname IN ('sales_cash_daily','sales_cash_entries'))
), function_checks AS (
  SELECT to_regprocedure('public.archive_sales_cash_before_month(date,text)') IS NOT NULL AS archive_function_exists,
         coalesce(position('archive_sales_cash_before_month' IN pg_get_functiondef(
           to_regprocedure('public.confirm_sales_cash_ledger(date,text)')
         ))>0,false) AS confirm_has_archive_hook
)
SELECT p.inspected_on AS inspected_on_kst,
       p.hypothetical_next_month AS hypothetical_next_month,
       s.prior_daily_count,
       s.prior_confirmed_count,
       s.prior_unconfirmed_count,
       s.invalid_confirmed_balance_count,
       s.prior_month_count,
       n.next_month_already_confirmed,
       r.confirmed_child_references_to_prior,
       e.prior_entries_would_be_deleted,
       a.prior_audit_rows_would_be_deleted,
       x.unexpected_fk_count,
       c.archived_before,
       (SELECT coalesce((SELECT confirmed_closing_balance FROM last_confirmed),
                        (SELECT closing_balance FROM last_archived),0)) AS expected_opening_balance,
       (SELECT coalesce((SELECT business_date FROM last_confirmed),
                        (SELECT last_confirmed_date FROM last_archived))) AS expected_source_date,
       f.archive_function_exists,f.confirm_has_archive_hook,
       CASE
         WHEN NOT f.archive_function_exists OR NOT f.confirm_has_archive_hook THEN 'CHECK_FUNCTION_SETUP'
         WHEN c.archived_before >= p.hypothetical_next_month THEN 'ALREADY_ARCHIVED'
         WHEN s.prior_daily_count=0 THEN 'SKIP_NO_PRIOR_DATA'
         WHEN n.next_month_already_confirmed>0 THEN 'SKIP_ALREADY_CONFIRMED_NEXT_MONTH'
         WHEN s.prior_unconfirmed_count>0 THEN 'SKIP_UNCONFIRMED_PRIOR_DAYS'
         WHEN r.confirmed_child_references_to_prior>0 THEN 'SKIP_CONFIRMED_CHILD_REFERENCE'
         WHEN s.invalid_confirmed_balance_count>0 THEN 'BLOCK_MISSING_CONFIRMED_BALANCE'
         WHEN x.unexpected_fk_count>0 THEN 'REVIEW_UNEXPECTED_FOREIGN_KEYS'
         ELSE 'CANDIDATE_ONLY_NOT_EXECUTED'
       END AS hypothetical_archive_status
FROM params p CROSS JOIN cutoff c CROSS JOIN prior_summary s
CROSS JOIN next_summary n CROSS JOIN referenced_later r CROSS JOIN entry_summary e
CROSS JOIN audit_summary a CROSS JOIN unexpected_fks x CROSS JOIN function_checks f;
