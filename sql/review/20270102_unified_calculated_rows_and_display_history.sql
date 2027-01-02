-- Additive history for money display settings; live metrics and source financial data remain unchanged.
BEGIN;
CREATE TABLE IF NOT EXISTS public.metric_display_versions (
 metric_id uuid NOT NULL REFERENCES public.metrics(id) ON DELETE CASCADE,
 effective_from date NOT NULL,
 unit text NOT NULL CHECK(unit IN ('amount','count','percent')),
 display_unit text,
 vat_excluded boolean NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(metric_id,effective_from),
 CHECK(display_unit IS NULL OR
   (unit='amount' AND display_unit IN ('won','kk')) OR
   (unit='count' AND display_unit IN ('count','piece')) OR
   (unit='percent' AND display_unit='percent'))
);
ALTER TABLE public.metric_display_versions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.metric_display_versions FROM anon;
GRANT SELECT ON public.metric_display_versions TO authenticated;
DROP POLICY IF EXISTS "read_metric_display_versions" ON public.metric_display_versions;
CREATE POLICY "read_metric_display_versions"
ON public.metric_display_versions FOR SELECT TO authenticated USING(auth.uid() IS NOT NULL);
-- Baseline from current settings: no stored operational data is modified.
INSERT INTO public.metric_display_versions(metric_id,effective_from,unit,display_unit,vat_excluded)
SELECT id,DATE '1900-01-01',unit,display_unit,vat_excluded FROM public.metrics
ON CONFLICT(metric_id,effective_from) DO NOTHING;

CREATE OR REPLACE FUNCTION public.record_metric_display_version()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_temp AS $fn$
BEGIN
 IF OLD.unit IS DISTINCT FROM NEW.unit
    OR OLD.display_unit IS DISTINCT FROM NEW.display_unit
    OR OLD.vat_excluded IS DISTINCT FROM NEW.vat_excluded THEN
   INSERT INTO public.metric_display_versions(metric_id,effective_from,unit,display_unit,vat_excluded)
   VALUES(NEW.id,(now() AT TIME ZONE 'Asia/Seoul')::date+1,NEW.unit,NEW.display_unit,NEW.vat_excluded)
   ON CONFLICT(metric_id,effective_from) DO UPDATE SET
     unit=EXCLUDED.unit, display_unit=EXCLUDED.display_unit,vat_excluded=EXCLUDED.vat_excluded;
 END IF;
 RETURN NULL;
END $fn$;
DROP TRIGGER IF EXISTS on_metric_display_change ON public.metrics;
CREATE TRIGGER on_metric_display_change AFTER UPDATE OF unit,display_unit,vat_excluded ON public.metrics
FOR EACH ROW EXECUTE FUNCTION public.record_metric_display_version();
COMMIT;

-- Prevent duplicate calculation names and accidental input-row replacement.

-- Canonical identifiers for calculated totals; source row names remain untouched.
CREATE OR REPLACE FUNCTION public.closing_formula_name_key(p_category_code text,p_name text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path=public,pg_temp AS $name$
 SELECT CASE
   WHEN p_category_code IN ('CONSULTING_MANAGEMENT','LEAD_MANAGEMENT')
     AND lower(regexp_replace(p_name,'[[:space:]_-]','','g')) IN ('성공율','성공률') THEN '성공률'
   WHEN p_category_code='GENERAL_SALES'
     AND lower(regexp_replace(p_name,'[[:space:]_-]','','g')) IN ('합계','총판합계') THEN '합계'
   ELSE lower(regexp_replace(p_name,'[[:space:]_-]','','g'))
 END
$name$;
CREATE OR REPLACE FUNCTION public.admin_save_closing_formula(p_rule_group_id uuid, p_category_id uuid, p_name text, p_result_unit text, p_display_unit text, p_vat_excluded boolean, p_emphasize boolean, p_is_active boolean, p_display_order integer, p_terms jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_group uuid:=coalesce(p_rule_group_id,gen_random_uuid());
  v_day date:=(now() AT TIME ZONE 'Asia/Seoul')::date+1;
  v_term jsonb; v_src public.metrics%ROWTYPE; v_id uuid; v_op text;
  v_seen uuid[]:=ARRAY[]::uuid[]; v_index integer:=0;
  v_a integer:=0; v_c integer:=0; v_na integer; v_nc integer;
  v_row_id uuid;
  v_category_code text;
BEGIN
  PERFORM public.assert_active_admin();
  SELECT code INTO v_category_code FROM public.metric_categories WHERE id=p_category_id;
  IF NOT EXISTS(SELECT 1 FROM public.metric_categories WHERE id=p_category_id AND is_active)
    THEN RAISE EXCEPTION '활성 분류를 선택해주세요.'; END IF;
  IF p_rule_group_id IS NOT NULL AND EXISTS(
    SELECT 1 FROM public.closing_formula_versions
    WHERE rule_group_id=v_group AND category_id<>p_category_id
  ) THEN RAISE EXCEPTION '이미 등록된 계산행의 분류는 변경할 수 없습니다.'; END IF;
  -- The same category/title identifies one formula rule; re-use its version group
  -- instead of creating a second row that could override a historical calculated total.
  IF p_rule_group_id IS NULL THEN
    SELECT f.rule_group_id INTO v_group FROM public.closing_formula_versions f
    WHERE f.category_id=p_category_id AND public.closing_formula_name_key(v_category_code,f.name)=public.closing_formula_name_key(v_category_code,p_name)
    ORDER BY f.effective_from DESC LIMIT 1;
    v_group:=coalesce(v_group,gen_random_uuid());
  ELSIF EXISTS (
    SELECT 1 FROM public.closing_formula_versions f
    WHERE f.category_id=p_category_id AND public.closing_formula_name_key(v_category_code,f.name)=public.closing_formula_name_key(v_category_code,p_name)
      AND f.rule_group_id<>v_group
  ) THEN RAISE EXCEPTION '같은 분류에 동일한 제목의 계산행이 이미 있습니다.'; END IF;
  -- Only legacy calculated rows can be replaced. Never shadow ordinary input metrics.
  IF EXISTS (
    SELECT 1 FROM public.metrics m WHERE m.category_id=p_category_id
      AND lower(trim(m.name))=lower(trim(p_name))
      AND m.aggregation_type<>'rate'
      AND m.code<>'CUSTOM_METRIC_EE8CE2A2AD384D91AA26297059EE1CDF'
  ) THEN RAISE EXCEPTION '기존 입력 항목과 같은 제목은 사용할 수 없습니다.'; END IF;
  IF length(trim(coalesce(p_name,''))) NOT BETWEEN 1 AND 80 OR coalesce(p_display_order,0)<1
    THEN RAISE EXCEPTION '이름과 순서를 확인해주세요.'; END IF;
  IF NOT ((p_result_unit='amount' AND p_display_unit IN ('won','kk')) OR
    (p_result_unit='count' AND p_display_unit IN ('count','piece')) OR
    (p_result_unit='percent' AND p_display_unit='percent'))
    THEN RAISE EXCEPTION '계산 결과와 표시 단위가 일치하지 않습니다.'; END IF;
  IF jsonb_typeof(p_terms) IS DISTINCT FROM 'array'
    THEN RAISE EXCEPTION '계산 항목 목록이 올바르지 않습니다.'; END IF;
  IF jsonb_array_length(p_terms) NOT BETWEEN 2 AND 8
    THEN RAISE EXCEPTION '계산 원본은 2~8개 선택해야 합니다.'; END IF;
  FOR v_term IN SELECT value FROM jsonb_array_elements(p_terms) LOOP
    v_index:=v_index+1;
    IF jsonb_typeof(v_term) IS DISTINCT FROM 'object'
      OR coalesce(v_term->>'metricId','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      THEN RAISE EXCEPTION '계산 항목 ID가 올바르지 않습니다.'; END IF;
    v_id:=(v_term->>'metricId')::uuid;
    v_op:=v_term->>'op';
    IF v_op IS NULL OR v_op NOT IN ('+','-','*','/') OR (v_index=1 AND v_op<>'+')
      THEN RAISE EXCEPTION '연산자가 올바르지 않습니다.'; END IF;
    IF v_id=ANY(v_seen) THEN RAISE EXCEPTION '동일한 원본 항목은 중복 선택할 수 없습니다.'; END IF;
    v_seen:=array_append(v_seen,v_id);
    SELECT * INTO v_src FROM public.metrics WHERE id=v_id AND category_id=p_category_id AND is_active=true;
    IF NOT FOUND THEN RAISE EXCEPTION '같은 분류의 활성 항목만 선택할 수 있습니다.'; END IF;
    IF lower(trim(v_src.name))=lower(trim(p_name))
      THEN RAISE EXCEPTION '계산행과 원본 항목의 이름이 같을 수 없습니다.'; END IF;
    v_na:=CASE WHEN v_src.unit='amount' THEN 1 ELSE 0 END;
    v_nc:=CASE WHEN v_src.unit='count' THEN 1 ELSE 0 END;
    IF v_index=1 THEN v_a:=v_na; v_c:=v_nc;
    ELSIF v_op IN ('+','-') THEN
      IF v_a<>v_na OR v_c<>v_nc THEN RAISE EXCEPTION '다른 단위끼리는 더하거나 뺄 수 없습니다.'; END IF;
    ELSIF v_op='*' THEN v_a:=v_a+v_na; v_c:=v_c+v_nc;
    ELSE v_a:=v_a-v_na; v_c:=v_c-v_nc;
    END IF;
  END LOOP;
  IF NOT ((p_result_unit='amount' AND v_a=1 AND v_c=0) OR
    (p_result_unit='count' AND v_a=0 AND v_c=1) OR
    (p_result_unit='percent' AND v_a=0 AND v_c=0))
    THEN RAISE EXCEPTION '연산 결과의 차원이 표시 단위와 다릅니다.'; END IF;
  -- Only next-day effective versions: never silently alter already finalized dates.
  INSERT INTO public.closing_formula_versions(
    rule_group_id,category_id,name,result_unit,display_unit,vat_excluded,
    emphasize,is_active,display_order,terms,effective_from
  ) VALUES (
    v_group,p_category_id,trim(p_name),p_result_unit,p_display_unit,
    (p_result_unit='amount' AND coalesce(p_vat_excluded,false)),
    coalesce(p_emphasize,true),coalesce(p_is_active,true),p_display_order,p_terms,v_day
  ) ON CONFLICT(rule_group_id,effective_from) DO UPDATE SET
    name=excluded.name,result_unit=excluded.result_unit,display_unit=excluded.display_unit,
    vat_excluded=excluded.vat_excluded,emphasize=excluded.emphasize,
    is_active=excluded.is_active,display_order=excluded.display_order,terms=excluded.terms
  RETURNING id INTO v_row_id;
  RETURN (SELECT to_jsonb(r) FROM public.closing_formula_versions r WHERE id=v_row_id);
END $function$
;
