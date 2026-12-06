"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import { createClient } from "@/lib/supabase/client";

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

  // A status response for a previous date is never sufficient to edit a new date.
  const loaded = snapshot?.date === reportDate;
  const closingStatus = loaded ? snapshot.status : null;
  const error = loaded ? snapshot.error : null;
  const isReopened = loaded && closingStatus === "editing";
  const enabled = enabledDate === reportDate;
  const allowWrite = loaded && !error && closingStatus !== "closed" && (!isReopened || enabled);
  const startEditing = useCallback(() => setEnabledDate(reportDate), [reportDate]);
  const endEditing = useCallback(() => setEnabledDate(null), []);

  return { loaded, isReopened, allowWrite, enabled, error, startEditing, endEditing };
}
