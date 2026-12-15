"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { CalendarDays, ChevronLeft, ChevronRight, LoaderCircle, WalletCards, AlertCircle } from "lucide-react";
import { createClient } from "@/lib/supabase/client";
import type { CashExpenseCategory } from "@/components/cash-ledger/CashLedgerWorkspace";

type Props = {
  today: string;
  categories: CashExpenseCategory[];
  onOpenDay: (date: string) => void;
};

type MonthlySummary = {
  opening: number | null;
  closing: number | null;
  lastConfirmedDate: string | null;
  archived: boolean;
};

type DailyBalanceRow = {
  business_date: string;
  opening_balance: number | null;
  confirmed_closing_balance: number | null;
  status: string;
};

function adjacentMonth(month: string, step: number): string {
  const [year, mon] = month.split("-").map(Number);
  const moved = new Date(year, mon - 1 + step, 1);
  return `${moved.getFullYear()}-${String(moved.getMonth() + 1).padStart(2, "0")}`;
}

function formatWon(value: number | null): string {
  return value === null ? "-" : `${value.toLocaleString("ko-KR")}원`;
}

export default function CashLedgerMonthlyHistory({ today }: Props) {
  const supabase = useMemo(() => createClient(), []);
  const [selectedMonth, setSelectedMonth] = useState(today.slice(0, 7));
  const [summary, setSummary] = useState<MonthlySummary | null>(null);
  const [loading, setLoading] = useState(true);
  const [errorMessage, setErrorMessage] = useState("");
  const maxMonth = today.slice(0, 7);
  const monthStart = `${selectedMonth}-01`;
  const monthEnd = `${adjacentMonth(selectedMonth, 1)}-01`;
  const monthLabel = `${selectedMonth.slice(0, 4)}년 ${selectedMonth.slice(5, 7)}월`;

  const loadMonth = useCallback(async () => {
    setLoading(true);
    setErrorMessage("");
    try {
      const { data: archived, error: archiveError } = await supabase
        .from("sales_cash_monthly_balances")
        .select("opening_balance,closing_balance,last_confirmed_date")
        .eq("month_start", monthStart)
        .maybeSingle();
      if (archiveError) throw archiveError;

      if (archived) {
        setSummary({
          opening: Number(archived.opening_balance),
          closing: Number(archived.closing_balance),
          lastConfirmedDate: archived.last_confirmed_date ?? null,
          archived: true,
        });
        return;
      }

      // 정리 이전/당월에는 상세 거래를 읽지 않고 일별 잔액만 조회한다.
      const { data, error } = await supabase
        .from("sales_cash_daily")
        .select("business_date,opening_balance,confirmed_closing_balance,status")
        .gte("business_date", monthStart)
        .lt("business_date", monthEnd)
        .lte("business_date", today)
        .order("business_date", { ascending: true });
      if (error) throw error;

      const rows = (data ?? []) as DailyBalanceRow[];
      const lastConfirmed = [...rows].reverse().find(
        (row) => row.status === "confirmed" && row.confirmed_closing_balance !== null
      );

      setSummary({
        opening: rows.length ? Number(rows[0].opening_balance ?? 0) : null,
        closing: lastConfirmed ? Number(lastConfirmed.confirmed_closing_balance) : null,
        lastConfirmedDate: lastConfirmed?.business_date ?? null,
        archived: false,
      });
    } catch (error) {
      console.error("판매시재 월별 이월금액 조회 오류:", error);
      setSummary(null);
      setErrorMessage(error instanceof Error ? error.message : "월별 이월금액을 조회하지 못했습니다.");
    } finally {
      setLoading(false);
    }
  }, [monthStart, monthEnd, supabase, today]);

  useEffect(() => {
    const timer = window.setTimeout(() => void loadMonth(), 0);
    return () => window.clearTimeout(timer);
  }, [loadMonth]);

  const allowNext = selectedMonth < maxMonth;

  return (
    <div className="space-y-5">
      <section className="rounded-[22px] border border-[#E5E7EA] bg-white p-5 shadow-sm sm:p-6">
        <div className="flex flex-col gap-5 xl:flex-row xl:items-end xl:justify-between">
          <div>
            <p className="text-[11px] font-bold tracking-[0.12em] text-[#A50034]">
              CASH LEDGER HISTORY
            </p>
            <h1 className="mt-2 text-[26px] font-black tracking-[-0.03em] text-[#25282D]">
              판매시재 월별 내역
            </h1>
            <p className="mt-3 max-w-3xl text-[13px] leading-6 text-[#777C84]">
              월별 이월금액만 표시합니다. 이전 월 상세자료는 다음 달 첫 정상 시재확정 이후 정리되며,
              월초 이월금액과 월말 기준 확정 잔액만 보존됩니다.
            </p>
          </div>
          <div className="flex items-end gap-2">
            <button
              type="button"
              aria-label="이전 월"
              onClick={() => setSelectedMonth((month) => adjacentMonth(month, -1))}
              className="flex h-[44px] w-[44px] items-center justify-center rounded-[12px] border border-[#D9DCE1] bg-white text-[#686D75] hover:bg-[#F7F8F9]"
            >
              <ChevronLeft size={18} />
            </button>
            <label className="flex flex-col gap-1.5">
              <span className="flex items-center gap-1.5 text-[11px] font-bold text-[#777C84]">
                <CalendarDays size={14} /> 조회 월
              </span>
              <input
                type="month"
                value={selectedMonth}
                max={maxMonth}
                onChange={(event) => {
                  const value = event.target.value;
                  if (/^\d{4}-\d{2}$/.test(value) && value <= maxMonth) {
                    setSelectedMonth(value);
                  }
                }}
                className="h-[44px] w-[180px] rounded-[12px] border border-[#D9DCE1] bg-white px-3 text-[13px] font-black text-[#34383E] outline-none focus:border-[#A50034]"
              />
            </label>
            <button
              type="button"
              aria-label="다음 월"
              disabled={!allowNext}
              onClick={() => setSelectedMonth((month) => adjacentMonth(month, 1))}
              className="flex h-[44px] w-[44px] items-center justify-center rounded-[12px] border border-[#D9DCE1] bg-white text-[#686D75] hover:bg-[#F7F8F9] disabled:cursor-not-allowed disabled:opacity-40"
            >
              <ChevronRight size={18} />
            </button>
          </div>
        </div>
      </section>

      {loading ? (
        <section className="flex min-h-[170px] items-center justify-center gap-2 rounded-[22px] border border-[#E5E7EA] bg-white text-[13px] font-bold text-[#777C84]">
          <LoaderCircle className="animate-spin" size={18} /> 월별 이월금액 조회 중
        </section>
      ) : errorMessage ? (
        <section className="flex items-start gap-2 rounded-[22px] border border-[#F0CDD3] bg-[#FFF5F6] p-5 text-[12px] font-bold text-[#A50034]">
          <AlertCircle size={18} /> {errorMessage}
        </section>
      ) : (
        <section className="rounded-[22px] border border-[#E5E7EA] bg-white p-5 shadow-sm sm:p-6">
          <div className="flex items-center justify-between gap-3">
            <div className="flex items-center gap-2">
              <WalletCards size={18} className="text-[#A50034]" />
              <h2 className="text-[17px] font-black text-[#25282D]">{monthLabel} 이월금액</h2>
            </div>
            <span className="text-[11px] font-bold text-[#777C84]">
              {summary?.archived ? "월별 정리 완료" : "현재 보관 중인 시재"}
            </span>
          </div>
          <div className="mt-5 grid gap-3 md:grid-cols-2">
            <div className="rounded-[16px] border border-[#E5E7EA] bg-[#F8F9FA] p-5">
              <p className="text-[12px] font-bold text-[#777C84]">월초 이월금액</p>
              <p className="mt-3 break-all text-[25px] font-black tracking-[-0.03em] text-[#34383E]">
                {formatWon(summary?.opening ?? null)}
              </p>
            </div>
            <div className="rounded-[16px] border border-[#D6E9DC] bg-[#F5FBF7] p-5">
              <p className="text-[12px] font-bold text-[#287348]">월말 기준 확정 잔액</p>
              <p className="mt-3 break-all text-[25px] font-black tracking-[-0.03em] text-[#174F34]">
                {formatWon(summary?.closing ?? null)}
              </p>
              <p className="mt-2 text-[11px] font-bold text-[#777C84]">
                마지막 확정일: {summary?.lastConfirmedDate ?? "-"}
              </p>
            </div>
          </div>
          {!summary?.archived && selectedMonth === maxMonth && (
            <p className="mt-4 text-[11px] font-medium leading-5 text-[#777C84]">
              이번 달은 진행 중일 수 있으므로 가장 최근 확정일의 금고시재를 표시합니다.
            </p>
          )}
        </section>
      )}
    </div>
  );
}
