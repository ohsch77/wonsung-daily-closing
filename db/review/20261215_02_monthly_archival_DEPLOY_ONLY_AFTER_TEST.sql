-- REVIEW ONLY: 운영 DB 적용 전 백업, 별도 테스트, 함수 해시 검사 필수.
-- 업로드한 2026-12-15 운영 DB 정의를 원본으로 사용합니다.
-- 이전 월 확정 시재의 거래/감사 상세가 자동으로 영구 삭제될 수 있습니다.
BEGIN;
DO $guard$
BEGIN
  IF md5(btrim(regexp_replace(pg_get_functiondef('public.save_sales_cash_day_input(date,bigint,bigint,bigint,jsonb,text)'::regprocedure), '\s+', ' ', 'g'))) <> 'd3a47eb682397e8e0ee1b5374ab1c1c3' THEN
    RAISE EXCEPTION '원본 저장 함수가 변경되었습니다. 적용을 중단합니다.';
  END IF;
  IF md5(btrim(regexp_replace(pg_get_functiondef('public.get_closing_readiness(date)'::regprocedure), '\s+', ' ', 'g'))) <> '0810af82b015372c0e006189f70eed62' THEN
    RAISE EXCEPTION '원본 마감 준비 함수가 변경되었습니다. 적용을 중단합니다.';
  END IF;
  IF md5(btrim(regexp_replace(pg_get_functiondef('public.confirm_sales_cash_ledger(date,text)'::regprocedure), '\s+', ' ', 'g'))) <> 'bf99e83373001ff8aa48ced3688fd1e5' THEN
    RAISE EXCEPTION '원본 판매시재 확정 함수가 변경되었습니다. 적용을 중단합니다.';
  END IF;
END $guard$;

CREATE TABLE IF NOT EXISTS public.sales_cash_monthly_balances (
  month_start date PRIMARY KEY,
  opening_balance bigint NOT NULL,
  closing_balance bigint NOT NULL,
  last_confirmed_date date NOT NULL,
  archived_at timestamptz NOT NULL DEFAULT now(),
  archived_by text
);
CREATE TABLE IF NOT EXISTS public.sales_cash_archived_confirmed_days (
  business_date date PRIMARY KEY,
  month_start date NOT NULL,
  archived_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.sales_cash_retention_checkpoint (
  id smallint PRIMARY KEY CHECK (id=1),
  archived_before date NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.sales_cash_monthly_balances ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sales_cash_archived_confirmed_days ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sales_cash_retention_checkpoint ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS sc_monthly_balances_active_select ON public.sales_cash_monthly_balances;
CREATE POLICY sc_monthly_balances_active_select ON public.sales_cash_monthly_balances
  FOR SELECT TO authenticated USING (public.is_active_sales_cash_user());
DROP POLICY IF EXISTS sc_archived_days_active_select ON public.sales_cash_archived_confirmed_days;
CREATE POLICY sc_archived_days_active_select ON public.sales_cash_archived_confirmed_days
  FOR SELECT TO authenticated USING (public.is_active_sales_cash_user());
DROP POLICY IF EXISTS sc_retention_active_select ON public.sales_cash_retention_checkpoint;
CREATE POLICY sc_retention_active_select ON public.sales_cash_retention_checkpoint
  FOR SELECT TO authenticated USING (public.is_active_sales_cash_user());
GRANT SELECT ON public.sales_cash_monthly_balances TO authenticated;
GRANT SELECT ON public.sales_cash_archived_confirmed_days TO authenticated;
GRANT SELECT ON public.sales_cash_retention_checkpoint TO authenticated;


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
REVOKE ALL ON FUNCTION public.archive_sales_cash_before_month(date,text)
FROM PUBLIC, anon, authenticated;

-- 기존 확정 함수 소유자만 내부 정리 함수를 호출할 수 있도록 부여한다.
-- API 권한 역할이 소유자라면 잘못된 구성으로 간주하고 전체 적용을 중단한다.
DO $owner_guard$
DECLARE
  v_confirm_owner name;
BEGIN
  SELECT pg_get_userbyid(p.proowner) INTO v_confirm_owner
  FROM pg_proc p
  WHERE p.oid='public.confirm_sales_cash_ledger(date,text)'::regprocedure;
  IF v_confirm_owner IS NULL OR v_confirm_owner IN ('anon','authenticated','authenticator') THEN
    RAISE EXCEPTION '판매시재 확정 함수 소유자가 안전한 서버 역할이 아닙니다.';
  END IF;
  EXECUTE format(
    'GRANT EXECUTE ON FUNCTION public.archive_sales_cash_before_month(date,text) TO %I',
    v_confirm_owner
  );
END;
$owner_guard$;


-- Existing day input RPC: modified only partial-save and archived-month carryover guard

CREATE OR REPLACE FUNCTION public.save_sales_cash_day_input(p_business_date date, p_cash_collection bigint, p_cash_refill bigint, p_company_deposit bigint, p_expenses jsonb, p_actor_name text)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
declare
  v_daily_id uuid;
  v_status varchar(20);
  v_opening_source_type varchar(20);
  v_source_daily_id uuid;
  v_source_balance bigint := 0;
  v_item jsonb;
  v_category_id uuid;
  v_amount bigint;
  v_usage_detail text;
  v_manager_name text;
  v_expense_note text;
  v_sort_order integer := 100;
begin
  if p_business_date is null then
    raise exception '기준일이 없습니다.';
  end if;

  if exists (
    select 1 from public.sales_cash_retention_checkpoint cp
    where cp.id=1 and p_business_date < cp.archived_before
  ) then
    raise exception '월별 정리가 완료된 판매시재 날짜는 새로 입력하거나 수정할 수 없습니다.';
  end if;

  -- NULL은 임시저장 허용, 명시적 0원은 별도로 기록한다.
  -- 확정 시 기존 현금수금 항목 필수검사는 유지한다.

  if p_cash_collection < 0
     or coalesce(p_cash_refill, 0) < 0
     or coalesce(p_company_deposit, 0) < 0 then
    raise exception '판매시재 금액에는 음수를 입력할 수 없습니다.';
  end if;

  select
    id,
    status,
    opening_source_type
  into
    v_daily_id,
    v_status,
    v_opening_source_type
  from public.sales_cash_daily
  where business_date = p_business_date
  for update;

  -- -------------------------------------------------------
  -- 신규 일자: 직전 확정 판매시재 자동이월
  -- -------------------------------------------------------
  if v_daily_id is null then
    v_source_daily_id := null;
    v_source_balance := 0;

    select
      d.id,
      d.confirmed_closing_balance
    into
      v_source_daily_id,
      v_source_balance
    from public.sales_cash_daily d
    where d.business_date < p_business_date
      and d.status = 'confirmed'
      and d.confirmed_closing_balance is not null
    order by d.business_date desc
    limit 1;

    v_source_balance :=
      coalesce(
        v_source_balance,
        (
          select m.closing_balance
          from public.sales_cash_monthly_balances m
          where m.month_start < date_trunc('month',p_business_date)::date
          order by m.month_start desc limit 1
        ),
        0
      );

    insert into public.sales_cash_daily (
      business_date,
      opening_balance,
      opening_source_type,
      opening_source_daily_id,
      status,
      created_by,
      updated_by
    )
    values (
      p_business_date,
      v_source_balance,
      'auto',
      v_source_daily_id,
      'draft',
      nullif(trim(coalesce(p_actor_name, '')), ''),
      nullif(trim(coalesce(p_actor_name, '')), '')
    )
    returning
      id,
      status,
      opening_source_type
    into
      v_daily_id,
      v_status,
      v_opening_source_type;
  end if;

  if v_status = 'confirmed' then
    raise exception '확정된 판매시재는 수정할 수 없습니다. 수정모드로 전환해주세요.';
  end if;

  -- -------------------------------------------------------
  -- 기존 자동이월 일자:
  -- 저장 시점에 가장 최근 직전 확정일로 다시 동기화
  -- -------------------------------------------------------
  if v_opening_source_type = 'auto' then
    v_source_daily_id := null;
    v_source_balance := 0;

    select
      d.id,
      d.confirmed_closing_balance
    into
      v_source_daily_id,
      v_source_balance
    from public.sales_cash_daily d
    where d.business_date < p_business_date
      and d.status = 'confirmed'
      and d.confirmed_closing_balance is not null
    order by d.business_date desc
    limit 1;

    v_source_balance :=
      coalesce(
        v_source_balance,
        (
          select m.closing_balance
          from public.sales_cash_monthly_balances m
          where m.month_start < date_trunc('month',p_business_date)::date
          order by m.month_start desc limit 1
        ),
        0
      );

    update public.sales_cash_daily
    set
      opening_balance = v_source_balance,
      opening_source_daily_id = v_source_daily_id,
      updated_by = nullif(
        trim(
          coalesce(
            p_actor_name,
            ''
          )
        ),
        ''
      ),
      updated_at = now()
    where id = v_daily_id;
  end if;

  -- -------------------------------------------------------
  -- 8-3에서 관리하는 기존 입력만 교체
  -- 고객지급 / 차액보전 등 다른 유형은 보존
  -- -------------------------------------------------------
  delete from public.sales_cash_entries
  where daily_id = v_daily_id
    and (
      entry_type = 'expense'
      or (
        entry_type = 'sales_cash'
        and entry_subtype in (
          'cash_collection',
          'cash_refill',
          'company_deposit'
        )
      )
    );

  -- 현금수금 미입력(NULL)이라도 수기입력된 다른 값은 저장한다.
  -- 수금 0원을 직접 입력한 경우에만 수금 완료 항목으로 기록한다.
  if p_cash_collection is not null then
    insert into public.sales_cash_entries (
      daily_id, entry_type, entry_subtype, direction, amount,
      affects_cash, memo, sort_order, created_by, updated_by
    ) values (
      v_daily_id, 'sales_cash', 'cash_collection', 'in', p_cash_collection,
      true, '당일 현금수금(NewBest)', 10,
      nullif(trim(coalesce(p_actor_name, '')), ''),
      nullif(trim(coalesce(p_actor_name, '')), '')
    );
  end if;

  -- 기존 리필/회사계좌 입금 기본값·계산은 유지한다.
  insert into public.sales_cash_entries (
    daily_id,
    entry_type,
    entry_subtype,
    direction,
    amount,
    affects_cash,
    memo,
    sort_order,
    created_by,
    updated_by
  )
  values
    (
      v_daily_id,
      'sales_cash',
      'cash_refill',
      'in',
      coalesce(p_cash_refill, 0),
      true,
      '판매시재 리필',
      20,
      nullif(trim(coalesce(p_actor_name, '')), ''),
      nullif(trim(coalesce(p_actor_name, '')), '')
    ),
    (
      v_daily_id,
      'sales_cash',
      'company_deposit',
      'out',
      coalesce(p_company_deposit, 0),
      true,
      '회사계좌 입금',
      30,
      nullif(trim(coalesce(p_actor_name, '')), ''),
      nullif(trim(coalesce(p_actor_name, '')), '')
    );

  for v_item in
    select value
    from jsonb_array_elements(
      coalesce(
        p_expenses,
        '[]'::jsonb
      )
    )
  loop
    begin
      v_category_id :=
        nullif(
          v_item ->> 'category_id',
          ''
        )::uuid;
    exception
      when invalid_text_representation then
        raise exception '올바르지 않은 경비분류입니다.';
    end;

    begin
      v_amount :=
        coalesce(
          nullif(
            v_item ->> 'amount',
            ''
          )::bigint,
          0
        );
    exception
      when invalid_text_representation then
        raise exception '올바르지 않은 경비 금액입니다.';
    end;

    v_usage_detail :=
      nullif(
        trim(
          coalesce(
            v_item ->> 'usage_detail',
            v_item ->> 'memo',
            ''
          )
        ),
        ''
      );

    v_manager_name :=
      nullif(
        trim(
          coalesce(
            v_item ->> 'manager_name',
            p_actor_name,
            ''
          )
        ),
        ''
      );

    v_expense_note :=
      nullif(
        trim(
          coalesce(
            v_item ->> 'note',
            v_item ->> 'expense_note',
            ''
          )
        ),
        ''
      );

    if v_category_id is null then
      raise exception '경비분류를 선택해주세요.';
    end if;

    if v_usage_detail is null then
      raise exception '매장경비의 사용처/내용을 입력해주세요.';
    end if;

    if v_amount <= 0 then
      raise exception '경비 금액은 1원 이상 입력해주세요.';
    end if;

    if v_manager_name is null then
      raise exception '매장경비의 담당자를 선택해주세요.';
    end if;

    if not exists (
      select 1
      from public.managers m
      where m.name = v_manager_name
    ) then
      raise exception '존재하지 않는 매장경비 담당자입니다.';
    end if;

    if not exists (
      select 1
      from public.sales_cash_expense_categories c
      where c.id = v_category_id
    ) then
      raise exception '존재하지 않는 경비분류입니다.';
    end if;

    insert into public.sales_cash_entries (
      daily_id,
      entry_type,
      entry_subtype,
      direction,
      amount,
      expense_category_id,
      affects_cash,
      memo,
      manager_name,
      expense_note,
      sort_order,
      created_by,
      updated_by
    )
    values (
      v_daily_id,
      'expense',
      'store_expense',
      'out',
      v_amount,
      v_category_id,
      true,
      v_usage_detail,
      v_manager_name,
      v_expense_note,
      v_sort_order,
      nullif(trim(coalesce(p_actor_name, '')), ''),
      nullif(trim(coalesce(p_actor_name, '')), '')
    );

    v_sort_order :=
      v_sort_order + 10;
  end loop;

  update public.sales_cash_daily
  set
    updated_by = nullif(
      trim(
        coalesce(
          p_actor_name,
          ''
        )
      ),
      ''
    ),
    updated_at = now()
  where id = v_daily_id;

  return v_daily_id;
end;
$function$;


-- Existing confirm RPC: only atomic archive hook added after validations

CREATE OR REPLACE FUNCTION public.confirm_sales_cash_ledger(p_business_date date, p_actor_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_daily_id uuid;
  v_status varchar(20);
  v_opening_balance bigint := 0;
  v_actual_balance bigint;
  v_operational_delta bigint := 0;
  v_compensation_net bigint := 0;
  v_expected_balance bigint := 0;
  v_final_balance bigint := 0;
  v_remaining_difference bigint := 0;
  v_prior_editing_date date;
  v_edit_reason text;
  v_action varchar(30);
  v_confirmed_at timestamptz := now();
  v_actor text;
  v_before jsonb;

  -- 후속일 전일이월 갱신용
  v_child record;
  v_updated_following_opening_count integer := 0;
begin
  -- SECURITY DEFINER로 RLS에 의해 확정 트랜잭션이 중단되는 문제를 방지하되,
  -- 로그인된 활성 매니저만 실행할 수 있도록 동일한 권한 검증을 먼저 수행합니다.
  if auth.uid() is null then
    raise exception '로그인이 필요합니다.';
  end if;

  if not exists (
    select 1
    from public.managers m
    where m.auth_user_id = auth.uid()
      and m.is_active = true
  ) then
    raise exception '사용중인 매니저 계정만 판매시재를 확정할 수 있습니다.';
  end if;

  if p_business_date is null then
    raise exception '기준일이 없습니다.';
  end if;

  v_actor := nullif(trim(coalesce(p_actor_name, '')), '');

  select
    id,
    status,
    opening_balance,
    actual_balance,
    edit_reason,
    jsonb_build_object(
      'status', status,
      'opening_balance', opening_balance,
      'actual_balance', actual_balance,
      'confirmed_closing_balance', confirmed_closing_balance,
      'confirmed_at', confirmed_at,
      'confirmed_by', confirmed_by,
      'edit_started_at', edit_started_at,
      'edit_started_by', edit_started_by,
      'edit_reason', edit_reason
    )
  into
    v_daily_id,
    v_status,
    v_opening_balance,
    v_actual_balance,
    v_edit_reason,
    v_before
  from public.sales_cash_daily
  where business_date = p_business_date
  for update;

  if v_daily_id is null then
    raise exception '저장된 판매시재가 없습니다. 먼저 판매시재 입력을 저장해주세요.';
  end if;

  if v_status = 'confirmed' then
    raise exception '이미 확정된 판매시재입니다.';
  end if;

  if v_status not in ('draft', 'editing') then
    raise exception '현재 상태에서는 판매시재를 확정할 수 없습니다.';
  end if;

  select min(business_date)
  into v_prior_editing_date
  from public.sales_cash_daily
  where status = 'editing'
    and business_date < p_business_date;

  if v_prior_editing_date is not null then
    raise exception '% 판매시재가 수정모드입니다. 이전 날짜부터 먼저 재확정해주세요.',
      to_char(v_prior_editing_date, 'YYYY-MM-DD');
  end if;

  if not exists (
    select 1
    from public.sales_cash_entries
    where daily_id = v_daily_id
      and entry_type = 'sales_cash'
      and entry_subtype = 'cash_collection'
  ) then
    raise exception '당일 현금수금이 저장되지 않았습니다. 수금이 없으면 0원을 입력 후 저장해주세요.';
  end if;

  if v_actual_balance is null then
    raise exception '실금액(금고)을 입력하고 저장한 뒤 확정해주세요.';
  end if;

  select
    coalesce(
      sum(
        case
          when affects_cash = true
            and entry_type <> 'difference_compensation'
            and direction = 'in'
          then amount
          when affects_cash = true
            and entry_type <> 'difference_compensation'
            and direction = 'out'
          then -amount
          else 0
        end
      ),
      0
    )::bigint,
    coalesce(
      sum(
        case
          when affects_cash = true
            and entry_type = 'difference_compensation'
            and direction = 'in'
          then amount
          when affects_cash = true
            and entry_type = 'difference_compensation'
            and direction = 'out'
          then -amount
          else 0
        end
      ),
      0
    )::bigint
  into
    v_operational_delta,
    v_compensation_net
  from public.sales_cash_entries
  where daily_id = v_daily_id;

  v_expected_balance :=
    coalesce(v_opening_balance, 0)
    + coalesce(v_operational_delta, 0);

  if v_expected_balance < 0 then
    raise exception '금고 예상 시재가 음수입니다. 당일 입력내역을 확인해주세요.';
  end if;

  -- 차액보전은 사용자가 저장한 수기값만 사용합니다.
  -- 이 함수에서는 차액보전을 절대 자동 생성/수정/삭제하지 않습니다.
  v_final_balance :=
    v_actual_balance
    + coalesce(v_compensation_net, 0);

  v_remaining_difference :=
    v_final_balance
    - v_expected_balance;

  if v_final_balance < 0 then
    raise exception '차액보전 후 금고시재가 음수입니다. 입력내역을 확인해주세요.';
  end if;

  if v_remaining_difference <> 0 then
    raise exception '남은 시재 차액이 %원입니다. 실제 원인을 확인한 뒤 차액보전을 직접 입력/수정하고 저장한 후 확정해주세요.',
      trim(to_char(v_remaining_difference, 'FM999,999,999,999,990'));
  end if;

  v_action := case
    when v_status = 'editing' then 'edit_finish'
    else 'confirm'
  end;

  -- 확정 검증을 모두 통과한 경우에만 같은 트랜잭션에서 월정리.
  -- 이후 어느 단계든 실패하면 이전 월 삭제도 자동으로 롤백된다.
  perform public.archive_sales_cash_before_month(p_business_date, p_actor_name);

  update public.sales_cash_daily
  set
    status = 'confirmed',
    confirmed_closing_balance = v_final_balance,
    confirmed_at = v_confirmed_at,
    confirmed_by = v_actor,
    updated_by = v_actor,
    updated_at = v_confirmed_at
  where id = v_daily_id;

  insert into public.sales_cash_audit_logs (
    business_date,
    entity_type,
    target_id,
    action,
    actor_name,
    reason,
    before_data,
    after_data
  )
  values (
    p_business_date,
    'daily',
    v_daily_id,
    v_action,
    v_actor,
    case
      when v_status = 'editing' then v_edit_reason
      else null
    end,
    v_before,
    jsonb_build_object(
      'status', 'confirmed',
      'operational_expected_balance', v_expected_balance,
      'actual_balance', v_actual_balance,
      'difference_compensation_net', v_compensation_net,
      'confirmed_closing_balance', v_final_balance,
      'confirmed_at', v_confirmed_at,
      'confirmed_by', v_actor,
      'edit_reason', v_edit_reason
    )
  );

  -- =======================================================
  -- 후속 날짜 연쇄 갱신
  --
  -- 자동으로 변경하는 것은 opening_balance 하나뿐입니다.
  -- difference_compensation은 손대지 않습니다.
  --
  -- '선행 시재 수정 영향:'으로 editing 상태가 된
  -- 직접 연결 후속일만 새 확정시재를 전일이월로 반영합니다.
  -- =======================================================
  for v_child in
    select
      d.id,
      d.business_date
    from public.sales_cash_daily d
    where d.opening_source_daily_id = v_daily_id
      and d.opening_source_type = 'auto'
      and d.status = 'editing'
      and coalesce(d.edit_reason, '') like '선행 시재 수정 영향:%'
    order by d.business_date
    for update
  loop
    update public.sales_cash_daily
    set
      opening_balance = v_final_balance,
      updated_by = v_actor,
      updated_at = v_confirmed_at
    where id = v_child.id;

    v_updated_following_opening_count :=
      v_updated_following_opening_count + 1;
  end loop;

  return jsonb_build_object(
    'daily_id', v_daily_id,
    'business_date', p_business_date,
    'status', 'confirmed',
    'confirmed_closing_balance', v_final_balance,
    'confirmed_at', v_confirmed_at,
    'confirmed_by', v_actor,
    'updated_following_opening_count', v_updated_following_opening_count
  );
end;
$function$;


-- Existing closing readiness: archived confirmed days exception only

CREATE OR REPLACE FUNCTION public.get_closing_readiness(p_report_date date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_daily_total integer := 0;
  v_daily_input integer := 0;
  v_daily_no_performance integer := 0;
  v_daily_holiday integer := 0;
  v_daily_rows jsonb := '[]'::jsonb;

  v_system_applied integer := 0;
  v_system_draft integer := 0;
  v_system_missing jsonb := '[]'::jsonb;
  v_system_ready boolean := false;

  v_card_applied integer := 0;
  v_card_draft integer := 0;
  v_card_missing jsonb := '[]'::jsonb;
  v_card_ready boolean := false;

  v_cash_exists boolean := false;
  v_cash_status text := null;
  v_cash_confirmed_closing_balance bigint := null;
  v_cash_ready boolean := false;

  v_missing_items jsonb := '[]'::jsonb;
  v_can_close boolean := false;
begin
  if p_report_date is null then
    raise exception using
      errcode = 'P0001',
      message = '마감 기준일을 확인해주세요.';
  end if;

  select
    count(*)::integer,
    count(*) filter (where s.status_code = 'input_complete')::integer,
    count(*) filter (where s.status_code = 'no_performance')::integer,
    count(*) filter (where s.status_code = 'holiday')::integer,
    coalesce(
      jsonb_agg(
        jsonb_build_object(
          'manager_id', s.manager_id,
          'manager_name', s.manager_name,
          'status_code', s.status_code,
          'status_label', s.status_label,
          'has_actual_performance', s.has_actual_performance,
          'no_performance_confirmed', s.no_performance_confirmed,
          'confirmed_at', s.confirmed_at
        )
        order by s.manager_name
      ),
      '[]'::jsonb
    )
  into
    v_daily_total,
    v_daily_input,
    v_daily_no_performance,
    v_daily_holiday,
    v_daily_rows
  from public.get_daily_manager_closing_status(p_report_date) s;


  -- 전산실적 4개 필수 슬롯
  if to_regclass('public.system_performance_batches') is null then
    v_system_missing := jsonb_build_array('전산실적 테이블 미확인');
  else
    with required(dataset_type, snapshot_type, label) as (
      values
        ('sales'::text, 'previous'::text, '사원별 판매 · 전일누적'::text),
        ('sales'::text, 'current'::text, '사원별 판매 · 당일실적'::text),
        ('revenue'::text, 'previous'::text, '사원별 매출 · 전일누적'::text),
        ('revenue'::text, 'current'::text, '사원별 매출 · 당일실적'::text)
    ),
    applied as (
      select distinct
        b.dataset_type,
        b.snapshot_type
      from public.system_performance_batches b
      where b.report_date = p_report_date
        and b.status = 'applied'
        and coalesce(b.is_current, true) = true
    )
    select
      count(a.dataset_type)::integer,
      coalesce(
        jsonb_agg(r.label order by r.label)
          filter (where a.dataset_type is null),
        '[]'::jsonb
      )
    into
      v_system_applied,
      v_system_missing
    from required r
    left join applied a
      on a.dataset_type = r.dataset_type
     and a.snapshot_type = r.snapshot_type;

    select count(*)::integer
      into v_system_draft
    from public.system_performance_batches b
    where b.report_date = p_report_date
      and b.status = 'draft'
      and b.dataset_type in ('sales', 'revenue')
      and b.snapshot_type in ('previous', 'current');
  end if;

  v_system_ready :=
    v_system_applied = 4
    and v_system_draft = 0
    and jsonb_array_length(v_system_missing) = 0;


  -- 카드실적 승인/취소 2개 필수 슬롯
  if to_regclass('public.card_import_batches') is null then
    v_card_missing := jsonb_build_array('카드실적 테이블 미확인');
  else
    with required(dataset_type, label) as (
      values
        ('approval'::text, '카드승인'::text),
        ('cancel'::text, '카드취소'::text)
    ),
    applied as (
      select distinct b.dataset_type
      from public.card_import_batches b
      where b.report_date = p_report_date
        and b.status = 'applied'
    )
    select
      count(a.dataset_type)::integer,
      coalesce(
        jsonb_agg(r.label order by r.label)
          filter (where a.dataset_type is null),
        '[]'::jsonb
      )
    into
      v_card_applied,
      v_card_missing
    from required r
    left join applied a
      on a.dataset_type = r.dataset_type;

    select count(*)::integer
      into v_card_draft
    from public.card_import_batches b
    where b.report_date = p_report_date
      and b.status = 'draft'
      and b.dataset_type in ('approval', 'cancel');
  end if;

  v_card_ready :=
    v_card_applied = 2
    and v_card_draft = 0
    and jsonb_array_length(v_card_missing) = 0;


  -- 판매시재: 해당 기준일의 시재 확정이 반드시 필요
  if to_regclass('public.sales_cash_daily') is not null then
    select
      d.status,
      d.confirmed_closing_balance
    into
      v_cash_status,
      v_cash_confirmed_closing_balance
    from public.sales_cash_daily d
    where d.business_date = p_report_date
    limit 1;

    v_cash_exists := found;

    v_cash_ready :=
      v_cash_exists
      and coalesce(v_cash_status, '') = 'confirmed'
      and v_cash_confirmed_closing_balance is not null;
  else
    v_cash_exists := false;
    v_cash_status := 'table_missing';
    v_cash_ready := false;
  end if;


  -- 삭제 완료된 과거의 확정일만 시재 검증 예외 적용.
  -- 데이터가 아직 존재하는 미확정일은 이 조건에 포함되지 않는다.
  if not v_cash_exists and exists (
    select 1 from public.sales_cash_archived_confirmed_days a
    where a.business_date = p_report_date
  ) then
    v_cash_exists := true;
    v_cash_status := 'archived_confirmed';
    v_cash_ready := true;
  end if;

  if not v_system_ready then
    v_missing_items := v_missing_items || jsonb_build_array(
      jsonb_build_object(
        'section', 'system',
        'label', '전산실적',
        'missing', v_system_missing,
        'draft_count', v_system_draft
      )
    );
  end if;

  if not v_card_ready then
    v_missing_items := v_missing_items || jsonb_build_array(
      jsonb_build_object(
        'section', 'card',
        'label', '카드실적',
        'missing', v_card_missing,
        'draft_count', v_card_draft
      )
    );
  end if;

  if not v_cash_ready then
    v_missing_items := v_missing_items || jsonb_build_array(
      jsonb_build_object(
        'section', 'cash',
        'label', '판매시재',
        'status', v_cash_status,
        'message', '판매시재를 먼저 확정한 후 마감보고를 확정해주세요.'
      )
    );
  end if;

  -- 일실적은 기존 합의 규칙에 따라
  -- 입력완료 / 무실적 확정 / 휴무 중 하나면 정상 처리.
  -- 최종 마감 가능 여부에 판매시재 확정 조건을 추가한다.
  v_can_close :=
    v_system_ready
    and v_card_ready
    and v_cash_ready;

  return jsonb_build_object(
    'report_date', p_report_date,
    'can_close', v_can_close,
    'daily', jsonb_build_object(
      'ready', true,
      'total', v_daily_total,
      'input_complete', v_daily_input,
      'no_performance', v_daily_no_performance,
      'holiday', v_daily_holiday,
      'rows', v_daily_rows
    ),
    'system', jsonb_build_object(
      'ready', v_system_ready,
      'required', 4,
      'applied', v_system_applied,
      'draft_count', v_system_draft,
      'missing', v_system_missing
    ),
    'card', jsonb_build_object(
      'ready', v_card_ready,
      'required', 2,
      'applied', v_card_applied,
      'draft_count', v_card_draft,
      'missing', v_card_missing
    ),
    'cash', jsonb_build_object(
      'ready', v_cash_ready,
      'exists', v_cash_exists,
      'status', v_cash_status,
      'confirmed_closing_balance', v_cash_confirmed_closing_balance
    ),
    'missing_items', v_missing_items
  );
end;
$function$;


COMMIT;
