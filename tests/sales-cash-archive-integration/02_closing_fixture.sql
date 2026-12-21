-- Closing functions transcribed from the supplied 2026-12-15 production pg_get_functiondef extract.
-- Only invoked against disposable local PostgreSQL fixtures.
CREATE OR REPLACE FUNCTION public.assert_closing_ready(p_report_date date)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare
  v_readiness jsonb;
  v_message text;
begin
  v_readiness := public.get_closing_readiness(p_report_date);
  if coalesce((v_readiness ->> 'can_close')::boolean, false) then
    return;
  end if;
  v_message := '마감할 수 없습니다.';
  if not coalesce((v_readiness #>> '{system,ready}')::boolean, false) then
    v_message := v_message || ' 전산실적을 확인해주세요.';
  end if;
  if not coalesce((v_readiness #>> '{card,ready}')::boolean, false) then
    v_message := v_message || ' 카드실적을 확인해주세요.';
  end if;
  if not coalesce((v_readiness #>> '{cash,ready}')::boolean, false) then
    v_message := v_message || ' 판매시재를 먼저 확정한 후 마감보고를 확정해주세요.';
  end if;
  raise exception using errcode='P0001', message=v_message;
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_daily_closing_state(p_closing_date date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare
  v_row public.daily_closings%rowtype;
begin
  if p_closing_date is null then
    raise exception using errcode='P0001',message='마감 기준일을 확인해주세요.';
  end if;
  select dc.* into v_row
  from public.daily_closings dc
  where dc.closing_date = p_closing_date
  order by dc.created_at desc limit 1;
  if not found then
    return jsonb_build_object(
      'exists', false, 'closing_date', p_closing_date, 'status', null,
      'expected_manager_count', 0, 'revision_no', 0,
      'first_closed_at', null, 'first_closed_by', null,
      'last_closed_at', null, 'last_closed_by', null,
      'editing_started_at', null, 'editing_started_by', null, 'updated_at', null
    );
  end if;
  return jsonb_build_object(
    'exists', true, 'closing_date', v_row.closing_date,
    'status', v_row.status,
    'expected_manager_count', v_row.expected_manager_count,
    'revision_no', v_row.revision_no,
    'first_closed_at', v_row.first_closed_at,
    'first_closed_by', v_row.first_closed_by,
    'last_closed_at', v_row.last_closed_at,
    'last_closed_by', v_row.last_closed_by,
    'editing_started_at', v_row.editing_started_at,
    'editing_started_by', v_row.editing_started_by,
    'updated_at', v_row.updated_at
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.close_daily_closing(p_closing_date date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare
  v_uid uuid := auth.uid();
  v_today date := (now() at time zone 'Asia/Seoul')::date;
  v_row public.daily_closings%rowtype;
  v_expected_manager_count integer := 0;
  v_revision_increment integer := 0;
  v_exists boolean := false;
begin
  if v_uid is null then
    raise exception using errcode='P0001',message='로그인이 필요합니다.';
  end if;
  if p_closing_date is null then
    raise exception using errcode='P0001',message='마감 기준일을 확인해주세요.';
  end if;
  if p_closing_date > v_today then
    raise exception using errcode='P0001',message='미래 날짜는 마감할 수 없습니다.';
  end if;
  perform pg_advisory_xact_lock(hashtext('daily_closing:' || p_closing_date::text)::bigint);
  select dc.* into v_row
  from public.daily_closings dc
  where dc.closing_date=p_closing_date
  order by dc.created_at desc limit 1
  for update;
  v_exists := found;
  if v_exists and v_row.status='closed' then
    raise exception using errcode='P0001',message='이미 마감 확정된 날짜입니다.';
  end if;
  if v_exists and v_row.status not in ('draft','editing') then
    raise exception using errcode='P0001',message='현재 마감 상태에서는 마감을 확정할 수 없습니다.';
  end if;
  perform public.assert_closing_ready(p_closing_date);
  select count(*)::integer into v_expected_manager_count
  from public.managers m where coalesce(m.is_active, true)=true;
  if not v_exists then
    insert into public.daily_closings(
      closing_date,status,expected_manager_count,revision_no,
      first_closed_at,first_closed_by,last_closed_at,last_closed_by,
      created_by,updated_by,created_at,updated_at
    ) values(
      p_closing_date,'closed',v_expected_manager_count,0,
      now(),v_uid,now(),v_uid,v_uid,v_uid,now(),now()
    );
  else
    v_revision_increment := case
      when v_row.status='editing' and v_row.first_closed_at is not null then 1
      else 0
    end;
    update public.daily_closings dc
    set status='closed',expected_manager_count=v_expected_manager_count,
      revision_no=coalesce(dc.revision_no,0)+v_revision_increment,
      first_closed_at=coalesce(dc.first_closed_at,now()),
      first_closed_by=coalesce(dc.first_closed_by,v_uid),
      last_closed_at=now(),last_closed_by=v_uid,
      updated_by=v_uid,updated_at=now()
    where dc.id=v_row.id;
  end if;
  return public.get_daily_closing_state(p_closing_date);
end;
$function$;
