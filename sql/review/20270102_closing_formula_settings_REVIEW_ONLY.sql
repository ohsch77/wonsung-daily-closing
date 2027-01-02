-- Additive schema. Apply to production only after preview validation, before merging code.
BEGIN;
ALTER TABLE public.metrics ADD COLUMN IF NOT EXISTS display_unit text;
ALTER TABLE public.metrics DROP CONSTRAINT IF EXISTS metrics_display_unit_check;
ALTER TABLE public.metrics ADD CONSTRAINT metrics_display_unit_check CHECK (
  display_unit IS NULL OR
  (unit='amount' AND display_unit IN ('won','kk')) OR
  (unit='count' AND display_unit IN ('count','piece')) OR
  (unit='percent' AND display_unit='percent')
);

CREATE TABLE IF NOT EXISTS public.closing_formula_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  rule_group_id uuid NOT NULL DEFAULT gen_random_uuid(),
  category_id uuid NOT NULL REFERENCES public.metric_categories(id) ON DELETE RESTRICT,
  name text NOT NULL,
  result_unit text NOT NULL CHECK(result_unit IN ('amount','count','percent')),
  display_unit text NOT NULL CHECK(display_unit IN ('won','kk','count','piece','percent')),
  vat_excluded boolean NOT NULL DEFAULT false,
  emphasize boolean NOT NULL DEFAULT true,
  is_active boolean NOT NULL DEFAULT true,
  display_order integer NOT NULL DEFAULT 1000 CHECK(display_order>0),
  terms jsonb NOT NULL,
  effective_from date NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(rule_group_id,effective_from)
);
CREATE INDEX IF NOT EXISTS closing_formula_lookup ON public.closing_formula_versions(rule_group_id,effective_from DESC);
ALTER TABLE public.closing_formula_versions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.closing_formula_versions FROM anon;
GRANT SELECT ON public.closing_formula_versions TO authenticated;
DROP POLICY IF EXISTS "closing_formula_authenticated_read" ON public.closing_formula_versions;
CREATE POLICY "closing_formula_authenticated_read" ON public.closing_formula_versions
FOR SELECT TO authenticated USING (auth.uid() IS NOT NULL);

CREATE OR REPLACE FUNCTION public.admin_update_metric_display_settings(
  p_metric_id uuid, p_display_unit text, p_vat_excluded boolean
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_temp AS $$
DECLARE v_unit text;
BEGIN
  PERFORM public.assert_active_admin();
  SELECT unit INTO v_unit FROM public.metrics WHERE id=p_metric_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION '항목이 없습니다.'; END IF;
  IF p_display_unit IS NOT NULL AND NOT (
    (v_unit='amount' AND p_display_unit IN ('won','kk')) OR
    (v_unit='count' AND p_display_unit IN ('count','piece')) OR
    (v_unit='percent' AND p_display_unit='percent')
  ) THEN RAISE EXCEPTION '단위가 호환되지 않습니다.'; END IF;
  UPDATE public.metrics SET display_unit=p_display_unit,
    vat_excluded=(v_unit='amount' AND coalesce(p_vat_excluded,false)),updated_at=now()
  WHERE id=p_metric_id;
  RETURN (SELECT to_jsonb(m) FROM public.metrics m WHERE id=p_metric_id);
END $$;

CREATE OR REPLACE FUNCTION public.admin_save_closing_formula(
  p_rule_group_id uuid, p_category_id uuid, p_name text, p_result_unit text,
  p_display_unit text, p_vat_excluded boolean, p_emphasize boolean,
  p_is_active boolean, p_display_order integer, p_terms jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_temp AS $$
DECLARE
  v_group uuid:=coalesce(p_rule_group_id,gen_random_uuid());
  v_day date:=(now() AT TIME ZONE 'Asia/Seoul')::date+1;
  v_term jsonb; v_src public.metrics%ROWTYPE; v_id uuid; v_op text;
  v_seen uuid[]:=ARRAY[]::uuid[]; v_index integer:=0;
  v_a integer:=0; v_c integer:=0; v_na integer; v_nc integer;
  v_row_id uuid;
BEGIN
  PERFORM public.assert_active_admin();
  IF NOT EXISTS(SELECT 1 FROM public.metric_categories WHERE id=p_category_id AND is_active)
    THEN RAISE EXCEPTION '활성 분류를 선택해주세요.'; END IF;
  IF p_rule_group_id IS NOT NULL AND EXISTS(
    SELECT 1 FROM public.closing_formula_versions
    WHERE rule_group_id=v_group AND category_id<>p_category_id
  ) THEN RAISE EXCEPTION '이미 등록된 계산행의 분류는 변경할 수 없습니다.'; END IF;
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
END $$;

REVOKE ALL ON FUNCTION public.admin_update_metric_display_settings(uuid,text,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_update_metric_display_settings(uuid,text,boolean) TO authenticated;
REVOKE ALL ON FUNCTION public.admin_save_closing_formula(uuid,uuid,text,text,text,boolean,boolean,boolean,integer,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_save_closing_formula(uuid,uuid,text,text,text,boolean,boolean,boolean,integer,jsonb) TO authenticated;
COMMIT;