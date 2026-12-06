"use client";

import { PencilLine, CheckCircle2 } from "lucide-react";

type Props = {
  reportDate: string;
  isReopened: boolean;
  enabled: boolean;
  onStart: () => void;
  onEnd: () => void;
  error?: string | null;
  onBeforeEnd?: () => boolean | Promise<boolean>;
};

export default function MenuEditBar({ reportDate, isReopened, enabled, onStart, onEnd, error, onBeforeEnd }: Props) {
  if (!isReopened && !error) return null;
  return (
    <section className="flex flex-wrap items-center justify-between gap-3 rounded-[15px] border border-[#F1DFC0] bg-[#FFF9EF] px-4 py-3">
      <div>
        <p className="text-[12px] font-black text-[#87621E]">
          {reportDate} {error ? "마감 상태 확인 필요" : "전체 마감 수정 중"}
        </p>
        <p className="mt-1 text-[11px] font-medium text-[#806B43]">
          {error ?? (enabled ? "이 메뉴만 편집 중입니다. 기존 저장·적용 버튼으로 완료한 뒤 마감보고에서 재마감하세요." : "이 메뉴의 데이터는 유지됩니다. 수정이 필요할 때만 [이 메뉴 수정]을 누르세요.")}
        </p>
      </div>
      {!error && (enabled ? (
        <button type="button" className="inline-flex h-[36px] items-center gap-1.5 rounded-[10px] border border-[#D6C6A7] bg-white px-3 text-[11px] font-black text-[#87621E]"
          onClick={async () => { if (!onBeforeEnd || await onBeforeEnd()) onEnd(); }}>
          <CheckCircle2 size={14}/> 수정 종료
        </button>
      ) : (
        <button type="button" className="inline-flex h-[36px] items-center gap-1.5 rounded-[10px] bg-[#A50034] px-3 text-[11px] font-black text-white" onClick={onStart}>
          <PencilLine size={14}/> 이 메뉴 수정
        </button>
      ))}
    </section>
  );
}
