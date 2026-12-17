-- LG 베스트샵 원성점 | 전월 draft 자료 정리 함수 검사 (조회 전용)
-- 07 SQL 적용 후 실행. INSERT/UPDATE/DELETE/CREATE 및 데이터 변경 없음.
WITH source AS (
  SELECT lower(regexp_replace(
    pg_get_functiondef(to_regprocedure('public.archive_sales_cash_before_month(date,text)')),
    '\s+', ' ', 'g'
  )) AS body
),
period AS (
  SELECT (date_trunc('month',now() AT TIME ZONE 'Asia/Seoul') + interval '1 month')::date AS next_month
),
previous_rows AS (
  SELECT
    count(*) FILTER (WHERE status='draft')::bigint AS prior_draft_count,
    count(*) FILTER (WHERE status='editing')::bigint AS prior_editing_count,
    count(*) FILTER (WHERE status='confirmed')::bigint AS prior_confirmed_count
  FROM public.sales_cash_daily d CROSS JOIN period p
  WHERE d.business_date < p.next_month
)
SELECT
  s.body IS NOT NULL AS archive_function_exists,
  position('and status is distinct from ''draft''' in s.body)>0
      AS prior_draft_allowed_for_cleanup,
  position('and status is distinct from ''confirmed''' in s.body)>0
      AS unrecognized_status_protected,
  position('where business_date < v_month_start and status <> ''confirmed''' in s.body)=0
      AS old_all_unconfirmed_block_removed,
  position('if v_last_date is null then continue;' in s.body)>0
      AS draft_only_month_skipped_safely,
  position('and status = ''confirmed'' order by business_date asc' in s.body)>0
      AS monthly_opening_from_first_confirmed_day,
  position('delete from public.sales_cash_audit_logs' in s.body)=0
      AS audit_logs_preserved,
  position('delete from public.sales_cash_entries' in s.body)>0
      AS historical_entry_cleanup_retained,
  position('delete from public.sales_cash_daily' in s.body)>0
      AS historical_daily_cleanup_retained,
  position('later.status=''confirmed''' in s.body)>0
      AS confirmed_child_reference_protected,
  position('sales_cash_retention_checkpoint' in s.body)>0
      AS archive_checkpoint_retained,
  p.next_month AS inspected_transition_month,
  d.prior_draft_count,
  d.prior_editing_count,
  d.prior_confirmed_count
FROM source s CROSS JOIN period p CROSS JOIN previous_rows d;
