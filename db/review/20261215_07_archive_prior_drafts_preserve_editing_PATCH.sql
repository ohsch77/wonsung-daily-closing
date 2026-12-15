-- LG 베스트샵 원성점 | 2026-12-15 월별 정리: 전월 draft 포함 + 감사로그 보존
-- 기존 DB의 02/05 함수 설치 이후 이 패치 하나만 적용하세요.
-- 이번 파일은 archive_sales_cash_before_month(date,text) 함수 1개만 교체합니다.
-- 실행 자체는 시재/상세자료를 삭제하지 않습니다.
-- 단, 적용 후 새달 시재를 실제 확정하면 이전 월의 상세자료가 삭제될 수 있습니다.
-- editing 및 알 수 없는 상태의 과거 행은 삭제 보류하며 draft만 추가 허용합니다.
BEGIN;
DO $precheck$
DECLARE
  v_code text;
  v_is_definer boolean;
BEGIN
  SELECT lower(regexp_replace(pg_get_functiondef(p.oid), '\s+', ' ', 'g')),
         p.prosecdef
  INTO v_code, v_is_definer
  FROM pg_proc p
  WHERE p.oid=to_regprocedure('public.archive_sales_cash_before_month(date,text)');
  IF v_code IS NULL OR NOT v_is_definer
     OR strpos(v_code,'status <> ''confirmed''')=0
     OR strpos(v_code,'confirmed_child_references_to_prior')>0
     OR strpos(v_code,'later.status=''confirmed''')=0
     OR strpos(v_code,'sales_cash_retention_checkpoint')=0
     OR strpos(v_code,'sales_cash_archived_confirmed_days')=0
     OR strpos(v_code,'delete from public.sales_cash_entries')=0
     OR strpos(v_code,'delete from public.sales_cash_daily')=0
  THEN
    RAISE EXCEPTION '현재 판매시재 정리 함수가 예상한 02/05 구조와 다릅니다. 실행을 중단합니다.';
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

  -- 이전 월의 단순 중간저장(draft)은 거래 상세 정리 대상에 포함한다.
  -- 수정모드(editing) 및 알 수 없는 상태는 확정 이력 보호를 위해 정리 보류.
  if exists (
    select 1 from public.sales_cash_daily
    where business_date < v_month_start
      and status is distinct from 'confirmed'
      and status is distinct from 'draft'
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
    -- 월초 이월은 해당 월의 실제 첫 확정일을 기준으로 보존한다.
    -- 미확정 초안의 임시 이월금액은 월초 잔액으로 사용하지 않는다.
    select opening_balance into v_first_opening
    from public.sales_cash_daily
    where business_date >= v_one_month
      and business_date < (v_one_month + interval '1 month')::date
      and status = 'confirmed'
    order by business_date asc limit 1;

    select confirmed_closing_balance, business_date
      into v_last_closing, v_last_date
    from public.sales_cash_daily
    where business_date >= v_one_month
      and business_date < (v_one_month + interval '1 month')::date
      and status='confirmed'
    order by business_date desc limit 1;

    -- 해당 월에 draft만 존재하면 월별 확정 잔액을 만들지 않고 초안만 정리한다.
    -- 월별 실제 확정일은 있으나 확정 잔액이 없으면 그대로 오류 처리한다.
    if v_last_date is null then
      continue;
    end if;
    if v_last_closing is null or v_first_opening is null then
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
