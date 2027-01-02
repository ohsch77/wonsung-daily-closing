"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { createClient } from "@/lib/supabase/client";

type ResultUnit = "amount" | "count" | "percent";
type DisplayUnit = "won" | "kk" | "count" | "piece" | "percent";
type Operator = "+" | "-" | "*" | "/";
type Term = { metricId: string; op: Operator };
type Category = { id: string; name: string; is_active: boolean };
type Metric = {
  id: string;
  category_id: string;
  name: string;
  code: string;
  unit: ResultUnit;
  vat_excluded: boolean;
  display_unit: DisplayUnit | null;
  is_active: boolean;
};
type Formula = {
  rule_group_id: string;
  category_id: string;
  name: string;
  result_unit: ResultUnit;
  display_unit: DisplayUnit;
  vat_excluded: boolean;
  emphasize: boolean;
  is_active: boolean;
  display_order: number;
  effective_from: string;
  terms: Term[];
};
const displayOptions: Record<ResultUnit, Array<{ value: DisplayUnit; label: string }>> = {
  amount: [{ value: "kk", label: "KK (백만 원)" }, { value: "won", label: "원" }],
  count: [{ value: "count", label: "건" }, { value: "piece", label: "개" }],
  percent: [{ value: "percent", label: "%" }],
};

type EditRequest = { categoryId: string; name: string; token: number } | null;
type Props = { categoryId: string; categoryCode: string; categoryName: string; editRequest?: EditRequest };

const DEFAULT_CALCULATIONS: Record<string, Array<{
  title: string; unit: ResultUnit; sourceCodes: string[]; operators: Operator[]; order: number;
}>> = {
  GENERAL_SALES: [{title:"합계",unit:"amount",sourceCodes:["STORE_SALES","OUTSIDE_SALES","SALES_CANCEL"],operators:["+","+","-"],order:40}],
  SUBSCRIPTION: [{title:"구독합계",unit:"amount",sourceCodes:["SUBSCRIPTION_SALES","SUBSCRIPTION_CANCEL"],operators:["+","-"],order:30}],
  PAYMENT_MANAGEMENT: [{title:"결제합계",unit:"amount",sourceCodes:["CASH_PAYMENT","CUSTOM_METRIC_3D45BC4B103A4683A799A6DA8C1E56DF","CUSTOM_METRIC_207ABA82455242E899CF8202D112661C"],operators:["+","+","-"],order:40}],
  CONSULTING_MANAGEMENT: [{title:"성공률",unit:"percent",sourceCodes:["COUNSELING_SALES_COUNT","COUNSELING_COUNT"],operators:["+","/"],order:30}],
  LEAD_MANAGEMENT: [{title:"성공률",unit:"percent",sourceCodes:["LEAD_SUCCESS","LEAD_IN"],operators:["+","/"],order:30}],
  KYOWON: [{title:"교원합계",unit:"count",sourceCodes:["KYOWON_SALES","KYOWON_CANCEL"],operators:["+","-"],order:30}],
  REVIEW_MANAGEMENT: [{title:"합계",unit:"count",sourceCodes:["REVIEW_WEDDING_CAFE","REVIEW_BLOG","REVIEW_NAVER","REVIEW_MOVEIN_CAFE","REVIEW_GROUP_CHAT"],operators:["+","+","+","+","+"],order:60}],
};

export default function ClosingFormulaSettingsPanel({ categoryId, categoryCode, categoryName, editRequest }: Props) {
  const supabase = useMemo(() => createClient(), []);
  const [categories, setCategories] = useState<Category[]>([]);
  const [metrics, setMetrics] = useState<Metric[]>([]);
  const [formulas, setFormulas] = useState<Formula[]>([]);
  const [expanded, setExpanded] = useState(false);
  const [editing, setEditing] = useState(false);
  const [pendingName, setPendingName] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const [selectedCategoryId, setSelectedCategoryId] = useState(categoryId);
  const [ruleGroupId, setRuleGroupId] = useState<string | null>(null);
  const [label, setLabel] = useState("");
  const [resultUnit, setResultUnit] = useState<ResultUnit>("amount");
  const [displayUnit, setDisplayUnit] = useState<DisplayUnit>("kk");
  const [vatExcluded, setVatExcluded] = useState(false);
  const [emphasize, setEmphasize] = useState(true);
  const [active, setActive] = useState(true);
  const [displayOrder, setDisplayOrder] = useState(1000);
  const [terms, setTerms] = useState<Term[]>([{ metricId: "", op: "+" }, { metricId: "", op: "-" }]);

  const reload = useCallback(async () => {
    const [c, m, f] = await Promise.all([
      supabase.from("metric_categories").select("id,name,is_active").eq("id",categoryId),
      supabase.from("metrics").select("id,category_id,code,name,unit,vat_excluded,display_unit,is_active").eq("category_id",categoryId).order("display_order"),
      supabase.from("closing_formula_versions").select("*").eq("category_id",categoryId).order("effective_from", { ascending: false }),
    ]);
    if (c.error || m.error || f.error) throw new Error(c.error?.message || m.error?.message || f.error?.message || "설정을 불러올 수 없습니다.");
    setCategories((c.data ?? []) as Category[]);
    setMetrics((m.data ?? []) as Metric[]);
    const latest = new Map<string, Formula>();
    for (const row of (f.data ?? []) as Formula[]) {
      if (!latest.has(row.rule_group_id)) latest.set(row.rule_group_id, row);
    }
    setFormulas([...latest.values()].sort((a, b) => a.display_order - b.display_order));
  }, [supabase, categoryId]);

  useEffect(() => {
    if (!expanded) return;
    let cancelled = false;
    void reload().catch((error: unknown) => {
      if (!cancelled) setMessage(error instanceof Error ? error.message : "설정 조회 실패");
    });
    return () => { cancelled = true; };
  }, [expanded, reload]);

  const calculatedKey = (name: string) => {
    const key = name.replace(/[\s\-_()\[\]\/]/g,"").toLowerCase();
    if ((categoryCode==="CONSULTING_MANAGEMENT" || categoryCode==="LEAD_MANAGEMENT") && (key==="성공률" || key==="성공율")) return "성공률";
    if (categoryCode==="GENERAL_SALES" && (key==="총판합계" || key==="합계")) return "합계";
    return key;
  };
  const available = metrics.filter((metric) => metric.is_active && metric.category_id === selectedCategoryId && !(
    categoryCode==="PAYMENT_MANAGEMENT" && metric.code==="CUSTOM_METRIC_EE8CE2A2AD384D91AA26297059EE1CDF"
  ));
  const defaults = DEFAULT_CALCULATIONS[categoryCode] ?? [];
  const configuredRows = formulas.filter((row) => row.category_id===categoryId);
  function editByName(name: string) {
    const current = configuredRows.find((row) => calculatedKey(row.name)===calculatedKey(name));
    if (current) { startEdit(current); setEditing(true); return; }
    const preset = defaults.find((item) => calculatedKey(item.title)===calculatedKey(name));
    reset();
    setSelectedCategoryId(categoryId);
    setLabel(name);
    if (preset) {
      setResultUnit(preset.unit);
      setDisplayUnit(displayOptions[preset.unit][0].value);
      setVatExcluded(preset.unit==="amount" && categoryCode!=="PAYMENT_MANAGEMENT");
      setDisplayOrder(preset.order);
      const mapped = preset.sourceCodes.map((code,index) => ({
        metricId: metrics.find((metric) => metric.code===code)?.id ?? "",
        op: preset.operators[index],
      }));
      setTerms(mapped);
      if (mapped.some((term) => !term.metricId)) setMessage("일부 계산 원본이 비활성화되었거나 존재하지 않습니다. 원본을 확인해주세요.");
      else setMessage("기존 자동 계산식입니다. 저장하면 다음 날부터 사용자 설정 계산식으로 대체합니다.");
    }
    setEditing(true);
  }
  useEffect(() => {
    if (editRequest?.categoryId!==categoryId) return;
    setPendingName(editRequest.name);
    setExpanded(true);
  }, [editRequest, categoryId]);
  useEffect(() => {
    if (!expanded || !pendingName || !metrics.length) return;
    editByName(pendingName);
    setPendingName(null);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [expanded, pendingName, metrics.length]);

  function startEdit(row: Formula) {
    setRuleGroupId(row.rule_group_id);
    setSelectedCategoryId(row.category_id);
    setLabel(row.name);
    setResultUnit(row.result_unit);
    setDisplayUnit(row.display_unit);
    setVatExcluded(row.vat_excluded);
    setEmphasize(row.emphasize);
    setActive(row.is_active);
    setDisplayOrder(row.display_order);
    setTerms(row.terms);
    setEditing(true);
    setMessage("수정한 계산식은 다음 달력일 0시부터 적용되며 이전 버전은 보존됩니다.");
  }

  function reset() {
    setRuleGroupId(null);
    setLabel("");
    setResultUnit("amount");
    setDisplayUnit("kk");
    setVatExcluded(false);
    setEmphasize(true);
    setActive(true);
    setDisplayOrder(1000);
    setTerms([{ metricId: "", op: "+" }, { metricId: "", op: "-" }]);
    setSelectedCategoryId(categoryId);
  }

  async function saveFormula(overrideActive?: boolean) {
    if (busy) return;
    if (!selectedCategoryId || !label.trim() || terms.some((term) => !term.metricId)) {
      setMessage("분류·계산행 제목·계산 원본을 모두 선택해주세요.");
      return;
    }
    if (new Set(terms.map((term) => term.metricId)).size !== terms.length) {
      setMessage("동일한 원본 항목이 중복되었습니다.");
      return;
    }
    if (!window.confirm("계산식 저장은 다음 날부터 적용됩니다. 기존 확정 보고서와 원본 데이터는 바꾸지 않습니다. 계속하시겠습니까?")) return;
    setBusy(true); setMessage("");
    try {
      const { error } = await supabase.rpc("admin_save_closing_formula", {
        p_rule_group_id: ruleGroupId,
        p_category_id: selectedCategoryId,
        p_name: label.trim(),
        p_result_unit: resultUnit,
        p_display_unit: displayUnit,
        p_vat_excluded: resultUnit === "amount" && vatExcluded,
        p_emphasize: emphasize,
        p_is_active: overrideActive ?? active,
        p_display_order: displayOrder,
        p_terms: terms,
      });
      if (error) throw error;
      await reload();
      setMessage("저장됐습니다. 다음 날부터 적용되며 이전 날짜의 설정 이력은 보존됩니다.");
      reset(); setEditing(false);
    } catch (error) {
      setMessage(error instanceof Error ? error.message : "계산식 저장에 실패했습니다.");
    } finally {
      setBusy(false);
    }
  }

  async function saveMetricDisplay(metric: Metric) {
    if (busy) return;
    if (!window.confirm("표시 단위나 VAT 설정 변경은 과거 보고서의 표시에도 영향을 줄 수 있습니다. 계속하시겠습니까?")) return;
    setBusy(true); setMessage("");
    try {
      const { error } = await supabase.rpc("admin_update_metric_display_settings", {
        p_metric_id: metric.id,
        p_display_unit: metric.display_unit,
        p_vat_excluded: metric.unit === "amount" && metric.vat_excluded,
      });
      if (error) throw error;
      await reload();
      setMessage("항목 표시 설정이 저장됐습니다.");
    } catch (error) {
      setMessage(error instanceof Error ? error.message : "표시 설정 저장 실패");
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="mt-3 rounded-[12px] border border-[#E5E7EA] bg-[#FCFCFD] px-3 py-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <h4 className="text-[12px] font-black text-[#292C31]">{categoryName} · 계산항목</h4>
          <p className="mt-1 text-[10px] text-[#777C84]">기존 합계·성공률과 신규 계산행은 이 분류에서만 관리합니다.</p>
        </div>
        <div className="flex gap-2">
          <button type="button" onClick={() => {setExpanded(true); setEditing(true); reset();setMessage("");}}
            className="rounded-lg border border-[#A50034] px-3 py-2 text-[10px] font-bold text-[#A50034]">+ 새 계산행</button>
          <button type="button" onClick={() => setExpanded((value) => !value)}
            className="rounded-lg border px-3 py-2 text-[10px] font-bold">{expanded ? "접기" : "기존 계산식 보기"}</button>
        </div>
      </div>
      <div className="mt-2 overflow-x-auto">
        <table className="w-full text-[11px]">
          <tbody>
            {defaults.filter((item) => !configuredRows.some((row) => calculatedKey(row.name)===calculatedKey(item.title))).map((item) => (
              <tr key={item.title} className="border-t">
                <td className="py-2 font-bold">{item.title}</td>
                <td className="text-[#777C84]">기존 자동계산 · {item.sourceCodes.length}개 원본</td>
                <td className="text-right"><button className="rounded-md border px-3 py-1.5" type="button"
                  onClick={() => {setExpanded(true); setPendingName(item.title);}}>계산식 조회·수정</button></td>
              </tr>
            ))}
            {configuredRows.map((row) => (
              <tr key={row.rule_group_id} className="border-t">
                <td className="py-2 font-bold">{row.name}</td>
                <td className="text-[#777C84]">{row.is_active ? "사용중" : "사용중지"} · {row.effective_from} 적용</td>
                <td className="text-right"><button className="rounded-md border px-3 py-1.5" type="button"
                  onClick={() => {setExpanded(true);startEdit(row);}}>계산식 조회·수정</button></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {expanded && (
        <div className="space-y-3 border-t border-[#ECEEF1] pt-3">
          <p className="text-[11px] leading-5 text-[#666D76]">
            기존 자동 집계 및 성공률 계산은 유지됩니다. 신규 계산행은 같은 분류의 활성 원본 항목만 선택합니다.
            계산식은 왼쪽부터 순서대로 평가하며, 같은 단위끼리의 합·차 또는 유효한 곱·나눗셈만 허용합니다.
            계산행은 다음 날부터 적용하여 이전 마감보고를 보존합니다.
          </p>
          {message && <p role="status" className="rounded-[9px] bg-[#F7F8FA] p-3 text-[11px] font-semibold text-[#A50034]">{message}</p>}
          {editing && <div className="space-y-3 rounded-[12px] border border-[#E5E7EA] bg-white p-4">
            <h4 className="text-[13px] font-black">계산식 조회 / 수정</h4>
            <div className="grid grid-cols-1 gap-2 md:grid-cols-3">
              <label className="text-[11px] font-bold">분류
                <input readOnly className="mt-1 h-9 w-full rounded-lg border bg-[#F7F8FA] px-2" value={categoryName}/>
              </label>
              <label className="text-[11px] font-bold">계산행 제목
                <input className="mt-1 h-9 w-full rounded-lg border px-2" value={label} onChange={(e) => setLabel(e.target.value)} placeholder="예: 구독합계"/>
              </label>
              <label className="text-[11px] font-bold">표시 순서
                <input type="number" min={1} className="mt-1 h-9 w-full rounded-lg border px-2" value={displayOrder} onChange={(e) => setDisplayOrder(Number(e.target.value))}/>
              </label>
            </div>
            <div className="grid grid-cols-2 gap-2 md:grid-cols-5">
              <label className="text-[11px] font-bold">계산 결과
                <select value={resultUnit} className="mt-1 h-9 w-full rounded-lg border px-2" onChange={(e) => {
                  const unit = e.target.value as ResultUnit;
                  setResultUnit(unit); setDisplayUnit(displayOptions[unit][0].value);
                  if (unit !== "amount") setVatExcluded(false);
                }}>
                  <option value="amount">금액</option><option value="count">수량</option><option value="percent">비율</option>
                </select>
              </label>
              <label className="text-[11px] font-bold">표시 단위
                <select className="mt-1 h-9 w-full rounded-lg border px-2" value={displayUnit}
                  onChange={(e) => setDisplayUnit(e.target.value as DisplayUnit)}>
                  {displayOptions[resultUnit].map((option) => <option key={option.value} value={option.value}>{option.label}</option>)}
                </select>
              </label>
              <label className="text-[11px] font-bold">VAT
                <select className="mt-1 h-9 w-full rounded-lg border px-2" disabled={resultUnit !== "amount"}
                  value={vatExcluded ? "excluded" : "included"} onChange={(e) => setVatExcluded(e.target.value === "excluded")}>
                  <option value="included">포함</option><option value="excluded">별도</option>
                </select>
              </label>
              <label className="text-[11px] font-bold">강조
                <select className="mt-1 h-9 w-full rounded-lg border px-2" value={emphasize ? "Y" : "N"} onChange={(e) => setEmphasize(e.target.value === "Y")}>
                  <option value="Y">합계 강조</option><option value="N">일반 행</option>
                </select>
              </label>
              <label className="text-[11px] font-bold">사용 여부
                <select className="mt-1 h-9 w-full rounded-lg border px-2" value={active ? "Y" : "N"} onChange={(e) => setActive(e.target.value === "Y")}>
                  <option value="Y">사용중</option><option value="N">사용중지</option>
                </select>
              </label>
            </div>
            <div className="space-y-2">
              <p className="text-[11px] font-bold">계산 원본 선택 (2~8개)</p>
              {terms.map((term, index) => (
                <div className="flex items-center gap-2" key={index}>
                  <select className="h-9 w-24 rounded-lg border px-2 text-[11px]" value={term.op}
                    disabled={index === 0} onChange={(e) => setTerms((current) => current.map((x,i) => i===index ? {...x,op:e.target.value as Operator} : x))}>
                    <option value="+">더하기 +</option><option value="-">빼기 −</option>
                    <option value="*">곱하기 ×</option><option value="/">나누기 ÷</option>
                  </select>
                  <select className="h-9 min-w-0 flex-1 rounded-lg border px-2 text-[11px]" value={term.metricId}
                    onChange={(e) => setTerms((current) => current.map((x,i) => i===index ? {...x,metricId:e.target.value} : x))}>
                    <option value="">원본 항목 선택</option>
                    {available.map((metric) => <option key={metric.id} value={metric.id}>{metric.name} ({metric.unit === "amount" ? "금액" : metric.unit === "count" ? "수량" : "%"})</option>)}
                  </select>
                  <button type="button" className="rounded-lg border px-2 py-2 text-[11px]" disabled={terms.length<=2}
                    onClick={() => setTerms((current) => current.filter((_,i) => i!==index).map((item,i) => i===0 ? {...item,op:"+" as const} : item))}>삭제</button>
                </div>
              ))}
              <button type="button" disabled={terms.length>=8} onClick={() => setTerms((current) => [...current,{metricId:"",op:"+"}])}
                className="rounded-lg border px-3 py-2 text-[11px] font-semibold">+ 계산 항목 추가</button>
            </div>
            <p className="text-[11px] text-[#777C84]">
              미리보기: {label || "계산행"} = {terms.map((term,i) => (i ? " "+term.op+" " : "") + (available.find((metric) => metric.id===term.metricId)?.name || "[원본선택]")).join("")}
            </p>
            <div className="flex gap-2">
              <button type="button" disabled={busy} onClick={() => void saveFormula()} className="rounded-lg bg-[#A50034] px-4 py-2 text-[11px] font-bold text-white">계산행 저장</button>
              <button type="button" disabled={busy} onClick={reset} className="rounded-lg border px-4 py-2 text-[11px] font-bold">초기화</button>
            </div>
          </div>}
          {false && formulas.length > 0 && (
            <div className="space-y-2">
              <h4 className="text-[13px] font-black">저장된 계산행</h4>
              {formulas.map((row) => (
                <div className="flex flex-wrap items-center justify-between gap-2 rounded-lg border p-3" key={row.rule_group_id}>
                  <span className="text-[11px] font-bold">{row.name} · {categories.find((c) => c.id===row.category_id)?.name} · {row.is_active ? "사용중" : "사용중지"} · {row.effective_from} 적용</span>
                  <button type="button" className="rounded-lg border px-3 py-2 text-[11px]" onClick={() => startEdit(row)}>수정</button>
                </div>
              ))}
            </div>
          )}
        </div>
      )}
    </section>
  );
}
