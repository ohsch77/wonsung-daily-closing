-- 원성점 판매시재 작업 | 운영 DB 함수 원본검증 (조회 전용)
-- 최종 수정 SQL을 적용하기 전에 실행합니다. 데이터 변경 없음.
-- 2026-12-14에 확인한 함수 정의 기준의 MD5와 현재 값을 비교합니다.
WITH expected(signature, expected_md5) AS (
  VALUES
    ('public.save_sales_cash_day_input(date,bigint,bigint,bigint,jsonb,text)', 'd3a47eb682397e8e0ee1b5374ab1c1c3'),
    ('public.get_closing_readiness(date)', '0810af82b015372c0e006189f70eed62'),
    ('public.guard_confirmed_sales_cash_daily_mutation()', '956aa9a032bf28cc4b9625af8c19d727'),
    ('public.guard_confirmed_sales_cash_entry_mutation()', 'c6b82e60d4a117655b77642096d0252b')
)
SELECT e.signature,
       e.expected_md5,
       CASE WHEN to_regprocedure(e.signature) IS NULL THEN NULL
            ELSE md5(btrim(regexp_replace(pg_get_functiondef(to_regprocedure(e.signature)), '\\s+', ' ', 'g')))
       END AS current_md5,
       CASE WHEN to_regprocedure(e.signature) IS NULL THEN 'MISSING'
            WHEN md5(btrim(regexp_replace(pg_get_functiondef(to_regprocedure(e.signature)), '\\s+', ' ', 'g'))) = e.expected_md5
              THEN 'MATCH'
            ELSE 'CHANGED'
       END AS check_result
FROM expected e
ORDER BY e.signature;
