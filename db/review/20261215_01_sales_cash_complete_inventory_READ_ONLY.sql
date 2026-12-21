-- 원성점 판매시재 DB 함수/보호장치 점검 (조회 전용, 2026-12-15)
-- 입력·수정·삭제는 수행하지 않습니다. 결과 CSV를 저장해 검토합니다.
-- 이 파일은 과거 MD5 기준값에 의존하지 않고 실제 정의를 수집합니다.
WITH functions AS (
 SELECT 'FUNCTION' AS kind, p.oid::regprocedure::text AS object_name,
        md5(pg_get_functiondef(p.oid)) AS source_md5,
        pg_get_functiondef(p.oid) AS definition
 FROM pg_proc p JOIN pg_namespace n ON p.pronamespace=n.oid
 WHERE n.nspname='public'
   AND (p.proname LIKE '%sales_cash%'
        OR p.proname IN ('get_closing_readiness','close_daily_closing','get_daily_closing_state'))
), triggers AS (
 SELECT 'TRIGGER' AS kind,
        format('%I.%I.%I',n.nspname,c.relname,t.tgname) AS object_name,
        NULL::text AS source_md5, pg_get_triggerdef(t.oid) AS definition
 FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid
 JOIN pg_namespace n ON n.oid=c.relnamespace
 WHERE n.nspname='public' AND c.relname LIKE 'sales_cash%' AND NOT t.tgisinternal
), columns AS (
 SELECT 'COLUMN' AS kind,format('%I.%I.%I',table_schema,table_name,column_name) AS object_name,
        NULL::text AS source_md5,
        jsonb_build_object('type',data_type,'nullable',is_nullable,'default',column_default)::text AS definition
 FROM information_schema.columns
 WHERE table_schema='public' AND table_name LIKE 'sales_cash%'
)
SELECT * FROM functions
UNION ALL SELECT * FROM triggers
UNION ALL SELECT * FROM columns
ORDER BY kind,object_name;
