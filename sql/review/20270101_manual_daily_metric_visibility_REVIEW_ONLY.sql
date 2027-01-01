-- REVIEW ONLY. Do not execute until the operator separately approves production DB changes.
-- Goal: a report-visible metric may be omitted from manual daily-entry screens.
-- Existing report aggregation / RPC outputs and historical daily_metric_values remain untouched.
BEGIN;

ALTER TABLE public.metrics
  ADD COLUMN IF NOT EXISTS is_manual_input boolean NOT NULL DEFAULT true;

COMMENT ON COLUMN public.metrics.is_manual_input IS
  'Show this report-configured metric in manual daily entry. Does not change report visibility or data source.';

-- Existing NewBEST source mappings in configured-report-card.ts already use
-- system_performance_batches / system_performance_rows, not daily_metric_values.
UPDATE public.metrics m
SET is_manual_input = false
WHERE m.code IN (
  'CUSTOM_METRIC_1CEE3022DAE24DC4889ED795E7CED4C3', -- NewBEST 판매금액
  'CUSTOM_METRIC_05279A1176D04943844FB99B0D9E1171'  -- NewBEST 매출금액
)
AND EXISTS (
  SELECT 1
  FROM public.metric_categories c
  WHERE c.id = m.category_id
    AND c.code = 'CUSTOM_CATEGORY_CA462381A5A6478BBCC802032479837D'
);

-- An additive, admin-verified wrapper keeps the old update RPC unchanged,
-- and saves the existing row edits + manual-entry choice in one transaction.
CREATE OR REPLACE FUNCTION public.admin_update_metric_with_manual_input_v1(
  p_metric_id uuid,
  p_category_id uuid,
  p_name text,
  p_unit text,
  p_effect_sign integer,
  p_aggregation_type text,
  p_numerator_metric_id uuid,
  p_denominator_metric_id uuid,
  p_display_order integer,
  p_is_active boolean,
  p_vat_excluded boolean,
  p_is_manual_input boolean
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_result jsonb;
  v_manual boolean;
BEGIN
  PERFORM public.assert_active_admin();

  IF p_is_manual_input IS NULL THEN
    RAISE EXCEPTION '일실적 입력 여부를 선택해주세요.';
  END IF;

  v_manual := p_aggregation_type <> 'rate' AND p_is_manual_input;

  v_result := public.admin_update_metric_with_vat_v1(
    p_metric_id => p_metric_id,
    p_category_id => p_category_id,
    p_name => p_name,
    p_unit => p_unit,
    p_effect_sign => p_effect_sign,
    p_aggregation_type => p_aggregation_type,
    p_numerator_metric_id => p_numerator_metric_id,
    p_denominator_metric_id => p_denominator_metric_id,
    p_display_order => p_display_order,
    p_is_active => p_is_active,
    p_vat_excluded => p_vat_excluded
  );

  UPDATE public.metrics
  SET is_manual_input = v_manual
  WHERE id = p_metric_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION '일실적 입력 설정 대상 항목이 없습니다.';
  END IF;

  RETURN v_result || jsonb_build_object('is_manual_input', v_manual);
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_update_metric_with_manual_input_v1(
  uuid,uuid,text,text,integer,text,uuid,uuid,integer,boolean,boolean,boolean
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.admin_update_metric_with_manual_input_v1(
  uuid,uuid,text,text,integer,text,uuid,uuid,integer,boolean,boolean,boolean
) TO authenticated;

COMMIT;

-- READ ONLY CHECK AFTER APPROVED EXECUTION:
-- SELECT c.name AS category, m.name, m.is_active, m.is_manual_input
-- FROM public.metrics m JOIN public.metric_categories c ON c.id=m.category_id
-- WHERE c.code='CUSTOM_CATEGORY_CA462381A5A6478BBCC802032479837D'
-- ORDER BY m.display_order;
