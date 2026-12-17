-- 원성점 판매시재 | 월별 정리 무변경 시나리오 검증 (2026-12-15)
-- READ ONLY: 실제 INSERT, UPDATE, DELETE, CREATE, RPC 호출을 수행하지 않습니다.
-- 이 SQL은 함수의 조건을 모형화한 테스트이므로 실제 삭제 트랜잭션의 성공을 보증하지 않습니다.
WITH scenarios (
  test_id, previous_daily, previous_confirmed, previous_draft,
  previous_editing, previous_other, descendant_confirmed_fk,
  already_archived, missing_final_balance, next_month_already_confirmed,
  expected_result
) AS (
  VALUES
    ('S01_CONFIRMED_PLUS_DRAFT',11,10,1,0,0,0,false,false,0,'ELIGIBLE'),
    ('S02_EDITING_PROTECTED',11,10,0,1,0,0,false,false,0,'BLOCK_EDITING_OR_UNKNOWN'),
    ('S03_CONFIRMED_DESCENDANT_PROTECTED',10,10,0,0,0,1,false,false,1,'BLOCK_CONFIRMED_REFERENCE'),
    ('S04_DRAFT_ONLY_PREVIOUS_MONTH',1,0,1,0,0,0,false,false,0,'ELIGIBLE_DRAFT_ONLY'),
    ('S05_ALREADY_ARCHIVED',0,0,0,0,0,0,true,false,1,'SKIP_ALREADY_ARCHIVED'),
    ('S06_NO_PRIOR_DATA',0,0,0,0,0,0,false,false,0,'SKIP_NO_PREVIOUS_DATA'),
    ('S07_MISSING_CONFIRMED_BALANCE',2,2,0,0,0,0,false,true,0,'BLOCK_INVALID_CONFIRMED_BALANCE'),
    ('S08_RETRY_AFTER_NEXT_CONFIRMED',10,10,0,0,0,0,false,false,1,'ELIGIBLE'),
    ('S09_UNKNOWN_STATUS_PROTECTED',3,2,0,0,1,0,false,false,0,'BLOCK_EDITING_OR_UNKNOWN')
),
simulation AS (
  SELECT
    test_id, expected_result,
    CASE
      WHEN already_archived THEN 'SKIP_ALREADY_ARCHIVED'
      WHEN previous_daily=0 THEN 'SKIP_NO_PREVIOUS_DATA'
      WHEN previous_editing>0 OR previous_other>0 THEN 'BLOCK_EDITING_OR_UNKNOWN'
      WHEN descendant_confirmed_fk>0 THEN 'BLOCK_CONFIRMED_REFERENCE'
      WHEN missing_final_balance THEN 'BLOCK_INVALID_CONFIRMED_BALANCE'
      WHEN previous_confirmed=0 THEN 'ELIGIBLE_DRAFT_ONLY'
      ELSE 'ELIGIBLE'
    END AS calculated_result
  FROM scenarios
),
snapshot AS (
  SELECT
    (date_trunc('month',now() AT TIME ZONE 'Asia/Seoul') + interval '1 month')::date AS hypothetical_next_month,
    (SELECT archived_before FROM public.sales_cash_retention_checkpoint WHERE id=1) AS archived_before
),
live_rows AS (
  SELECT
    count(*)::bigint AS previous_daily,
    count(*) FILTER (WHERE d.status='confirmed')::bigint AS previous_confirmed,
    count(*) FILTER (WHERE d.status='draft')::bigint AS previous_draft,
    count(*) FILTER (WHERE d.status='editing')::bigint AS previous_editing,
    count(*) FILTER (WHERE d.status NOT IN ('confirmed','draft','editing') OR d.status IS NULL)::bigint AS previous_other,
    count(*) FILTER (WHERE d.status='confirmed' AND d.confirmed_closing_balance IS NULL)::bigint AS missing_balance_rows
  FROM public.sales_cash_daily d CROSS JOIN snapshot t
  WHERE d.business_date<t.hypothetical_next_month
),
live_references AS (
  SELECT count(*)::bigint AS confirmed_later_references
  FROM public.sales_cash_daily later
  JOIN public.sales_cash_daily older ON older.id=later.opening_source_daily_id
  CROSS JOIN snapshot t
  WHERE older.business_date<t.hypothetical_next_month
    AND later.business_date>=t.hypothetical_next_month
    AND later.status='confirmed'
),
last_confirmed AS (
  SELECT d.business_date,d.confirmed_closing_balance
  FROM public.sales_cash_daily d CROSS JOIN snapshot t
  WHERE d.business_date<t.hypothetical_next_month AND d.status='confirmed'
  ORDER BY d.business_date DESC LIMIT 1
),
function_source AS (
  SELECT lower(regexp_replace(
    pg_get_functiondef(to_regprocedure('public.archive_sales_cash_before_month(date,text)')),
    '\s+',' ','g'
  )) AS src
),
function_assert AS (
  SELECT
    (src IS NOT NULL
     AND position('status is distinct from ''draft''' IN src)>0
     AND position('status is distinct from ''confirmed''' IN src)>0
     AND position('later.status=''confirmed''' IN src)>0
     AND position('delete from public.sales_cash_audit_logs' IN src)=0
     AND position('sales_cash_retention_checkpoint' IN src)>0) AS source_guards_pass
  FROM function_source
),
live_eval AS (
  SELECT CASE
    WHEN t.archived_before>=t.hypothetical_next_month THEN 'SKIP_ALREADY_ARCHIVED'
    WHEN d.previous_daily=0 THEN 'SKIP_NO_PREVIOUS_DATA'
    WHEN d.previous_editing>0 OR d.previous_other>0 THEN 'BLOCK_EDITING_OR_UNKNOWN'
    WHEN r.confirmed_later_references>0 THEN 'BLOCK_CONFIRMED_REFERENCE'
    WHEN d.missing_balance_rows>0 THEN 'BLOCK_INVALID_CONFIRMED_BALANCE'
    WHEN d.previous_confirmed=0 THEN 'ELIGIBLE_DRAFT_ONLY'
    ELSE 'ELIGIBLE'
    END AS calculated_result,
    jsonb_build_object(
      '가상_다음월',t.hypothetical_next_month,
      '이미_정리된_기준일',t.archived_before,
      '확정',d.previous_confirmed,
      '중간저장',d.previous_draft,
      '수정중',d.previous_editing,
      '알수없는상태',d.previous_other,
      '후속확정참조',r.confirmed_later_references,
      '잔액누락',d.missing_balance_rows,
      '마지막확정일',(SELECT business_date FROM last_confirmed),
      '마지막확정잔액',(SELECT confirmed_closing_balance FROM last_confirmed)
    ) AS details,
    f.source_guards_pass
  FROM snapshot t CROSS JOIN live_rows d CROSS JOIN live_references r CROSS JOIN function_assert f
)
SELECT test_id AS test_name,
       expected_result,
       calculated_result,
       (expected_result=calculated_result) AS passed,
       NULL::jsonb AS details
FROM simulation
UNION ALL
SELECT 'LIVE_READ_ONLY_PREVIEW', 'DATA_DEPENDENT',
       calculated_result, source_guards_pass, details
FROM live_eval
ORDER BY test_name;
