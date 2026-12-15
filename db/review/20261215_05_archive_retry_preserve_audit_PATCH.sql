-- 원성점 판매시재 월별 정리 최소 보완 | 2026-12-15
-- 기존 02 전체 SQL을 다시 실행하지 말고 이 파일 05만 적용.
-- 변경 대상: public.archive_sales_cash_before_month(date,text) 함수 정의 1개.
-- 이 파일 실행 중 기존 데이터 삭제/시재 확정 없음.
-- 이후 정상 판매시재 확정 시 이전 월 상세자료가 정리될 수 있음.
BEGIN;
DO $precheck$
DECLARE
  v_oid oid;
  v_source text;
  v_normalized text;
  v_is_security_definer boolean;
BEGIN
  v_oid := to_regprocedure('public.archive_sales_cash_before_month(date,text)');
  IF v_oid IS NULL THEN RAISE EXCEPTION '기존 월별 정리 함수가 없습니다.'; END IF;
  SELECT pg_get_functiondef(oid), prosecdef
    INTO v_source, v_is_security_definer
    FROM pg_proc WHERE oid=v_oid;
  v_normalized := lower(regexp_replace(v_source, '\s+', ' ', 'g'));
  IF NOT v_is_security_definer
     OR strpos(v_normalized, 'delete from public.sales_cash_audit_logs')=0
     OR strpos(v_normalized, 'delete from public.sales_cash_entries')=0
     OR strpos(v_normalized, 'delete from public.sales_cash_daily')=0
     OR strpos(v_normalized, 'sales_cash_retention_checkpoint')=0
     OR strpos(v_normalized, 'where business_date >= v_month_start and business_date < (v_month_start + interval ''1 month'')::date and status = ''confirmed''')=0
     OR strpos(v_normalized, 'sales_cash_archived_confirmed_days')=0 THEN
    RAISE EXCEPTION '현재 DB 함수가 검토한 원본과 달라 수정 중단.';
  END IF;
END;
$precheck$;

CREATE OR REPLACE FUNCTION public.archive_sales_cash_before_month(
  p_business_date date, p_actor_name text
) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare
  v_month_start date;
  v_archived_before date;
  v_first_opening bigint;
  v_last_closing bigint;
  v_last_date date;
  v_one_month date;
  v_removed_count integer := 0;
begin
  if auth.uid() is null or not public.is_active_sales_cash_user() then
    raise exception '판매시재 월별 정리는 활성 매니저만 수행할 수 있습니다.';
  end if;
  if p_business_date is null then
    raise exception '기준일이 없습니다.';
  end if;
  v_month_start := date_trunc('month', p_business_date)::date;
  perform pg_advisory_xact_lock(hashtext('sales_cash_archive:' || v_month_start::text)::bigint);

  -- 정리 대상 행을 잠가 확인 중에 다른 사용자가 수정모드로 전환하지 못하도록 한다.
  perform 1 from public.sales_cash_daily
    where business_date < v_month_start
    order by business_date
    for update;

  select archived_before into v_archived_before
  from public.sales_cash_retention_checkpoint where id=1 for update;
  if v_archived_before is not null and v_archived_before >= v_month_start then
    return 0;
  end if;

  -- 첫 확정에서 보류되더라도 이후 판매시재 확정 시 안전조건을 재검사한다.
  -- 후속 확정일이 이전 월 시재를 참조하면 아래의 보호 조건에 따라 계속 보류한다.
  if not exists (select 1 from public.sales_cash_daily where business_date < v_month_start) then
    return 0;
  end if;

  -- 수정중/미확정인 과거 일자의 상세를 안전하게 보호한다.
  if exists (
    select 1 from public.sales_cash_daily
    where business_date < v_month_start and status <> 'confirmed'
  ) then
    return 0;
  end if;

  if exists (
    select 1 from public.sales_cash_daily later
    join public.sales_cash_daily older on older.id = later.opening_source_daily_id
    where older.business_date < v_month_start
      and later.business_date >= v_month_start
      and later.status='confirmed'
  ) then
    return 0;
  end if;

  for v_one_month in
    select distinct date_trunc('month',business_date)::date
    from public.sales_cash_daily where business_date < v_month_start order by 1
  loop
    select opening_balance into v_first_opening
    from public.sales_cash_daily
    where business_date >= v_one_month
      and business_date < (v_one_month + interval '1 month')::date
    order by business_date asc limit 1;

    select confirmed_closing_balance, business_date
      into v_last_closing, v_last_date
    from public.sales_cash_daily
    where business_date >= v_one_month
      and business_date < (v_one_month + interval '1 month')::date
      and status='confirmed'
    order by business_date desc limit 1;

    if v_last_date is null or v_last_closing is null then
      raise exception '확정 잔액이 누락된 월의 자료를 정리할 수 없습니다: %',v_one_month;
    end if;

    insert into public.sales_cash_monthly_balances
      (month_start, opening_balance, closing_balance, last_confirmed_date, archived_by)
    values
      (v_one_month, v_first_opening, v_last_closing, v_last_date,
       nullif(trim(coalesce(p_actor_name,'')), ''))
    on conflict(month_start) do nothing;
  end loop;

  insert into public.sales_cash_archived_confirmed_days(business_date,month_start)
  select business_date, date_trunc('month',business_date)::date
  from public.sales_cash_daily
  where business_date < v_month_start and status='confirmed'
  on conflict(business_date) do nothing;

  select count(*)::integer into v_removed_count
  from public.sales_cash_daily where business_date < v_month_start;

  update public.sales_cash_daily later
  set opening_source_daily_id=null, updated_at=now()
  where later.business_date >= v_month_start
    and later.opening_source_daily_id in (
      select id from public.sales_cash_daily where business_date < v_month_start
    );

  -- 확정 보호 트리거는 끄지 않는다. 기존 허용 전환 후 같은 거래에서 정리한다.
  update public.sales_cash_daily
  set status='editing',
      edit_reason='월말 이월금액 보존 후 상세자료 정리',
      edit_started_at=now(),
      edit_started_by=nullif(trim(coalesce(p_actor_name,'')), ''),
      updated_by=nullif(trim(coalesce(p_actor_name,'')), '')
  where business_date < v_month_start and status='confirmed';

  delete from public.sales_cash_entries e using public.sales_cash_daily d
  where e.daily_id=d.id and d.business_date < v_month_start;

  -- 감사로그 보존: 거래 상세 정리 후에도 변경 이력은 삭제하지 않는다.
  -- sales_cash_audit_logs.target_id는 외래키가 없으므로 원본 삭제 후에도 이력 보존.

  delete from public.sales_cash_daily where business_date < v_month_start;

  insert into public.sales_cash_retention_checkpoint(id,archived_before)
  values(1,v_month_start)
  on conflict(id) do update
    set archived_before=greatest(public.sales_cash_retention_checkpoint.archived_before,excluded.archived_before),
        updated_at=now();

  return v_removed_count;
end;
$function$;
COMMIT;
