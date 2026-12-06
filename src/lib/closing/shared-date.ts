"use client";

import { useEffect, useState } from "react";

import { isClosingDate } from "@/lib/closing/date-validation";

const STORAGE_KEY = "wonsung-closing-selected-date";
const CHANGE_EVENT = "wonsung-closing-date-changed";

export function getSharedClosingDate(): string | null {
  if (typeof window === "undefined") return null;
  try {
    const fromUrl = new URL(window.location.href).searchParams.get("date");
    if (isClosingDate(fromUrl)) return fromUrl;
    const stored = window.sessionStorage.getItem(STORAGE_KEY);
    return isClosingDate(stored) ? stored : null;
  } catch {
    return null;
  }
}

export function publishClosingDate(date: string) {
  if (!isClosingDate(date) || typeof window === "undefined") return;
  try {
    window.sessionStorage.setItem(STORAGE_KEY, date);
    const url = new URL(window.location.href);
    if (url.pathname === "/closing-report" || url.pathname === "/daily-performance" || url.pathname === "/cash-ledger") {
      url.searchParams.set("date", date);
      window.history.replaceState(window.history.state, "", url.pathname + url.search + url.hash);
    }
  } catch {
    // 브라우저 저장소가 제한되어 있어도 현재 화면은 정상적으로 동작합니다.
  }
  window.dispatchEvent(new CustomEvent(CHANGE_EVENT, { detail: date }));
}

export function dateAwareHref(href: string, date: string | null) {
  if (!date || !["/closing-report", "/daily-performance", "/system-performance", "/card-management", "/cash-ledger", "/card"].includes(href)) return href;
  return `${href}?date=${encodeURIComponent(date)}`;
}

export function useSharedClosingDate() {
  const [date, setDate] = useState<string | null>(null);
  useEffect(() => {
    const update = () => setDate(getSharedClosingDate());
    update();
    window.addEventListener(CHANGE_EVENT, update);
    window.addEventListener("popstate", update);
    return () => {
      window.removeEventListener(CHANGE_EVENT, update);
      window.removeEventListener("popstate", update);
    };
  }, []);
  return date;
}
