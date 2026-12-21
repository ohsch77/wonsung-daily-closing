-- 원성점 판매시재 | 과거 재마감 및 월별 정리 보호 체인 점검 (READ ONLY)
-- 운영 DB에서 실행해도 입력/수정/삭제가 발생하지 않습니다.
WITH f AS (
  SELECT
    lower(regexp_replace(pg_get_functiondef(to_regprocedure('public.archive_sales_cash_before_month(date,text)')),'\s+',' ','g')) AS archive_src,
    lower(regexp_replace(pg_get_functiondef(to_regprocedure('public.get_closing_readiness(date)')),'\s+',' ','g')) AS readiness_src,
    lower(regexp_replace(pg_get_functiondef(to_regprocedure('public.assert_closing_ready(date)')),'\s+',' ','g')) AS assert_src,
    lower(regexp_replace(pg_get_functiondef(to_regprocedure('public.close_daily_closing(date)')),'\s+',' ','g')) AS close_src,
    lower(regexp_replace(pg_get_functiondef(to_regprocedure('public.confirm_sales_cash_ledger(date,text)')),'\s+',' ','g')) AS confirm_src
),
state AS (
  SELECT
    (SELECT count(*) FROM public.sales_cash_archived_confirmed_days)::bigint AS archived_confirmed_day_count,
    (SELECT count(*) FROM public.sales_cash_monthly_balances)::bigint AS archived_month_count,
    (SELECT max(archived_before) FROM public.sales_cash_retention_checkpoint) AS archived_before,
    (SELECT count(*) FROM public.sales_cash_archived_confirmed_days a
      JOIN public.sales_cash_daily d ON d.business_date=a.business_date)::bigint AS archived_confirmed_days_still_present,
    (SELECT count(*) FROM public.sales_cash_audit_logs)::bigint AS audit_log_count
)
SELECT
  (f.archive_src IS NOT NULL AND f.readiness_src IS NOT NULL
   AND f.assert_src IS NOT NULL AND f.close_src IS NOT NULL AND f.confirm_src IS NOT NULL)
   AS all_functions_exist,
  (position('archive_sales_cash_before_month' IN f.confirm_src)>0)
   AS confirmed_day_calls_archive,
  (position('sales_cash_archived_confirmed_days' IN f.readiness_src)>0
   AND position('archived_confirmed' IN f.readiness_src)>0)
   AS readiness_accepts_archived_confirmed_day,
  (position('get_closing_readiness' IN f.assert_src)>0)
   AS closing_assert_uses_readiness,
  (position('assert_closing_ready' IN f.close_src)>0)
   AS close_daily_uses_closing_assert,
  (position('status is distinct from ''draft''' IN f.archive_src)>0)
   AS prior_draft_can_be_cleaned,
  (position('status is distinct from ''confirmed''' IN f.archive_src)>0)
   AS prior_editing_or_unknown_still_blocked,
  (position('later.status=''confirmed''' IN f.archive_src)>0)
   AS confirmed_successor_reference_guard,
  (position('delete from public.sales_cash_audit_logs' IN f.archive_src)=0)
   AS audit_logs_not_deleted_by_archive,
  (position('sales_cash_retention_checkpoint' IN f.archive_src)>0)
   AS archival_checkpoint_maintained,
  (SELECT relrowsecurity FROM pg_class WHERE oid='public.sales_cash_audit_logs'::regclass)
   AS audit_log_rls_enabled,
  (SELECT count(*)>0 FROM pg_policies WHERE schemaname='public'
    AND tablename='sales_cash_audit_logs'
    AND cmd='SELECT' AND qual LIKE '%is_active_sales_cash_user%')
   AS audit_log_select_restricted_to_active_users,
  st.archived_month_count,st.archived_confirmed_day_count,
  st.archived_before,st.archived_confirmed_days_still_present,
  st.audit_log_count
FROM f CROSS JOIN state st;
