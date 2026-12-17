-- REAL PostgreSQL integration tests against isolated fixture tables.
-- NO production credentials, network access to Supabase or production SQL execution.
CREATE OR REPLACE FUNCTION public.it_assert(p_ok boolean,p_message text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
 IF p_ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL: %',p_message; END IF;
 RAISE NOTICE 'PASS: %',p_message;
END; $$;

CREATE OR REPLACE FUNCTION public.it_reset()
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
 TRUNCATE TABLE
  public.sales_cash_entries,
  public.sales_cash_audit_logs,
  public.sales_cash_daily,
  public.sales_cash_monthly_balances,
  public.sales_cash_archived_confirmed_days,
  public.sales_cash_retention_checkpoint,
  public.daily_closings,
  public.system_performance_batches,
  public.card_import_batches
 RESTART IDENTITY CASCADE;
END; $$;

-- A: Real confirmation archives confirmed+draft days, preserves audit and carryover.
DO $test$
DECLARE
 v_status jsonb;
 v_audit_before bigint;
 v_actor text := 'integration-test';
 v_failed boolean := false;
BEGIN
 PERFORM public.it_reset();
 PERFORM public.save_sales_cash_day_input('2026-12-14',32280,0,0,'[]'::jsonb,v_actor);
 UPDATE public.sales_cash_daily
    SET opening_balance=400000,opening_source_type='initial',actual_balance=432280
  WHERE business_date='2026-12-14';
 PERFORM public.confirm_sales_cash_ledger('2026-12-14',v_actor);
 PERFORM public.save_sales_cash_day_input('2026-12-15',NULL,0,0,'[]'::jsonb,v_actor);
 INSERT INTO public.sales_cash_audit_logs(business_date,entity_type,action,actor_name)
 VALUES ('2026-12-15','daily','create',v_actor);
 PERFORM public.it_assert((SELECT count(*) FROM public.sales_cash_daily)=2,
  'A01: pre-month two daily rows exist');
 v_audit_before := (SELECT count(*) FROM public.sales_cash_audit_logs);
 PERFORM public.save_sales_cash_day_input('2027-01-02',0,0,0,'[]'::jsonb,v_actor);
 PERFORM public.it_assert(
  (SELECT opening_balance=432280 FROM public.sales_cash_daily WHERE business_date='2027-01-02'),
  'A02: next-month draft opening auto-carries 432280');
 UPDATE public.sales_cash_daily SET actual_balance=432280 WHERE business_date='2027-01-02';
 PERFORM public.confirm_sales_cash_ledger('2027-01-02',v_actor);
 PERFORM public.it_assert(
  (SELECT count(*) FROM public.sales_cash_daily WHERE business_date<'2027-01-01')=0,
  'A03: actual prior-month daily rows deleted');
 PERFORM public.it_assert(
  (SELECT count(*) FROM public.sales_cash_entries e
    JOIN public.sales_cash_daily d ON d.id=e.daily_id
    WHERE d.business_date<'2027-01-01')=0,
  'A04: actual prior-month entries deleted');
 PERFORM public.it_assert(
  (SELECT opening_balance=400000 AND closing_balance=432280
     AND last_confirmed_date='2026-12-14'::date
   FROM public.sales_cash_monthly_balances WHERE month_start='2026-12-01'),
  'A05: previous month first-confirmed opening and last-confirmed closing retained');
 PERFORM public.it_assert(
   (SELECT count(*)=1 FROM public.sales_cash_archived_confirmed_days
    WHERE business_date='2026-12-14'),
  'A06: only confirmed past day remains in archive-day marker');
 PERFORM public.it_assert(
   (SELECT count(*)=0 FROM public.sales_cash_archived_confirmed_days
    WHERE business_date='2026-12-15'),
  'A07: prior-month draft gets no false confirmed marker');
 PERFORM public.it_assert(
   (SELECT count(*)=v_audit_before+1 FROM public.sales_cash_audit_logs),
  'A08: audit records retained after delete and new confirmation logged');
 PERFORM public.it_assert(
   (SELECT opening_balance=432280 AND opening_source_daily_id IS NULL AND
      status='confirmed' AND confirmed_closing_balance=432280
    FROM public.sales_cash_daily WHERE business_date='2027-01-02'),
  'A09: first next-month day confirmed, original amount kept and old FK detached');
 PERFORM public.it_assert(
   (SELECT archived_before='2027-01-01' FROM public.sales_cash_retention_checkpoint WHERE id=1),
  'A10: month retention checkpoint updated');
 -- Historical closing using original archived-confirmed readiness path.
 INSERT INTO public.system_performance_batches(report_date,dataset_type,snapshot_type,status,is_current)
 VALUES
 ('2026-12-14','sales','previous','applied',true),
 ('2026-12-14','sales','current','applied',true),
 ('2026-12-14','revenue','previous','applied',true),
 ('2026-12-14','revenue','current','applied',true);
 INSERT INTO public.card_import_batches(report_date,dataset_type,status)
 VALUES ('2026-12-14','approval','applied'),('2026-12-14','cancel','applied');
 v_status := public.get_closing_readiness('2026-12-14');
 PERFORM public.it_assert(
  (v_status #>> '{cash,status}')='archived_confirmed'
   AND (v_status #>> '{cash,ready}')::boolean=true
   AND (v_status ->> 'can_close')::boolean=true,
  'A11: archived confirmed day is eligible for reclose when other modules ready');
 INSERT INTO public.daily_closings(
 closing_date,status,revision_no,first_closed_at,first_closed_by)
 VALUES ('2026-12-14','editing',1,now()-interval '1 day',auth.uid());
 PERFORM public.close_daily_closing('2026-12-14');
 PERFORM public.it_assert(
 (SELECT status='closed' AND revision_no=2
  FROM public.daily_closings WHERE closing_date='2026-12-14'),
 'A12: original close_daily_closing finalizes historical reclose');
 v_status := public.get_closing_readiness('2026-12-15');
 PERFORM public.it_assert((v_status #>> '{cash,ready}')::boolean=false,
 'A13: deleted draft day cannot masquerade as historically confirmed');
 BEGIN
   PERFORM public.save_sales_cash_day_input('2026-12-15',0,0,0,'[]'::jsonb,v_actor);
 EXCEPTION WHEN OTHERS THEN
   v_failed := position('월별 정리가 완료된' IN SQLERRM)>0;
 END;
 PERFORM public.it_assert(v_failed,'A14: archived old month input blocked');
 PERFORM public.save_sales_cash_day_input('2027-01-03',0,0,0,'[]'::jsonb,v_actor);
 PERFORM public.it_assert(
 (SELECT opening_balance=432280 FROM public.sales_cash_daily WHERE business_date='2027-01-03'),
 'A15: later new-month day carries from previous new-month confirmed day');
 UPDATE public.sales_cash_daily SET actual_balance=432280 WHERE business_date='2027-01-03';
 PERFORM public.confirm_sales_cash_ledger('2027-01-03',v_actor);
 PERFORM public.it_assert(
 (SELECT count(*)=1 FROM public.sales_cash_monthly_balances
   WHERE month_start='2026-12-01'),
 'A16: subsequent confirmation does not duplicate prior-month snapshot');
 PERFORM public.save_sales_cash_day_input('2027-02-02',0,0,0,'[]'::jsonb,v_actor);
 UPDATE public.sales_cash_daily SET actual_balance=432280 WHERE business_date='2027-02-02';
 PERFORM public.confirm_sales_cash_ledger('2027-02-02',v_actor);
 PERFORM public.it_assert(
 (SELECT opening_balance=432280 AND closing_balance=432280
   FROM public.sales_cash_monthly_balances WHERE month_start='2027-01-01'),
 'A17: second month rollover stores January balances');
 PERFORM public.it_assert(
 (SELECT count(*)=2 FROM public.sales_cash_monthly_balances),
 'A18: two monthly snapshots preserved across two rollovers');
 PERFORM public.it_assert(
 (SELECT count(*)=2 FROM public.sales_cash_archived_confirmed_days
  WHERE month_start='2027-01-01'),
 'A19: following month January confirmed-day markers saved');
 PERFORM public.it_assert(
 (SELECT count(*)=1 FROM public.sales_cash_daily WHERE business_date='2027-02-02'),
 'A20: February confirmed row remains after January removal');
END;
$test$;

-- B: Confirmation with actual/expected mismatch must not run archive.
DO $test$
DECLARE v_caught boolean:=false;
BEGIN
 PERFORM public.it_reset();
 PERFORM public.save_sales_cash_day_input('2026-12-14',0,0,0,'[]'::jsonb,'tester');
 UPDATE public.sales_cash_daily SET actual_balance=0 WHERE business_date='2026-12-14';
 PERFORM public.confirm_sales_cash_ledger('2026-12-14','tester');
 PERFORM public.save_sales_cash_day_input('2027-01-02',10,0,0,'[]'::jsonb,'tester');
 UPDATE public.sales_cash_daily SET actual_balance=0 WHERE business_date='2027-01-02';
 BEGIN
  PERFORM public.confirm_sales_cash_ledger('2027-01-02','tester');
 EXCEPTION WHEN OTHERS THEN
  v_caught := position('시재 차액' IN SQLERRM)>0;
 END;
 PERFORM public.it_assert(v_caught,'B01: confirmation blocked on unbalanced cash');
 PERFORM public.it_assert(
  (SELECT count(*)=1 FROM public.sales_cash_daily WHERE business_date<'2027-01-01'),
  'B02: failed confirmation retains old daily details');
 PERFORM public.it_assert(
  (SELECT count(*)=0 FROM public.sales_cash_retention_checkpoint),
  'B03: failed confirmation does not update archival checkpoint');
END;
$test$;

-- C: Prior-month editing must be protected.
DO $test$
DECLARE v_caught boolean:=false; v_removed integer;
BEGIN
 PERFORM public.it_reset();
 PERFORM public.save_sales_cash_day_input('2026-12-14',0,0,0,'[]'::jsonb,'tester');
 UPDATE public.sales_cash_daily SET actual_balance=0 WHERE business_date='2026-12-14';
 PERFORM public.confirm_sales_cash_ledger('2026-12-14','tester');
 UPDATE public.sales_cash_daily
  SET status='editing',edit_reason='의도적 테스트 수정모드'
  WHERE business_date='2026-12-14';
 PERFORM public.save_sales_cash_day_input('2027-01-02',0,0,0,'[]'::jsonb,'tester');
 UPDATE public.sales_cash_daily SET actual_balance=0 WHERE business_date='2027-01-02';
 BEGIN
  PERFORM public.confirm_sales_cash_ledger('2027-01-02','tester');
 EXCEPTION WHEN OTHERS THEN
  v_caught := position('수정모드' IN SQLERRM)>0;
 END;
 PERFORM public.it_assert(v_caught,'C01: prior-month editing blocks next confirmation');
 v_removed := public.archive_sales_cash_before_month('2027-01-02','tester');
 PERFORM public.it_assert(v_removed=0,'C02: direct archive refuses editing past rows');
 PERFORM public.it_assert(
 (SELECT status='editing' FROM public.sales_cash_daily WHERE business_date='2026-12-14'),
 'C03: editing source row not deleted');
END;
$test$;

-- D: A confirmed current-month row referencing old month prevents archive.
DO $test$
DECLARE v_removed integer;
BEGIN
 PERFORM public.it_reset();
 PERFORM public.save_sales_cash_day_input('2026-12-14',0,0,0,'[]'::jsonb,'tester');
 UPDATE public.sales_cash_daily SET actual_balance=0 WHERE business_date='2026-12-14';
 PERFORM public.confirm_sales_cash_ledger('2026-12-14','tester');
 PERFORM public.save_sales_cash_day_input('2027-01-02',0,0,0,'[]'::jsonb,'tester');
 UPDATE public.sales_cash_daily SET status='confirmed',actual_balance=0,
  confirmed_closing_balance=0,confirmed_at=now()
  WHERE business_date='2027-01-02';
 v_removed := public.archive_sales_cash_before_month('2027-01-03','tester');
 PERFORM public.it_assert(v_removed=0,
 'D01: archive blocked when later confirmed row still references old month');
 PERFORM public.it_assert(
 (SELECT count(*)=1 FROM public.sales_cash_daily WHERE business_date<'2027-01-01'),
 'D02: referenced old source is preserved');
END;
$test$;

-- E: Draft-only previous month may be deleted without inventing monthly balances.
DO $test$
BEGIN
 PERFORM public.it_reset();
 PERFORM public.save_sales_cash_day_input('2026-12-15',NULL,0,0,'[]'::jsonb,'tester');
 PERFORM public.save_sales_cash_day_input('2027-01-02',0,0,0,'[]'::jsonb,'tester');
 UPDATE public.sales_cash_daily SET actual_balance=0 WHERE business_date='2027-01-02';
 PERFORM public.confirm_sales_cash_ledger('2027-01-02','tester');
 PERFORM public.it_assert(
 (SELECT count(*)=0 FROM public.sales_cash_daily WHERE business_date<'2027-01-01'),
 'E01: draft-only month rows deleted');
 PERFORM public.it_assert(
 (SELECT count(*)=0 FROM public.sales_cash_monthly_balances),
 'E02: no fabricated monthly closing balance for draft-only month');
 PERFORM public.it_assert(
 (SELECT count(*)=0 FROM public.sales_cash_archived_confirmed_days),
 'E03: draft-only month produces no confirmed-day markers');
END;
$test$;

-- F: Error after archive starts must roll back entire confirmation transaction.
CREATE OR REPLACE FUNCTION public.it_force_after_archive_error()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF NEW.business_date='2027-01-02'::date AND NEW.status='confirmed'
 THEN RAISE EXCEPTION 'ISOLATED_TEST_EXPECTED_FORCE_ROLLBACK'; END IF;
 RETURN NEW;
END; $$;
CREATE TRIGGER zz_it_force_error
AFTER UPDATE ON public.sales_cash_daily
FOR EACH ROW EXECUTE FUNCTION public.it_force_after_archive_error();

DO $test$
DECLARE v_caught boolean:=false;
BEGIN
 PERFORM public.it_reset();
 PERFORM public.save_sales_cash_day_input('2026-12-14',0,0,0,'[]'::jsonb,'tester');
 UPDATE public.sales_cash_daily SET actual_balance=0 WHERE business_date='2026-12-14';
 PERFORM public.confirm_sales_cash_ledger('2026-12-14','tester');
 PERFORM public.save_sales_cash_day_input('2027-01-02',0,0,0,'[]'::jsonb,'tester');
 UPDATE public.sales_cash_daily SET actual_balance=0 WHERE business_date='2027-01-02';
 BEGIN
  PERFORM public.confirm_sales_cash_ledger('2027-01-02','tester');
 EXCEPTION WHEN OTHERS THEN
  v_caught := position('ISOLATED_TEST_EXPECTED_FORCE_ROLLBACK' IN SQLERRM)>0;
 END;
 PERFORM public.it_assert(v_caught,'F01: forced after-archive failure occurred');
 PERFORM public.it_assert(
 (SELECT status='confirmed' FROM public.sales_cash_daily WHERE business_date='2026-12-14'),
 'F02: previously deleted old confirmed daily restored by transaction rollback');
 PERFORM public.it_assert(
 (SELECT count(*)=0 FROM public.sales_cash_monthly_balances),
 'F03: monthly snapshot also rolled back');
 PERFORM public.it_assert(
 (SELECT count(*)=0 FROM public.sales_cash_archived_confirmed_days),
 'F04: confirmed archive markers also rolled back');
 PERFORM public.it_assert(
 (SELECT count(*)=0 FROM public.sales_cash_retention_checkpoint),
 'F05: archival checkpoint also rolled back');
 PERFORM public.it_assert(
 (SELECT status='draft' FROM public.sales_cash_daily WHERE business_date='2027-01-02'),
 'F06: attempted current-day confirmation also rolled back');
END;
$test$;
DROP TRIGGER zz_it_force_error ON public.sales_cash_daily;

SELECT 'ALL INTEGRATION ASSERTIONS PASSED' AS integration_result;
