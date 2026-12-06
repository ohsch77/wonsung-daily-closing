import ClosingReportClient from "@/components/closing/ClosingReportClient";
import { isClosingDate } from "@/lib/closing/date-validation";

type Props = { searchParams: Promise<{ date?: string }> };
export default async function ClosingReportPage({ searchParams }: Props) {
  const { date } = await searchParams;
  return <ClosingReportClient initialDate={isClosingDate(date) ? date : undefined} />;
}
