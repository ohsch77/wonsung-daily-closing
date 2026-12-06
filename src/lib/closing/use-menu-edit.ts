"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { createClient } from "@/lib/supabase/client";

function getKoreanToday() {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "Asia/Seoul",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date());
  const part = (type: string) => parts.find((item) => item.type === type)?.value ?? "";
  return `${part("year")}-${part("month")}-${part("day")}`;
}

type StatusSnapshot = {
  date: string;
  status: string | null;
  error: string | null;
};

/** A reopened closing stays read-only until the user explicitly enables this menu.
 * The database continues to enforce all existing write validations. */
export function useClosingMenuEdit(reportDate: string) {
  const supabase = useMemo(() => createClient(), []);
  const [snapshot, setSnapshot] = useState<StatusSnapshot | null>(null);
  const [enabledDate, setEnabledDate] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    const resetTimer = window.setTimeout(() => setEnabledDate(null), 0);
    const timer = window.setTimeout(async () => {
      const { data, error } = await supabase.rpc("get_daily_closing_state", {
        p_closing_date: reportDate,
      });
      if (cancelled) return;
      setSnapshot({
        date: reportDate,
        status: error ? "closed" : (data as { status?: string | null } | null)?.status ?? null,
        error: error ? "마감 상태를 확인할 수 없어 편집을 제한합니다. 새로고침 후 다시 시도해주세요." : null,
      });
    }, 0);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
      window.clearTimeout(resetTimer);
    };
  }, [reportDate, supabase]);

  const isPastDate = reportDate < getKoreanToday();

  // A status response for a previous date is never sufficient to edit a new date.
  const loaded = snapshot?.date === reportDate;
  const closingStatus = loaded ? snapshot.status : null;
  const error = loaded ? snapshot.error : null;
  const isReopened = loaded && closingStatus === "editing";
  const enabled = enabledDate === reportDate;
  const requiresMenuEdit = isPastDate;
  const isClosed = loaded && closingStatus === "closed";
  const allowWrite = loaded && !error && !isClosed && (!requiresMenuEdit || enabled);
  const startEditing = useCallback(() => {
    if (!loaded || error || isClosed || !isPastDate) return;
    setEnabledDate(reportDate);
  }, [error, isClosed, isPastDate, loaded, reportDate]);
  const endEditing = useCallback(() => setEnabledDate(null), []);

  return { loaded, isReopened, isPastDate, isClosed, requiresMenuEdit, allowWrite, enabled, error, startEditing, endEditing };
}
