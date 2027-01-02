/**
 * 지점 마감보고 카드의 분류/항목 배치를 설정과 동기화합니다.
 * 기존 get_closing_report_payload가 계산하던 행은 그 결과를 그대로 재사용합니다.
 * 기존 보고서에 없는 신규 항목만 daily_metric_values에서 읽어 추가합니다.
 * 기존 일실적/마감 보고서의 DB 행을 변경하지 않습니다.
 */
import { createClient } from "@/lib/supabase/client";

type DbClient = ReturnType<typeof createClient>;

type Pair = { daily: number; mtd: number };

export type ConfiguredCardRow = {
  label: string;
  path: string;
  unit: "amount" | "count" | "percent";
  metricId?: string;
  displayOrder?: number;
  displayUnit?: "won" | "kk" | "count" | "piece" | "percent" | null;
  formula?: Array<{
    path: string;
    unit: "amount" | "count" | "percent";
    op: "+" | "-" | "*" | "/";
    sourceVatExcluded?: boolean;
  }>;
  emphasize?: boolean;
  emphasizeKind?: "total" | "rate";
  dividerBefore?: boolean;
  vatExcluded?: boolean;
  sourceVatExcluded?: boolean;
};

export type ConfiguredCardSection = {
  section: string;
  rows: ConfiguredCardRow[];
};

type CategoryRow = {
  id: string;
  name: string;
  code?: string | null;
  display_order?: number | null;
  is_active?: boolean | null;
};

type MetricRow = {
  id: string;
  category_id: string;
  name: string;
  code?: string | null;
  display_order?: number | null;
  is_active?: boolean | null;
  aggregation_type?: string | null;
  numerator_metric_id?: string | null;
  denominator_metric_id?: string | null;
  unit?: string | null;
  vat_excluded?: boolean | null;
  display_unit?: "won" | "kk" | "count" | "piece" | "percent" | null;
};

type ReportRow = {
  id: string;
  manager_id: string;
  report_date: string;
  status: string;
};

type ValueRow = {
  report_id: string;
  metric_id: string;
  value: number | null;
};

type PayloadShape = {
  report_date: string;
  month_start: string;
  managers: Array<{ manager_id: string }>;
  totals: object;
};

function keyOf(text: string): string {
  return text.replace(/[\s\-_()\[\]\/]/g, "").toLowerCase();
}

function calculatedLabelKey(categoryCode: string | null | undefined, label: string): string {
  const key = keyOf(label);
  if ((categoryCode === "CONSULTING_MANAGEMENT" || categoryCode === "LEAD_MANAGEMENT")
    && (key === "성공율" || key === "성공률")) return "성공률";
  if (categoryCode === "GENERAL_SALES" && (key === "합계" || key === "총판합계")) return "합계";
  return key;
}

function categoryAliases(section: string): string[] {
  const key = keyOf(section);
  const synonyms: Record<string, string[]> = {
    판매: ["총판금액"],
    구독실적: ["구독총판", "구독총판금액"],
    교원실적: ["구독교원"],
    추적관리: ["가망객관리"],
    후기관리: ["후기관리"],
    newbestvat별도: ["newbest"],
    // '결제 관리'는 기존 보고카드의 결제금액 집계 섹션과 동일합니다.
    결제금액: ["결제관리"],
  };
  return [key, ...(synonyms[key] ?? [])].map(keyOf);
}

function metricAliases(label: string): string[] {
  const key = keyOf(label);
  const synonyms: Record<string, string[]> = {
    매장: ["매장판매"],
    외부: ["외부판매"],
    취소: ["판매취소"],
    구독판매: ["구독판매"],
    구독취소: ["구독취소"],
    교원판매: ["교원판매"],
    교원취소: ["교원취소"],
    입수건수: ["입수건수"],
    성공건수: ["성공건수"],
    웨딩카페: ["웨딩카페"],
    블로그: ["블로그"],
    입주카페: ["입주카페"],
    단톡방: ["단톡방"],
    네이버리뷰: ["네이버리뷰"],
  };
  return [key, ...(synonyms[key] ?? [])].map(keyOf);
}

// 실제 원본 집계값과 설정 항목의 연결은 변경 가능한 표시명이 아닌
// Supabase 설정의 고유 코드로 고정합니다. 계산/날짜/VAT 처리는
// 기존 get_closing_report_payload(date)의 검증된 결과를 그대로 사용합니다.
// 새로 만든 다른 지표는 기존 daily_metric_values 조회 경로를 유지합니다.
const REPORT_SOURCE_BINDINGS: Readonly<Record<string, {
  categoryCode: string;
  path: string;
}>> = {
  CUSTOM_METRIC_1CEE3022DAE24DC4889ED795E7CED4C3: {
    categoryCode: "CUSTOM_CATEGORY_CA462381A5A6478BBCC802032479837D",
    path: "newbest.sales",
  },
  CUSTOM_METRIC_05279A1176D04943844FB99B0D9E1171: {
    categoryCode: "CUSTOM_CATEGORY_CA462381A5A6478BBCC802032479837D",
    path: "newbest.revenue",
  },
  CASH_PAYMENT: {
    categoryCode: "PAYMENT_MANAGEMENT",
    path: "payment.cash",
  },
  CUSTOM_METRIC_3D45BC4B103A4683A799A6DA8C1E56DF: {
    categoryCode: "PAYMENT_MANAGEMENT",
    path: "payment.card_approval",
  },
  CUSTOM_METRIC_207ABA82455242E899CF8202D112661C: {
    categoryCode: "PAYMENT_MANAGEMENT",
    path: "payment.card_cancel",
  },
  CUSTOM_METRIC_EE8CE2A2AD384D91AA26297059EE1CDF: {
    categoryCode: "PAYMENT_MANAGEMENT",
    path: "payment.total",
  },
};

function reportSourcePath(category: CategoryRow, metric: MetricRow): string | null {
  const binding = REPORT_SOURCE_BINDINGS[metric.code ?? ""];
  return binding && binding.categoryCode === category.code ? binding.path : null;
}

function matchesLegacySection(category: CategoryRow, section: ConfiguredCardSection): boolean {
  // 코드로 연결된 집계 분류는 설정에서 이름을 바꿔도 같은 원본을 사용합니다.
  if (category.code === "CUSTOM_CATEGORY_CA462381A5A6478BBCC802032479837D") {
    return keyOf(section.section) === "newbestvat별도";
  }
  if (category.code === "PAYMENT_MANAGEMENT") {
    return keyOf(section.section) === "결제금액";
  }
  return categoryAliases(section.section).includes(keyOf(category.name));
}

function sortByConfiguredOrder<T extends { display_order?: number | null; name: string }>(
  a: T,
  b: T
): number {
  return (
    Number(a.display_order ?? 999999) - Number(b.display_order ?? 999999)
  ) || a.name.localeCompare(b.name, "ko-KR");
}

async function readPages<T>(
  request: (from: number, to: number) => PromiseLike<{
    data: T[] | null;
    error: { message: string } | null;
  }>
): Promise<T[]> {
  const all: T[] = [];
  const pageSize = 1000;
  for (let start = 0; start < 100000; start += pageSize) {
    const result = await request(start, start + pageSize - 1);
    if (result.error) throw new Error(result.error.message);
    const rows = result.data ?? [];
    all.push(...rows);
    if (rows.length < pageSize) return all;
  }
  throw new Error("마감보고 데이터의 안전 조회 한도를 초과했습니다.");
}

function pairFromCounts(
  records: ReadonlyArray<{ date: string; value: number }>,
  metric: MetricRow,
  reportDate: string
): Pair {
  const dailyValues = records.filter((r) => r.date === reportDate);
  const aggregate = (entries: typeof records) => {
    const sum = entries.reduce((s, r) => s + r.value, 0);
    return metric.aggregation_type === "average" && entries.length > 0
      ? sum / entries.length
      : sum;
  };
  return { daily: aggregate(dailyValues), mtd: aggregate(records) };
}

/**
 * 잠금/마감 여부, 기본 집계식, PNG 렌더링은 기존 컴포넌트가 담당합니다.
 */
export async function configureClosingCard<P extends PayloadShape>(
  supabase: DbClient,
  payload: P,
  legacySections: ConfiguredCardSection[]
): Promise<{ payload: P; sections: ConfiguredCardSection[] }> {
  const [categoriesResult, metricsResult] = await Promise.all([
    supabase.from("metric_categories").select("*").order("display_order"),
    supabase.from("metrics").select("*").order("display_order"),
  ]);
  if (categoriesResult.error) throw categoriesResult.error;
  if (metricsResult.error) throw metricsResult.error;

  const allCategories = (categoriesResult.data ?? []) as CategoryRow[];
  const allMetrics = (metricsResult.data ?? []) as MetricRow[];
  const activeCategories = allCategories
    .filter((category) => category.is_active !== false)
    .sort(sortByConfiguredOrder);
  const activeCategoryIds = new Set(activeCategories.map((category) => category.id));
  const activeMetrics = allMetrics
    .filter((metric) => metric.is_active !== false && activeCategoryIds.has(metric.category_id))
    .sort(sortByConfiguredOrder);

  // Resolve display settings as of report date, preserving finalized history.
  const displayHistoryResult = await supabase.from("metric_display_versions")
    .select("metric_id,effective_from,display_unit,vat_excluded")
    .lte("effective_from",payload.report_date)
    .order("effective_from",{ascending:false});
  if(displayHistoryResult.error) throw displayHistoryResult.error;
  const historyByMetric = new Map<string,{display_unit:string|null;vat_excluded:boolean}>();
  for(const entry of displayHistoryResult.data ?? []){
    if(!historyByMetric.has(entry.metric_id)) historyByMetric.set(entry.metric_id,{
      display_unit:entry.display_unit,vat_excluded:entry.vat_excluded,
    });
  }
  const displayFor = (metric: MetricRow) => historyByMetric.get(metric.id) ?? {
    display_unit: metric.display_unit ?? null,
    vat_excluded: metric.vat_excluded === true,
  };

  if (!activeCategories.length || !activeMetrics.length) {
    throw new Error("설정에 사용중인 일실적 분류 또는 항목이 없습니다.");
  }

  const sections: ConfiguredCardSection[] = [];
  const usedLegacySections = new Set<ConfiguredCardSection>();
  const customMetricIds = new Set<string>();

  for (const category of activeCategories) {
    const matchingLegacy = legacySections.find(
      (section) => matchesLegacySection(category, section) &&
        !usedLegacySections.has(section)
    );
    if (matchingLegacy) usedLegacySections.add(matchingLegacy);

    const categoryMetrics = activeMetrics.filter((metric) => metric.category_id === category.id);
    if (categoryMetrics.length === 0) continue;
    const rows: ConfiguredCardRow[] = [];
    const usedLegacyRows = new Set<ConfiguredCardRow>();

    for (const metric of categoryMetrics) {
      const sourcePath = reportSourcePath(category, metric);
      const legacyRow = sourcePath
        ? matchingLegacy?.rows.find((row) => !usedLegacyRows.has(row) && row.path === sourcePath)
        : matchingLegacy?.rows.find(
            (row) => !usedLegacyRows.has(row) && metricAliases(row.label).includes(keyOf(metric.name))
          );
      if (sourcePath && !legacyRow) {
        throw new Error(`마감보고 원본 집계 경로를 찾을 수 없습니다: ${category.name} / ${metric.name}`);
      }
      if (legacyRow) {
        rows.push({
          ...legacyRow,
          label: metric.name,
          metricId: metric.id,
          displayOrder: metric.display_order ?? undefined,
          displayUnit: displayFor(metric).display_unit as ConfiguredCardRow["displayUnit"],
          // get_closing_report_payload already divides NewBEST by 1.1.
          // Source metadata prevents a second VAT deduction.
          vatExcluded: metric.unit === "amount" && displayFor(metric).vat_excluded === true,
          sourceVatExcluded: legacyRow.path.startsWith("newbest."),
        });
        usedLegacyRows.add(legacyRow);
      } else {
        customMetricIds.add(metric.id);
        rows.push({
          label: metric.name,
          metricId: metric.id,
          displayOrder: metric.display_order ?? undefined,
          displayUnit: displayFor(metric).display_unit as ConfiguredCardRow["displayUnit"],
          path: `configured.${metric.id}`,
          unit: metric.unit === "amount" ? "amount" : metric.unit === "percent" ? "percent" : "count",
          emphasize: metric.aggregation_type === "rate",
          emphasizeKind: metric.aggregation_type === "rate" ? "rate" : undefined,
          vatExcluded: metric.unit === "amount" && displayFor(metric).vat_excluded === true,
          sourceVatExcluded: false,
        });
      }
    }

    // 현재 설정에 없는 기존 '계산 전용' 보조 행만 유지합니다.
    // 이미 설정에 등록되어 사용중지된 항목은 어떤 경우에도 복원하지 않습니다.
    // 설정에 없는 일반 입력행까지 남기면 사용중지 항목이 카드에 재등장할 수 있습니다.
    if (matchingLegacy) {
      const retainedCalculatedLabels = new Set([
        "합계", "구독합계", "교원합계", "결제합계", "성공률",
      ]);
      for (const row of matchingLegacy.rows) {
        if (usedLegacyRows.has(row)) continue;
        if (!retainedCalculatedLabels.has(keyOf(row.label))) continue;
        const explicitlyConfigured = allMetrics.some((metric) =>
          metric.category_id === category.id &&
          (metricAliases(row.label).includes(keyOf(metric.name)) ||
            reportSourcePath(category, metric) === row.path)
        );
        if (!explicitlyConfigured) {
          // Keep the precomputed subscription total and its VAT display in
          // sync with the two configured source rows, without altering the RPC.
          if (row.path === "subscription.general.total") {
            const sales = rows.find((item) => item.path === "subscription.general.sales");
            const cancel = rows.find((item) => item.path === "subscription.general.cancel");
            rows.push({
              ...row,
              vatExcluded: Boolean(sales?.vatExcluded && cancel?.vatExcluded),
            });
          } else {
            rows.push(row);
          }
        }
      }
    }

    if (rows.length) sections.push({ section: category.name, rows });
  }

  // Versioned configurable calculated rows. Existing fixed totals remain untouched
  // unless an explicitly configured formula replaces a named calculated row.
  const formulaResult = await supabase.from("closing_formula_versions")
    .select("*").lte("effective_from", payload.report_date)
    .order("effective_from", { ascending: false }).order("created_at", { ascending: false });
  if (formulaResult.error) throw formulaResult.error;
  const processedGroups = new Set<string>();
  for (const source of formulaResult.data ?? []) {
    const rule = source as {
      rule_group_id: string; category_id: string; name: string;
      result_unit: "amount" | "count" | "percent";
      display_unit: "won" | "kk" | "count" | "piece" | "percent";
      vat_excluded: boolean; emphasize: boolean; is_active: boolean;
      display_order: number; terms: Array<{ metricId: string; op: "+" | "-" | "*" | "/" }>;
    };
    if (processedGroups.has(rule.rule_group_id)) continue;
    processedGroups.add(rule.rule_group_id);
    const category = activeCategories.find((candidate) => candidate.id === rule.category_id);
    if (!category) continue;
    const section = sections.find((candidate) => candidate.section === category.name);
    if (!section) continue;
    if (!rule.is_active) {
      // Deactivation hides the configured formula, including a former legacy total.
      const previousIndex = section.rows.findIndex((item) =>
        calculatedLabelKey(category.code,item.label) === calculatedLabelKey(category.code,rule.name));
      if (previousIndex >= 0 &&
        (section.rows[previousIndex].emphasizeKind === "total" || section.rows[previousIndex].emphasizeKind === "rate")) {
        section.rows.splice(previousIndex, 1);
      }
      continue;
    }
    if (!Array.isArray(rule.terms) || rule.terms.length < 2) {
      throw new Error(`계산식의 원본 항목이 올바르지 않습니다: ${rule.name}`);
    }
    const sourceTerms = rule.terms.map((term) => {
      const item = section.rows.find((candidate) => candidate.metricId === term.metricId);
      if (!item) {
        throw new Error(`계산식 원본이 현재 보고서에 없습니다: ${rule.name}`);
      }
      return {
        path: item.path, unit: item.unit, op: term.op,
        sourceVatExcluded: item.sourceVatExcluded,
      };
    });
    const computed: ConfiguredCardRow = {
      label: rule.name,
      path: `closing_formula.${rule.rule_group_id}`,
      unit: rule.result_unit,
      displayUnit: rule.display_unit,
      displayOrder: rule.display_order,
      emphasize: rule.emphasize,
      emphasizeKind: rule.emphasize ? "total" : undefined,
      vatExcluded: rule.result_unit === "amount" && rule.vat_excluded,
      formula: sourceTerms,
    };
    const existing = section.rows.findIndex((item) =>
      calculatedLabelKey(category.code,item.label) === calculatedLabelKey(category.code,rule.name));
    if (existing >= 0) {
      if (section.rows[existing].formula) {
        throw new Error(`같은 이름의 계산행이 중복되었습니다: ${rule.name}`);
      }
      if (section.rows[existing].emphasizeKind !== "total" && section.rows[existing].emphasizeKind !== "rate") {
        throw new Error(`계산행 이름이 기존 입력 항목과 중복됩니다: ${rule.name}`);
      }
      section.rows[existing] = computed;
    } else {
      const targetIndex = section.rows.findIndex((item) =>
        item.displayOrder != null && item.displayOrder > rule.display_order
      );
      if (targetIndex < 0) section.rows.push(computed);
      else section.rows.splice(targetIndex, 0, computed);
    }
  }

  // 보고카드의 표시 분류는 설정에서 사용중인 분류만 사용합니다.
  // 기존 고정 분류는 설정에 등록된 경우에만 위 순서에서 연결됩니다.

  if (!customMetricIds.size) {
    return { payload, sections };
  }

  const monthReports = await readPages<ReportRow>((start, end) =>
    supabase.from("daily_reports")
      .select("id,manager_id,report_date,status")
      .gte("report_date", payload.month_start)
      .lte("report_date", payload.report_date)
      .order("id")
      .range(start, end)
  );
  const includedManagerIds = new Set(payload.managers.map((manager) => manager.manager_id));
  const eligible = monthReports.filter((report) =>
    includedManagerIds.has(report.manager_id) &&
    (report.status === "submitted" || report.status === "closed")
  );
  const reportById = new Map(eligible.map((report) => [report.id, report]));
  const metricValueRows: ValueRow[] = [];

  // PostgREST .in 길이 제한을 피하기 위해 80개 report씩 조회합니다.
  for (let index = 0; index < eligible.length; index += 80) {
    const reportIds = eligible.slice(index, index + 80).map((report) => report.id);
    if (!reportIds.length) continue;
    const values = await readPages<ValueRow>((start, end) =>
      supabase.from("daily_metric_values")
        .select("report_id,metric_id,value")
        .in("report_id", reportIds)
        .in("metric_id", Array.from(customMetricIds))
        .order("report_id")
        .order("metric_id")
        .range(start, end)
    );
    metricValueRows.push(...values);
  }

  const byManager = new Map<string, Map<string, Array<{ date: string; value: number }>>>();
  for (const valueRow of metricValueRows) {
    const report = reportById.get(valueRow.report_id);
    if (!report) continue;
    let byMetric = byManager.get(report.manager_id);
    if (!byMetric) {
      byMetric = new Map();
      byManager.set(report.manager_id, byMetric);
    }
    let records = byMetric.get(valueRow.metric_id);
    if (!records) {
      records = [];
      byMetric.set(valueRow.metric_id, records);
    }
    records.push({ date: report.report_date, value: Number(valueRow.value ?? 0) });
  }

  const allCustom = activeMetrics.filter((metric) => customMetricIds.has(metric.id));
  const lookupMetric = new Map(allMetrics.map((metric) => [metric.id, metric]));

  const getPair = (
    metric: MetricRow,
    managerId: string | null,
    visited: ReadonlySet<string> = new Set()
  ): Pair => {
    if (visited.has(metric.id)) {
      throw new Error(`순환 참조된 계산 지표입니다: ${metric.name}`);
    }
    if (metric.aggregation_type === "rate" && metric.numerator_metric_id && metric.denominator_metric_id) {
      const numerator = lookupMetric.get(metric.numerator_metric_id);
      const denominator = lookupMetric.get(metric.denominator_metric_id);
      if (numerator && denominator) {
        const nextVisited = new Set([...visited, metric.id]);
        const top = getPair(numerator, managerId, nextVisited);
        const bottom = getPair(denominator, managerId, nextVisited);
        return {
          daily: bottom.daily !== 0 ? top.daily / bottom.daily * 100 : 0,
          mtd: bottom.mtd !== 0 ? top.mtd / bottom.mtd * 100 : 0,
        };
      }
    }
    const records: Array<{ date: string; value: number }> = [];
    for (const [id, metricMap] of byManager) {
      if (managerId !== null && id !== managerId) continue;
      records.push(...(metricMap.get(metric.id) ?? []));
    }
    return pairFromCounts(records, metric, payload.report_date);
  };

  // 비율 계산의 분자/분모까지 값 조회 대상에 포함하지 않았다면 오류가 납니다.
  // 따라서 계산비율에 사용되는 원본 지표의 값을 추가로 조회하여 정확히 계산합니다.
  const sources = new Set<string>();
  const collectSources = (metric: MetricRow, seen: ReadonlySet<string>) => {
    if (seen.has(metric.id)) {
      throw new Error(`순환 참조된 계산 지표입니다: ${metric.name}`);
    }
    if (metric.aggregation_type !== "rate") return;
    if (!metric.numerator_metric_id || !metric.denominator_metric_id) {
      throw new Error(`계산 지표의 분자/분모가 없습니다: ${metric.name}`);
    }
    const path = new Set([...seen, metric.id]);
    for (const id of [metric.numerator_metric_id, metric.denominator_metric_id]) {
      const sourceMetric = lookupMetric.get(id);
      if (!sourceMetric) throw new Error(`계산 원본 지표를 찾을 수 없습니다: ${metric.name}`);
      sources.add(id);
      collectSources(sourceMetric, path);
    }
  };
  for (const metric of allCustom) collectSources(metric, new Set());
  const missingSources = [...sources].filter((id) => !customMetricIds.has(id));
  if (missingSources.length) {
    for (let index = 0; index < eligible.length; index += 80) {
      const ids = eligible.slice(index, index + 80).map((report) => report.id);
      const values = await readPages<ValueRow>((start, end) =>
        supabase.from("daily_metric_values")
          .select("report_id,metric_id,value")
          .in("report_id", ids)
          .in("metric_id", missingSources)
          .order("report_id")
          .order("metric_id")
          .range(start, end)
      );
      for (const valueRow of values) {
        const report = reportById.get(valueRow.report_id);
        if (!report) continue;
        let byMetric = byManager.get(report.manager_id);
        if (!byMetric) { byMetric = new Map(); byManager.set(report.manager_id, byMetric); }
        let records = byMetric.get(valueRow.metric_id);
        if (!records) { records = []; byMetric.set(valueRow.metric_id, records); }
        records.push({ date: report.report_date, value: Number(valueRow.value ?? 0) });
      }
    }
  }

  const managers = payload.managers.map((manager) => ({
    ...manager,
    configured: Object.fromEntries(allCustom.map((metric) => [metric.id, getPair(metric, manager.manager_id)])),
  }));
  const totals = {
    ...payload.totals,
    configured: Object.fromEntries(allCustom.map((metric) => [metric.id, getPair(metric, null)])),
  };
  return {
    payload: { ...payload, managers, totals } as P,
    sections,
  };
}
