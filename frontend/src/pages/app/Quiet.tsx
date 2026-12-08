import { useQuery } from "@tanstack/react-query";
import { useSearchParams } from "react-router-dom";
import { ArrowRight, Unplug } from "lucide-react";
import { api } from "@/api/client";
import { Sheet } from "@/components/ui/Sheet";
import { useApps } from "@/hooks/useApps";
import { cn } from "@/lib/cn";
import { roundRange } from "@/lib/glassQuery";
import { keys } from "@/lib/queryKeys";
import { useScope } from "@/lib/scope";
import { FindingDetail } from "@/pages/Triage";
import type { App, TriageFinding, TriageReport, TriageSeverity } from "@/types";

const FRAMES: Record<TriageSeverity, string> = {
  critical: "border-negative/40 bg-negative/10",
  warning: "border-warning/40 bg-warning/10",
  notice: "border-border bg-surface",
};
const ICONS: Record<TriageSeverity, string> = { critical: "text-negative", warning: "text-warning", notice: "text-muted" };

/**
 * What an app's page is missing, said at the top of it: the app stopped
 * reporting, went quiet and came back within the range, or its agents are
 * shedding. Each is a Triage finding of the reporting kind — asked for on
 * its own, so the page does not wait for the other detectors — and opens
 * beside the page (`?finding=`) with how it ended, what fog saw and what
 * else happened then.
 */
export function QuietNotice({ app }: { app: App }) {
  const scope = useScope();
  const apps = useApps();
  const [params, setParams] = useSearchParams();
  const { from, to } = roundRange(scope.range);
  const report = useQuery({
    // Whether it reports is part of the question: the answer changes the moment that does.
    queryKey: [...keys.triage.list(from, to, app.slug, "reporting"), app.reporting],
    queryFn: ({ signal }) => api.get<TriageReport>(`/triage?from=${from}&to=${to}&app=${encodeURIComponent(app.slug)}&kind=reporting`, { signal }),
    refetchInterval: scope.live ? 60_000 : false,
    placeholderData: (previous) => previous,
  });
  const findings = report.data?.findings ?? [];
  const openId = params.get("finding");
  const open = (id: string | null) =>
    setParams(
      (previous) => {
        const next = new URLSearchParams(previous);
        if (id) next.set("finding", id);
        else next.delete("finding");
        return next;
      },
      { replace: true },
    );
  const opened = findings.find((finding) => finding.id === openId);

  return (
    <>
      {findings.length > 0 ? (
        <ul className="mb-4 space-y-2" aria-label="What this page is missing">
          {findings.map((finding) => (
            <li key={finding.id}>
              <Notice finding={finding} onOpen={() => open(finding.id)} />
            </li>
          ))}
        </ul>
      ) : null}
      {openId ? (
        <Sheet open onClose={() => open(null)} title={opened?.title ?? "Finding"} size="lg">
          <FindingDetail id={openId} from={from} to={to} finding={opened} apps={apps.data} onAnswered={() => open(null)} bare />
        </Sheet>
      ) : null}
    </>
  );
}

function Notice({ finding, onOpen }: { finding: TriageFinding; onOpen: () => void }) {
  return (
    <button
      type="button"
      onClick={onOpen}
      className={cn("flex w-full items-start gap-3 rounded-[var(--radius-card)] border px-3 py-2.5 text-left hover:border-primary/40", FRAMES[finding.severity])}
    >
      <Unplug className={cn("mt-0.5 h-4 w-4 shrink-0", ICONS[finding.severity])} aria-hidden />
      <span className="min-w-0 flex-1">
        <span className="block break-words text-sm font-medium text-foreground">{finding.title}</span>
        <span className="mt-0.5 block break-words text-xs text-muted">{finding.summary}</span>
      </span>
      <span className="flex shrink-0 items-center gap-1 self-center text-xs text-primary">
        What happened <ArrowRight className="h-3.5 w-3.5" aria-hidden />
      </span>
    </button>
  );
}
