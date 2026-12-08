import { Panel, QueryBody } from "@/components/charts/Panel";
import { BatchTimeseries } from "@/components/charts/BatchTimeseries";
import { BarList } from "@/components/charts/BarList";
import { Heatmap } from "@/components/charts/Heatmap";
import { Histogram } from "@/components/charts/Histogram";
import { PhaseBar } from "@/components/charts/PhaseBar";
import { Kpi } from "@/components/ui/Kpi";
import { Sheet } from "@/components/ui/Sheet";
import { Failures } from "@/components/ui/Failures";
import { ScopedLink } from "@/components/scope/ScopedLink";
import { useGlassBatch } from "@/lib/glassQuery";
import { useScope } from "@/lib/scope";
import { useScopedNavigate } from "@/lib/scopeHref";
import { exactTerm, rangeParam, term, useExploreHref } from "@/lib/explore";
import { tableToBars } from "@/lib/bars";
import { formatCount, formatMs, formatPercent, num, optionalNum, shortSha } from "@/lib/format";
import { CALL_PHASE_COMPUTES, CALL_PHASE_SLOTS, callPhaseParts, formatSpeed, relabelCallPhases, shortModel } from "@/lib/modelCalls";
import type { HeatmapResult, HistogramResult, TableResult } from "@/types";

const SOURCE = "model_calls" as const;

/** How many other calls the machine was already answering, in words. */
const company = (inFlight: number) => (inFlight === 0 ? "alone" : inFlight === 1 ? "with 1 other" : `with ${inFlight} others`);

/**
 * One model, beside the list: every call's speed as a density (the second
 * mode a median hides), where its time goes, and what its speed depends on
 * — what else the machine was doing, which build and settings ran it, which
 * door the call came by.
 */
export function ModelSheet({ model, base, slot, markersFor, onClose }: { model: string; base: string; slot: number; markersFor: string | null; onClose: () => void }) {
  const scope = useScope();
  const explore = useExploreHref();
  const navigate = useScopedNavigate();
  const filter = `${base} ${exactTerm("model", model)}`;
  const wrote = `${filter} tokens_out:>0`;
  const glass = useGlassBatch(
    {
      summary: { source: SOURCE, shape: "table", filter, compute: ["count", "error_rate", "p50(tokens_per_s)", "p50(prompt_per_s)", "p50(duration)", "p95(duration)", "avg(tokens_out)", "avg(input_total)", "ratio(cache_read, input_total)", "avg(duration)", ...CALL_PHASE_COMPUTES] },
      firstToken: { source: SOURCE, shape: "table", filter: `${filter} stream:true`, compute: ["p50(ttft)", "p95(ttft)", "p95(itl_p95)"] },
      speeds: { source: SOURCE, shape: "heatmap", filter: wrote, field: "tokens_per_s" },
      durations: { source: SOURCE, shape: "histogram", filter, field: "duration" },
      phases: { source: SOURCE, shape: "timeseries", filter, compute: CALL_PHASE_COMPUTES },
      shared: { source: SOURCE, shape: "table", filter: `${wrote} concurrent:*`, group_by: ["concurrent"], compute: ["p50(tokens_per_s)", "count"], order: "concurrent", limit: 6 },
      builds: { source: SOURCE, shape: "table", filter: wrote, group_by: ["release", "@fingerprint"], compute: ["count", "p50(tokens_per_s)", "p50(prompt_per_s)"], limit: 8 },
      routes: { source: SOURCE, shape: "table", filter, group_by: ["route"], compute: ["count", "p95(duration)"], limit: 6 },
    },
    { live: scope.live },
  );
  const { batch, answer, failures } = glass;
  const summary = answer<TableResult>("summary")?.rows[0];
  const firstToken = answer<TableResult>("firstToken")?.rows[0];
  const speeds = answer<HeatmapResult>("speeds");
  const durations = answer<HistogramResult>("durations");
  const errorRate = num(summary?.error_rate);
  const list = (extra = "", order: Record<string, string> = {}) => explore({ source: SOURCE, shape: "list", filter: `${filter} ${extra}`.trim() }, order);

  return (
    <Sheet open onClose={onClose} title={shortModel(model)} description={model} size="lg">
      <div className="space-y-4">
        <Failures messages={failures} />
        <div className="flex flex-wrap items-center gap-3 text-xs">
          <span className="inline-block h-2 w-2 rounded-full" style={{ background: `var(--color-series-${slot})` }} aria-hidden />
          <ScopedLink to={list()} className="text-primary hover:underline">
            Its calls
          </ScopedLink>
          <ScopedLink to={list("", { order: "-duration" })} className="text-primary hover:underline">
            Slowest first
          </ScopedLink>
          <ScopedLink to={list("status:error")} className="text-primary hover:underline">
            Failed
          </ScopedLink>
        </div>
        <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
          <Kpi label="Calls" value={formatCount(num(summary?.count))} hint={`${formatCount(Math.round(num(summary?.["avg(input_total)"])))} in · ${formatCount(Math.round(num(summary?.["avg(tokens_out)"])))} out`} />
          <Kpi label="Writes at" value={formatSpeed(optionalNum(summary?.["p50(tokens_per_s)"]))} hint={`reads at ${formatSpeed(optionalNum(summary?.["p50(prompt_per_s)"]))}`} />
          <Kpi label="First token" value={formatMs(optionalNum(firstToken?.["p50(ttft)"]))} hint={`p95 ${formatMs(optionalNum(firstToken?.["p95(ttft)"]))}`} />
          <Kpi label="Error rate" value={formatPercent(errorRate)} hint={`call p95 ${formatMs(num(summary?.["p95(duration)"]))}`} tone={errorRate > 0.05 ? "negative" : undefined} />
        </div>
        <Panel title="Where a call goes" subtitle="mean per call, by the server's own account">
          <QueryBody query={batch} height={52}>{() => <PhaseBar parts={callPhaseParts(summary)} format={formatMs} />}</QueryBody>
        </Panel>
        <Panel title="Writing speed, every call" subtitle="output tokens per second — a cell opens its calls">
          <QueryBody query={batch} height={160} isEmpty={() => !speeds || speeds.cells.length === 0}>
            {() =>
              speeds ? (
                <Heatmap
                  result={speeds}
                  height={160}
                  onCell={(from, to, low, high) => navigate(explore({ source: SOURCE, shape: "list", filter: `${wrote} tokens_per_s:${low.toFixed(2)}..${high.toFixed(2)}` }, rangeParam(from, to)))}
                />
              ) : null
            }
          </QueryBody>
        </Panel>
        <Panel title="Time by step" subtitle="mean per call, stacked">
          <BatchTimeseries batch={glass} answer="phases" select={relabelCallPhases} slots={CALL_PHASE_SLOTS} markersFor={markersFor} height={130} stacked />
        </Panel>
        <Panel title="How long a call takes" subtitle="every call, log scale">
          <QueryBody query={batch} height={110} isEmpty={() => !durations || durations.counts.every((count) => count === 0)}>
            {() => (durations ? <Histogram result={durations} height={110} onBucket={(low, high) => navigate(list(`duration:${low.toFixed(1)}..${high.toFixed(1)}`))} /> : null)}
          </QueryBody>
        </Panel>
        <div className="grid gap-3 sm:grid-cols-2">
          <Panel title="Sharing the machine" subtitle="writing speed by what else was in flight">
            <QueryBody query={batch} height={90}>
              {() => (
                <BarList
                  rows={tableToBars(answer<TableResult>("shared"), {
                    key: (row) => String(row.concurrent),
                    measure: "p50(tokens_per_s)",
                    format: formatSpeed,
                    label: (row) => company(num(row.concurrent)),
                    color: () => `var(--color-series-${slot})`,
                    secondary: (row) => `${formatCount(num(row.count))}×`,
                    href: (row) => list(`tokens_out:>0 concurrent:${num(row.concurrent)}`),
                  })}
                  emptyLabel="The server does not say what else it was answering"
                />
              )}
            </QueryBody>
          </Panel>
          <Panel title="By door" subtitle="how the call came · its p95">
            <QueryBody query={batch} height={90}>
              {() => (
                <BarList
                  rows={tableToBars(answer<TableResult>("routes"), {
                    key: (row) => String(row.route),
                    measure: "count",
                    format: formatCount,
                    label: (row) => (row.route === null ? "not said" : String(row.route)),
                    secondary: (row) => formatMs(num(row["p95(duration)"])),
                    href: (row) => list(term("route", row.route as string | null)),
                  })}
                />
              )}
            </QueryBody>
          </Panel>
        </div>
        <Panel title="By build and settings" subtitle="writing speed under each release of the server and each way the model was loaded">
          <QueryBody query={batch} height={90}>
            {() => (
              <BarList
                rows={tableToBars(answer<TableResult>("builds"), {
                  key: (row) => `${row.release}|${row["@fingerprint"]}`,
                  measure: "p50(tokens_per_s)",
                  format: formatSpeed,
                  display: (row) => `${formatSpeed(num(row["p50(tokens_per_s)"]))} · reads ${formatSpeed(optionalNum(row["p50(prompt_per_s)"]))}`,
                  label: (row) => [row.release ? shortSha(String(row.release)) : "no release", row["@fingerprint"] ? `settings ${row["@fingerprint"]}` : null].filter(Boolean).join(" · "),
                  color: () => `var(--color-series-${slot})`,
                  secondary: (row) => `${formatCount(num(row.count))}×`,
                  href: (row) => list(`tokens_out:>0 ${term("release", row.release as string | null)} ${row["@fingerprint"] ? exactTerm("@fingerprint", String(row["@fingerprint"])) : ""}`.trim()),
                })}
                emptyLabel="No call of this model wrote anything in this range"
              />
            )}
          </QueryBody>
        </Panel>
      </div>
    </Sheet>
  );
}
