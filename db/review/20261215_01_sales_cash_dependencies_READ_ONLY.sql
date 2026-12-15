-- 원성점 판매시재 | 누락된 의존 함수·테이블·트리거 확인
-- READ ONLY: 테이블 내용이나 함수 정의를 변경하지 않습니다.
-- 운영 DB 결과를 CSV로 저장하여 검토합니다.
WITH function_definitions AS (
  SELECT 'function'::text AS section,
         format('%I.%I(%s)', ns.nspname, fn.proname, pg_get_function_identity_arguments(fn.oid)) AS item,
         pg_get_functiondef(fn.oid) AS details
    FROM pg_proc fn JOIN pg_namespace ns ON ns.oid = fn.pronamespace
   WHERE ns.nspname = 'public'
     AND (fn.proname LIKE '%sales_cash%'
       OR fn.proname IN ('get_closing_readiness', 'close_daily_closing', 'assert_closing_ready',
                        'get_daily_closing_state',
                        'guard_confirmed_sales_cash_daily_mutation',
                        'guard_confirmed_sales_cash_entry_mutation'))
),
table_inventory AS (
  SELECT 'table'::text AS section,
         format('%I.%I', ns.nspname, rel.relname) AS item,
         jsonb_build_object('table_type', rel.relkind,
                            'row_security_enabled', rel.relrowsecurity,
                            'row_security_forced', rel.relforcerowsecurity)::text AS details
  FROM pg_class rel JOIN pg_namespace ns ON ns.oid = rel.relnamespace
  WHERE ns.nspname='public' AND rel.relkind IN ('r','p','v','m')
    AND (rel.relname LIKE 'sales_cash%' OR rel.relname LIKE '%cash%monthly%')
),
columns AS (
  SELECT 'column'::text AS section,
         format('%I.%I.%I', c.table_schema, c.table_name, c.column_name) AS item,
         jsonb_build_object('ordinal_position',c.ordinal_position,
                            'data_type',c.data_type,'nullable',c.is_nullable,
                            'default',c.column_default)::text AS details
  FROM information_schema.columns c
  WHERE c.table_schema='public'
    AND (c.table_name LIKE 'sales_cash%' OR c.table_name LIKE '%cash%monthly%')
),
constraints AS (
  SELECT 'constraint'::text AS section,
         format('%I.%I.%I', ns.nspname, rel.relname, cn.conname) AS item,
         pg_get_constraintdef(cn.oid) AS details
  FROM pg_constraint cn JOIN pg_class rel ON rel.oid=cn.conrelid
                         JOIN pg_namespace ns ON ns.oid=rel.relnamespace
  WHERE ns.nspname='public'
    AND (rel.relname LIKE 'sales_cash%' OR rel.relname LIKE '%cash%monthly%'
         OR (cn.contype='f' AND cn.confrelid IN
             (SELECT oid FROM pg_class WHERE relname LIKE 'sales_cash%')))
),
triggers AS (
  SELECT 'trigger'::text AS section,
         format('%I.%I.%I',ns.nspname,rel.relname,tg.tgname) AS item,
         pg_get_triggerdef(tg.oid) AS details
  FROM pg_trigger tg JOIN pg_class rel ON rel.oid=tg.tgrelid
                     JOIN pg_namespace ns ON ns.oid=rel.relnamespace
  WHERE ns.nspname='public' AND NOT tg.tgisinternal
    AND rel.relname LIKE 'sales_cash%'
),
policies AS (
  SELECT 'rls_policy'::text AS section,
         format('%I.%I.%I',pol.schemaname,pol.tablename,pol.policyname) AS item,
         jsonb_build_object('roles',pol.roles,'command',pol.cmd,
                            'using',pol.qual,'with_check',pol.with_check)::text AS details
  FROM pg_policies pol
  WHERE pol.schemaname='public' AND pol.tablename LIKE 'sales_cash%'
)
SELECT section,item,details FROM function_definitions
UNION ALL SELECT section,item,details FROM table_inventory
UNION ALL SELECT section,item,details FROM columns
UNION ALL SELECT section,item,details FROM constraints
UNION ALL SELECT section,item,details FROM triggers
UNION ALL SELECT section,item,details FROM policies
ORDER BY section,item;
