"use client";

/* eslint-disable @next/next/no-img-element */

import {
  useCallback,
  useEffect,
  useMemo,
  useState,
} from "react";
import {
  Download,
  Image as ImageIcon,
  LoaderCircle,
  LockKeyhole,
} from "lucide-react";

import { createClient } from "@/lib/supabase/client";
import { configureClosingCard } from "@/lib/closing/configured-report-card";


type ValuePair = {
  daily: number;
  mtd: number;
};


type ReportManager = {
  manager_id: string;
  employee_no: string | null;
  manager_name: string;
  display_order: number;

  sales: {
    store: ValuePair;
    outside: ValuePair;
    cancel: ValuePair;
    total: ValuePair;
  };

  subscription: {
    general: {
      sales: ValuePair;
      cancel: ValuePair;
      total: ValuePair;
    };
    kyowon: {
      sales: ValuePair;
      cancel: ValuePair;
      total: ValuePair;
    };
  };

  newbest: {
    sales: ValuePair;
    revenue: ValuePair;
  };

  counseling: {
    count: ValuePair;
    sales_count: ValuePair;
    success_rate: ValuePair;
  };

  lead: {
    in: ValuePair;
    success: ValuePair;
    success_rate: ValuePair;
  };

  payment: {
    cash: ValuePair;
    card_approval: ValuePair;
    card_cancel: ValuePair;
    total: ValuePair;
  };

  review: {
    wedding_cafe: ValuePair;
    blog: ValuePair;
    movein_cafe: ValuePair;
    group_chat: ValuePair;
    naver: ValuePair;
    total: ValuePair;
  };
};


type ClosingReportPayload = {
  report_date: string;
  month_start: string;
  manager_count: number;
  closing: {
    status: string;
    is_closed: boolean;
    revision_no: number;
    first_closed_at: string | null;
    last_closed_at: string | null;
  };
  managers: ReportManager[];
  totals: Omit<
    ReportManager,
    | "manager_id"
    | "employee_no"
    | "manager_name"
    | "display_order"
  >;
};


type Props = {
  reportDate: string;
  isClosed: boolean;
  refreshKey?: string | number;
};


type UnitType =
  | "amount"
  | "count"
  | "percent";


type ReportRow = {
  label: string;
  path: string;
  unit: UnitType;
  displayUnit?: "won" | "kk" | "count" | "piece" | "percent" | null;
  formula?: Array<{
    path: string;
    unit: UnitType;
    op: "+" | "-" | "*" | "/";
    sourceVatExcluded?: boolean;
  }>;
  emphasize?: boolean;
  emphasizeKind?: "total" | "rate";
  dividerBefore?: boolean;
  vatExcluded?: boolean;
  sourceVatExcluded?: boolean;
};


type ReportSection = {
  section: string;
  rows: ReportRow[];
};


const REPORT_SECTIONS: ReportSection[] = [
  {
    section: "판매",
    rows: [
      {
        label: "매장",
        path: "sales.store",
        unit: "amount",
      },
      {
        label: "외부",
        path: "sales.outside",
        unit: "amount",
      },
      {
        label: "취소",
        path: "sales.cancel",
        unit: "amount",
      },
      {
        label: "합계",
        path: "sales.total",
        unit: "amount",
        emphasize: true,
        emphasizeKind: "total",
      },
    ],
  },
  {
    section: "구독실적",
    rows: [
      {
        label: "구독판매",
        path: "subscription.general.sales",
        unit: "amount",
      },
      {
        label: "구독취소",
        path: "subscription.general.cancel",
        unit: "amount",
      },
      {
        label: "구독합계",
        path: "subscription.general.total",
        unit: "amount",
        emphasize: true,
        emphasizeKind: "total",
      },
    ],
  },
  {
    section: "교원실적",
    rows: [
      {
        label: "교원판매",
        path: "subscription.kyowon.sales",
        unit: "count",
      },
      {
        label: "교원취소",
        path: "subscription.kyowon.cancel",
        unit: "count",
      },
      {
        label: "교원합계",
        path: "subscription.kyowon.total",
        unit: "count",
        emphasize: true,
        emphasizeKind: "total",
      },
    ],
  },
  {
    section: "NewBEST\n(VAT별도)",
    rows: [
      {
        label: "판매",
        path: "newbest.sales",
        unit: "amount",
      },
      {
        label: "매출",
        path: "newbest.revenue",
        unit: "amount",
      },
    ],
  },
  {
    section: "상담관리",
    rows: [
      {
        label: "상담건수",
        path: "counseling.count",
        unit: "count",
      },
      {
        label: "판매건수",
        path: "counseling.sales_count",
        unit: "count",
      },
      {
        label: "성공률",
        path: "counseling.success_rate",
        unit: "percent",
        emphasize: true,
        emphasizeKind: "rate",
      },
    ],
  },
  {
    section: "추적관리",
    rows: [
      {
        label: "입수건수",
        path: "lead.in",
        unit: "count",
      },
      {
        label: "성공건수",
        path: "lead.success",
        unit: "count",
      },
      {
        label: "성공률",
        path: "lead.success_rate",
        unit: "percent",
        emphasize: true,
        emphasizeKind: "rate",
      },
    ],
  },
  {
    section: "결제금액",
    rows: [
      {
        label: "현금결제",
        path: "payment.cash",
        unit: "amount",
      },
      {
        label: "카드결제",
        path: "payment.card_approval",
        unit: "amount",
      },
      {
        label: "취소금액",
        path: "payment.card_cancel",
        unit: "amount",
      },
      {
        label: "결제합계",
        path: "payment.total",
        unit: "amount",
        emphasize: true,
        emphasizeKind: "total",
      },
    ],
  },
  {
    section: "후기관리",
    rows: [
      {
        label: "웨딩카페",
        path: "review.wedding_cafe",
        unit: "count",
      },
      {
        label: "블로그",
        path: "review.blog",
        unit: "count",
      },
      {
        label: "입주카페",
        path: "review.movein_cafe",
        unit: "count",
      },
      {
        label: "단톡방",
        path: "review.group_chat",
        unit: "count",
      },
      {
        label: "네이버리뷰",
        path: "review.naver",
        unit: "count",
      },
      {
        label: "합계",
        path: "review.total",
        unit: "count",
        emphasize: true,
        emphasizeKind: "total",
      },
    ],
  },
];


function numberValue(value: unknown) {
  const parsed = Number(value ?? 0);

  return Number.isFinite(parsed)
    ? parsed
    : 0;
}


function getPair(
  source: unknown,
  path: string
): ValuePair {
  const parts = path.split(".");
  let current = source as Record<string, unknown> | null;

  for (const part of parts) {
    if (
      !current ||
      typeof current !== "object"
    ) {
      return {
        daily: 0,
        mtd: 0,
      };
    }

    current = current[
      part
    ] as Record<string, unknown> | null;
  }

  if (
    !current ||
    typeof current !== "object"
  ) {
    return {
      daily: 0,
      mtd: 0,
    };
  }

  return {
    daily: numberValue(
      current.daily
    ),
    mtd: numberValue(
      current.mtd
    ),
  };
}


function formatValue(
  value: number,
  row: ReportRow
) {
  if (value === 0) {
    return "";
  }
  const unit = row.unit;
  if (row.displayUnit === "won") {
    return value.toLocaleString("ko-KR", { maximumFractionDigits: 0 });
  }
  if (unit === "percent" || row.displayUnit === "percent") {
    return `${value.toLocaleString(
      "ko-KR",
      {
        minimumFractionDigits:
          Number.isInteger(value)
            ? 0
            : 1,
        maximumFractionDigits: 1,
      }
    )}%`;
  }

  if (unit === "amount") {
    const kk =
      value / 1_000_000;

    return kk.toLocaleString(
      "ko-KR",
      {
        minimumFractionDigits: 1,
        maximumFractionDigits: 1,
      }
    );
  }

  const count = value.toLocaleString(
    "ko-KR",
    { minimumFractionDigits: 0, maximumFractionDigits: 1 }
  );
  return row.displayUnit === "piece" ? `${count}개` : row.displayUnit === "count" ? `${count}건` : count;
}


// The legacy NewBEST RPC already returns VAT-excluded values (/1.1).
// Other amount paths contain gross/raw values. Convert at render time only;
// never mutate the shared payload used for totals or any other calculation.
function reportAmount(value: number, row: ReportRow): number {
  if (row.unit !== "amount") return value;
  if (row.vatExcluded) return row.sourceVatExcluded ? value : value / 1.1;
  return row.sourceVatExcluded ? value * 1.1 : value;
}

// Card-only display calculation. Keep the RPC payload and its source totals intact.
// A rendered amount subtotal must use the very same VAT-adjusted components
// as the rows above it, for both per-manager and overall daily/MTD columns.
const AMOUNT_TOTAL_COMPONENTS: Readonly<Record<string, readonly [string, string, string]>> = {
  "sales.total": ["sales.store", "sales.outside", "sales.cancel"],
  "payment.total": ["payment.cash", "payment.card_approval", "payment.card_cancel"],
};

function amountTotalComponents(row: ReportRow, section: ReportSection): ReportRow[] | null {
  const paths = AMOUNT_TOTAL_COMPONENTS[row.path];
  if (!paths || row.unit !== "amount") return null;
  const components = paths.map((path) =>
    section.rows.find((candidate) => candidate.path === path && candidate.unit === "amount")
  );
  // Never silently change a historical subtotal if the configured inputs
  // are incomplete or are hidden from this card.
  return components.every((component) => component !== undefined)
    ? components as ReportRow[]
    : null;
}

function getDisplayPair(source: unknown, row: ReportRow, section: ReportSection): ValuePair {
  // Formula rows operate on raw source values and normalize each monetary
  // operand once to the target VAT basis. The shared RPC payload is immutable.
  if (row.formula?.length) {
    const calculate = (period: "daily" | "mtd"): number => {
      let accumulator = 0;
      row.formula!.forEach((term, index) => {
        const raw = getPair(source, term.path)[period];
        const operand = term.unit === "amount"
          ? reportAmount(raw, {
              label: row.label, path: term.path, unit: "amount",
              vatExcluded: row.vatExcluded,
              sourceVatExcluded: term.sourceVatExcluded,
            })
          : term.unit === "percent" ? raw / 100 : raw;
        if (index === 0) accumulator = operand;
        else if (term.op === "+") accumulator += operand;
        else if (term.op === "-") accumulator -= operand;
        else if (term.op === "*") accumulator *= operand;
        else accumulator = operand === 0 ? 0 : accumulator / operand;
      });
      const result = row.unit === "percent" ? accumulator * 100 : accumulator;
      return Number.isFinite(result) ? result : 0;
    };
    return { daily: calculate("daily"), mtd: calculate("mtd") };
  }
  const components = amountTotalComponents(row, section);
  if (!components) {
    const original = getPair(source, row.path);
    return {
      daily: reportAmount(original.daily, row),
      mtd: reportAmount(original.mtd, row),
    };
  }
  const [positiveA, positiveB, negative] = components.map((component) => {
    const value = getPair(source, component.path);
    return {
      daily: reportAmount(value.daily, component),
      mtd: reportAmount(value.mtd, component),
    };
  });
  return {
    daily: positiveA.daily + positiveB.daily - negative.daily,
    mtd: positiveA.mtd + positiveB.mtd - negative.mtd,
  };
}

function showVatCaption(row: ReportRow, section: ReportSection): boolean {
  if (row.unit !== "amount") return false;
  const components = amountTotalComponents(row, section);
  return components
    ? components.every((component) => component.vatExcluded === true)
    : row.vatExcluded === true;
}


function getDateTitle(
  reportDate: string
) {
  const date = new Date(
    `${reportDate}T00:00:00+09:00`
  );

  if (
    Number.isNaN(
      date.getTime()
    )
  ) {
    return reportDate;
  }

  return new Intl.DateTimeFormat(
    "ko-KR",
    {
      timeZone: "Asia/Seoul",
      year: "numeric",
      month: "long",
      day: "numeric",
      weekday: "long",
    }
  ).format(date);
}


function drawReportCanvas(
  payload: ClosingReportPayload,
  sections: ReportSection[] = REPORT_SECTIONS
) {
  /*
   * KakaoTalk mobile report image (rendering only).
   * Source values, VAT conversions, report totals and the report RPC stay
   * unchanged. Every manager occupies one column; each cell has daily/MTD.
   * More than six managers are displayed in consecutive blocks in ONE PNG.
   */
  const managers = payload.managers ?? [];
  const MANAGERS_PER_BLOCK = 6;
  const managerBlocks: ReportManager[][] = [];

  for (let i = 0; i < managers.length; i += MANAGERS_PER_BLOCK) {
    managerBlocks.push(managers.slice(i, i + MANAGERS_PER_BLOCK));
  }
  if (managerBlocks.length === 0) {
    managerBlocks.push([]);
  }

  const logicalWidth = 1120;
  const pageMargin = 30;
  // The heading is kept clear of smartphone image-viewer overlays.
  const topSafeMargin = 92;
  const tableWidth = logicalWidth - pageMargin * 2;
  const itemWidth = 166;
  const periodWidth = 80;
  const totalWidth = 145;
  const headerHeight = 55;
  const sectionTitleHeight = 53;
  // 105px per item = 52.5px for each daily / monthly value.
  const rowHeight = 105;
  const sectionGap = 28;
  const titleHeight = 128;
  const blockLabelHeight = managerBlocks.length > 1 ? 64 : 0;
  const footerHeight = 25;
  const fontFamily =
    "'Pretendard', 'Noto Sans KR', 'Malgun Gothic', sans-serif";

  const colors = {
    page: "#FFFFFF",
    title: "#20242A",
    lgRed: "#A50034",
    header: "#234A68",
    headerText: "#FFFFFF",
    border: "#BFC5CC",
    strongBorder: "#828A93",
    body: "#FFFFFF",
    totalRow: "#FFF6E8",
    rateRow: "#FFFFFF",
    totalColumn: "#FFF8EC",
    totalColumnStrong: "#FFF0DA",
    text: "#252A31",
    muted: "#69717A",
    totalHeader: "#C97820",
  };

  const sectionsHeight = sections.reduce(
    (height, section) =>
      height +
      sectionTitleHeight +
      headerHeight +
      section.rows.length * rowHeight +
      sectionGap,
    0
  );

  // Keep the canvas dimension safe as the manager/category list grows.
  const logicalHeight =
    topSafeMargin +
    titleHeight +
    managerBlocks.length * (blockLabelHeight + sectionsHeight) +
    footerHeight +
    pageMargin;
  const scale = Math.min(2, 16000 / logicalHeight);
  const canvas = document.createElement("canvas");
  canvas.width = Math.round(logicalWidth * scale);
  canvas.height = Math.round(logicalHeight * scale);
  const context = canvas.getContext("2d");

  if (!context) {
    throw new Error("마감보고 이미지를 생성할 수 없습니다.");
  }

  context.scale(scale, scale);
  context.fillStyle = colors.page;
  context.fillRect(0, 0, logicalWidth, logicalHeight);

  const rect = (
    x: number,
    y: number,
    width: number,
    height: number,
    fill: string,
    stroke = colors.border,
    lineWidth = 1
  ) => {
    context.fillStyle = fill;
    context.fillRect(x, y, width, height);
    context.strokeStyle = stroke;
    context.lineWidth = lineWidth;
    context.strokeRect(x, y, width, height);
  };

  const text = (
    value: string,
    x: number,
    y: number,
    width: number,
    height: number,
    options: {
      size?: number;
      minSize?: number;
      weight?: number;
      color?: string;
      align?: CanvasTextAlign;
      padding?: number;
    } = {}
  ) => {
    if (!value) return;
    const {
      size = 25,
      minSize = 15,
      weight = 700,
      color = colors.text,
      align = "center",
      padding = 10,
    } = options;
    let actualSize = size;
    const maxTextWidth = Math.max(width - padding * 2, 10);

    context.textAlign = align;
    context.textBaseline = "middle";
    context.fillStyle = color;
    context.font = `${weight} ${actualSize}px ${fontFamily}`;

    // Numbers and long configured labels must never overflow the next cell.
    while (
      context.measureText(value).width > maxTextWidth &&
      actualSize > minSize
    ) {
      actualSize -= 1;
      context.font = `${weight} ${actualSize}px ${fontFamily}`;
    }

    const actualX =
      align === "left"
        ? x + padding
        : align === "right"
          ? x + width - padding
          : x + width / 2;

    context.save();
    context.beginPath();
    context.rect(x + 2, y + 2, width - 4, height - 4);
    context.clip();
    context.fillText(value, actualX, y + height / 2, maxTextWidth);
    context.restore();
  };

  const drawValuePair = (
    pair: ValuePair,
    row: ReportRow,
    x: number,
    y: number,
    width: number,
    isTotal: boolean
  ) => {
    const fill = isTotal
      ? row.emphasize
        ? colors.totalColumnStrong
        : colors.totalColumn
      : row.emphasizeKind === "rate"
        ? colors.rateRow
        : row.emphasize
          ? colors.totalRow
          : colors.body;
    rect(x, y, width, rowHeight, fill);

    // The daily/monthly label is drawn once in the adjacent period column.
    // Keep every value and formatting rule exactly as before.
    const values = [pair.daily, pair.mtd];
    const halfHeight = rowHeight / 2;
    values.forEach((value, index) => {
      const displayed = formatValue(value, row);
      // Existing rule: a zero value remains a blank cell.
      if (!displayed) return;

      text(displayed, x, y + index * halfHeight, width, halfHeight, {
        size: isTotal ? 24 : 23,
        minSize: 15,
        weight: isTotal || row.emphasize ? 900 : 750,
        align: "right",
        padding: 10,
      });
    });
  };

  // A single continuous line splits daily/monthly values within each item.
  // A stronger divider separates different items, including review items.
  const drawHorizontalRule = (y: number, x: number, width: number, color: string, thickness: number) => {
    context.beginPath();
    context.strokeStyle = color;
    context.lineWidth = thickness;
    context.moveTo(x, y);
    context.lineTo(x + width, y);
    context.stroke();
  };

  // No separate KPI summary: the image starts with the report itself.
  context.fillStyle = colors.lgRed;
  context.fillRect(pageMargin, topSafeMargin + 6, 7, 65);
  text(
    "원성점 지점 마감보고",
    pageMargin + 23,
    topSafeMargin,
    680,
    53,
    {
      size: 40,
      minSize: 32,
      weight: 900,
      align: "left",
      padding: 0,
    }
  );
  text(
    getDateTitle(payload.report_date),
    pageMargin + 23,
    topSafeMargin + 54,
    570,
    34,
    {
      size: 23,
      weight: 700,
      color: colors.muted,
      align: "left",
      padding: 0,
    }
  );
  text(
    "단위 : KK, 건, %",
    logicalWidth - pageMargin - 230,
    topSafeMargin + 60,
    230,
    29,
    {
      size: 20,
      weight: 700,
      color: colors.muted,
      align: "right",
      padding: 0,
    }
  );

  let cursorY = topSafeMargin + titleHeight;

  managerBlocks.forEach((block, blockIndex) => {
    if (blockLabelHeight > 0) {
      const start = blockIndex * MANAGERS_PER_BLOCK + 1;
      const finish = Math.min(start + block.length - 1, managers.length);
      text(
        `매니저 ${start}~${finish} / 전체 ${managers.length}명`,
        pageMargin,
        cursorY,
        tableWidth,
        32,
        {
          size: 23,
          weight: 900,
          color: colors.lgRed,
          align: "left",
          padding: 0,
        }
      );
      text(
        "합계금액은 블록별 합산이 아닌 지점 전체 실적입니다.",
        pageMargin,
        cursorY + 32,
        tableWidth,
        24,
        {
          size: 18,
          weight: 700,
          color: colors.muted,
          align: "left",
          padding: 0,
        }
      );
      cursorY += blockLabelHeight;
    }

    const managerWidth =
      block.length > 0
        ? (tableWidth - itemWidth - periodWidth - totalWidth) / block.length
        : 0;
    const periodX = pageMargin + itemWidth;
    const managerStartX = periodX + periodWidth;
    const totalX =
      managerStartX + managerWidth * block.length;

    sections.forEach((section) => {
      // Category headers/rows come directly from the configured sections.
      rect(
        pageMargin,
        cursorY,
        tableWidth,
        sectionTitleHeight,
        colors.header,
        colors.header,
        1
      );
      text(
        section.section.replace(/\n/g, " "),
        pageMargin + 16,
        cursorY,
        tableWidth - 32,
        sectionTitleHeight,
        {
          size: 29,
          minSize: 21,
          weight: 900,
          color: colors.headerText,
          align: "left",
          padding: 0,
        }
      );
      cursorY += sectionTitleHeight;

      rect(pageMargin, cursorY, itemWidth + periodWidth, headerHeight, colors.header, colors.strongBorder);
      text("구분", pageMargin, cursorY, itemWidth + periodWidth, headerHeight, {
        size: 24,
        weight: 900,
        color: colors.headerText,
      });

      block.forEach((manager, index) => {
        const x = managerStartX + index * managerWidth;
        rect(x, cursorY, managerWidth, headerHeight, colors.header, colors.strongBorder);
        text(manager.manager_name, x, cursorY, managerWidth, headerHeight, {
          size: 27,
          minSize: 17,
          weight: 900,
          color: colors.headerText,
          padding: 6,
        });
      });

      rect(totalX, cursorY, totalWidth, headerHeight, colors.totalHeader, colors.strongBorder);
      text("합계금액", totalX, cursorY, totalWidth, headerHeight, {
        size: 26,
        weight: 900,
        color: colors.headerText,
        padding: 6,
      });
      cursorY += headerHeight;

      section.rows.forEach((row) => {
        const rowFill =
          row.emphasizeKind === "rate"
            ? colors.rateRow
            : row.emphasize
              ? colors.totalRow
              : colors.body;

        rect(pageMargin, cursorY, itemWidth, rowHeight, rowFill);

        if (showVatCaption(row, section)) {
          text(row.label, pageMargin + 10, cursorY + 19, itemWidth - 20, 36, {
            size: 26,
            minSize: 19,
            weight: row.emphasize ? 900 : 750,
            align: "left",
            padding: 0,
          });
          text("(VAT별도)", pageMargin + 10, cursorY + 55, itemWidth - 20, 27, {
            size: 18,
            weight: 600,
            color: colors.muted,
            align: "left",
            padding: 0,
          });
        } else {
          text(row.label, pageMargin + 10, cursorY, itemWidth - 20, rowHeight, {
            size: 26,
            minSize: 19,
            weight: row.emphasize ? 900 : 750,
            align: "left",
            padding: 0,
          });
        }

        // The period labels remain visible even if every value is blank.
        rect(periodX, cursorY, periodWidth, rowHeight, rowFill);
        text("당일", periodX, cursorY, periodWidth, rowHeight / 2, {
          size: 23, minSize: 20, weight: 800, color: colors.text, padding: 4,
        });
        text("누적", periodX, cursorY + rowHeight / 2, periodWidth, rowHeight / 2, {
          size: 23, minSize: 20, weight: 800, color: colors.muted, padding: 4,
        });

        block.forEach((manager, index) => {
          const x = managerStartX + index * managerWidth;
          drawValuePair(
            getDisplayPair(manager, row, section),
            row,
            x,
            cursorY,
            managerWidth,
            false
          );
        });

        // Always use the original, independent store-wide total.
        // Never sum visible managers (other employees can be included).
        drawValuePair(
          getDisplayPair(payload.totals, row, section),
          row,
          totalX,
          cursorY,
          totalWidth,
          true
        );

        // Split daily and monthly across the entire data area, but do
        // not bisect the item name, which deliberately spans both lines.
        drawHorizontalRule(
          cursorY + rowHeight / 2,
          periodX,
          tableWidth - itemWidth,
          "#C9D0D7",
          1.25
        );

        // A separate stronger rule makes the next item unmistakable.
        drawHorizontalRule(
          cursorY + rowHeight,
          pageMargin,
          tableWidth,
          colors.strongBorder,
          2
        );

        if (row.dividerBefore || row.emphasize) {
          drawHorizontalRule(
            cursorY,
            pageMargin,
            tableWidth,
            colors.strongBorder,
            3
          );
        }
        cursorY += rowHeight;
      });

      context.strokeStyle = colors.strongBorder;
      context.lineWidth = 1.5;
      context.strokeRect(
        pageMargin,
        cursorY - headerHeight - section.rows.length * rowHeight,
        tableWidth,
        headerHeight + section.rows.length * rowHeight
      );
      cursorY += sectionGap;
    });
  });

  return canvas;
}

export default function ClosingReportCard({
  reportDate,
  isClosed,
  refreshKey = 0,
}: Props) {
  const supabase = useMemo(
    () => createClient(),
    []
  );

  const [payload, setPayload] =
    useState<ClosingReportPayload | null>(
      null
    );
  const [reportSections, setReportSections] =
    useState<ReportSection[]>(REPORT_SECTIONS);
  const [previewUrl, setPreviewUrl] =
    useState<string | null>(null);
  const [loading, setLoading] =
    useState(false);
  const [downloading, setDownloading] =
    useState(false);
  const [errorMessage, setErrorMessage] =
    useState<string | null>(null);


  const loadPayload =
    useCallback(
      async () => {
        if (!isClosed) {
          setPayload(null);
          setPreviewUrl(null);
          setErrorMessage(null);
          setLoading(false);
          return;
        }

        setLoading(true);
        setErrorMessage(null);

        try {
          const result =
            await supabase.rpc(
              "get_closing_report_payload",
              {
                p_report_date:
                  reportDate,
              }
            );

          if (result.error) {
            throw result.error;
          }

          const nextPayload =
            result.data as ClosingReportPayload;

          if (
            !nextPayload ||
            nextPayload.closing
              ?.is_closed !== true
          ) {
            throw new Error(
              "마감이 완료된 날짜만 보고카드를 생성할 수 있습니다."
            );
          }

          const configured = await configureClosingCard(
            supabase,
            nextPayload,
            REPORT_SECTIONS
          );
          setReportSections(configured.sections);
          setPayload(configured.payload);
        }
        catch (error) {
          setPayload(null);
          setPreviewUrl(null);
          setErrorMessage(
            error instanceof Error
              ? error.message
              : "마감보고 데이터를 불러오지 못했습니다."
          );
        }
        finally {
          setLoading(false);
        }
      },
      [
        isClosed,
        reportDate,
        supabase,
      ]
    );


  useEffect(() => {
    const timer =
      window.setTimeout(
        () => {
          void loadPayload();
        },
        0
      );

    return () => {
      window.clearTimeout(
        timer
      );
    };
  }, [
    loadPayload,
    refreshKey,
  ]);


  useEffect(() => {
    if (!payload) {
      return;
    }

    const timer =
      window.setTimeout(
        () => {
          try {
            const canvas =
              drawReportCanvas(
                payload,
                reportSections
              );

            setPreviewUrl(
              canvas.toDataURL(
                "image/png"
              )
            );
          }
          catch (error) {
            setPreviewUrl(null);
            setErrorMessage(
              error instanceof Error
                ? error.message
                : "마감보고 이미지를 생성하지 못했습니다."
            );
          }
        },
        0
      );

    return () => {
      window.clearTimeout(
        timer
      );
    };
  }, [payload, reportSections]);


  const downloadPng =
    useCallback(
      async () => {
        if (
          !payload ||
          downloading
        ) {
          return;
        }

        setDownloading(true);
        setErrorMessage(null);

        try {
          const canvas =
            drawReportCanvas(
              payload,
              reportSections
            );

          const blob =
            await new Promise<Blob | null>(
              (resolve) => {
                canvas.toBlob(
                  resolve,
                  "image/png"
                );
              }
            );

          if (!blob) {
            throw new Error(
              "PNG 파일을 생성하지 못했습니다."
            );
          }

          const objectUrl =
            URL.createObjectURL(
              blob
            );

          const anchor =
            document.createElement(
              "a"
            );

          anchor.href =
            objectUrl;
          anchor.download =
            `원성점_마감보고_${payload.report_date}.png`;

          document.body.appendChild(
            anchor
          );
          anchor.click();
          anchor.remove();

          window.setTimeout(
            () => {
              URL.revokeObjectURL(
                objectUrl
              );
            },
            1500
          );
        }
        catch (error) {
          setErrorMessage(
            error instanceof Error
              ? error.message
              : "PNG 다운로드 중 오류가 발생했습니다."
          );
        }
        finally {
          setDownloading(false);
        }
      },
      [
        downloading,
        payload,
        reportSections,
      ]
    );


  return (
    <section className="overflow-hidden rounded-[22px] border border-[#E5E7EA] bg-white">
      <div className="border-b border-[#ECEEF1] px-5 py-5 sm:px-6">
        <div className="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
          <div>
            <div className="flex items-center gap-2 text-[#A50034]">
              <ImageIcon size={17} />
              <span className="text-[11px] font-black tracking-[0.08em]">
                CLOSING REPORT CARD
              </span>
            </div>

            <h3 className="mt-2 text-[20px] font-black tracking-[-0.03em] text-[#292C31]">
              지점 마감보고 카드
            </h3>

            <p className="mt-1 text-[12px] leading-5 text-[#858A92]">
              카카오톡 공유용 세로형 한 장으로 생성합니다. 당일·누적을 함께 표시하며, 매니저 6명 초과 시 자동 분할합니다.
            </p>
          </div>

          <button
            type="button"
            onClick={() =>
              void downloadPng()
            }
            disabled={
              !isClosed ||
              !payload ||
              !previewUrl ||
              loading ||
              downloading
            }
            className="inline-flex h-[42px] shrink-0 items-center justify-center gap-2 rounded-[12px] bg-[#A50034] px-4 text-[11px] font-black text-white transition hover:bg-[#8E002D] disabled:cursor-not-allowed disabled:bg-[#D8DADD] disabled:text-[#92969D]"
          >
            {downloading ? (
              <LoaderCircle
                size={15}
                className="animate-spin"
              />
            ) : (
              <Download size={15} />
            )}
            마감보고 PNG 다운로드
          </button>
        </div>
      </div>

      {!isClosed ? (
        <div className="flex min-h-[180px] items-center justify-center bg-[#FAFAFB] px-5 py-10">
          <div className="text-center">
            <div className="mx-auto flex h-10 w-10 items-center justify-center rounded-full bg-[#F0F1F3] text-[#7F848C]">
              <LockKeyhole size={17} />
            </div>
            <p className="mt-3 text-[12px] font-black text-[#5F646C]">
              마감 완료 후 보고카드가 생성됩니다.
            </p>
            <p className="mt-1 text-[11px] leading-5 text-[#969AA2]">
              수정중인 날짜는 재마감 후 PNG를 다운로드할 수 있습니다.
            </p>
          </div>
        </div>
      ) : loading ? (
        <div className="flex min-h-[220px] items-center justify-center bg-[#FAFAFB]">
          <span className="inline-flex items-center gap-2 text-[12px] font-black text-[#858A92]">
            <LoaderCircle
              size={16}
              className="animate-spin"
            />
            마감보고 카드 생성 중
          </span>
        </div>
      ) : errorMessage ? (
        <div className="px-5 py-6 sm:px-6">
          <div className="rounded-[14px] border border-[#F0CDD3] bg-[#FFF5F6] px-4 py-3 text-[11px] font-bold leading-5 text-[#A50034]">
            {errorMessage}
          </div>
        </div>
      ) : previewUrl ? (
        <div className="bg-[#F3F4F6] p-3 sm:p-5">
          <div className="overflow-x-auto rounded-[12px] border border-[#DDE0E4] bg-white shadow-sm">
            <img
              src={previewUrl}
              alt={`${reportDate} 원성점 지점 마감보고`}
              className="mx-auto block h-auto w-full max-w-[560px]"
            />
          </div>

          <p className="mt-3 text-center text-[10px] font-bold text-[#969AA2] sm:text-left">
            매니저 1명당 1열에 당일·누적을 함께 표시합니다. PNG는 고해상도로 저장되며, 카카오톡에서는 원본 화질로 전송해 주세요.
          </p>
        </div>
      ) : null}
    </section>
  );
}
