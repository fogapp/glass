import { useCallback, useMemo } from "react";
import { PageBody } from "@/components/layout/PageBody";
import { Panel, QueryBody } from "@/components/charts/Panel";
import { BatchTimeseries } from "@/components/charts/BatchTimeseries";
import { BarList } from "@/components/charts/BarList";
import { Kpi } from "@/components/ui/Kpi";
import { Failures } from "@/components/ui/Failures";
import { Segmented } from "@/components/ui/Segmented";
import { EmptyState, QueryState } from "@/components/ui/PageState";
import { ScopedLink } from "@/components/scope/ScopedLink";
import { useCatalog } from "@/components/telemetry/QueryBar";
import { useApps } from "@/hooks/useApps";
import { useSearchParamState, useUrlEnum } from "@/hooks/useSearchParamState";
import { useGlassBatch, type GlassBatch } from "@/lib/glassQuery";
import { useScope, withScope } from "@/lib/scope";
import { useScopedNavigate } from "@/lib/scopeHref";
import { exactTerm, rangeParam, term, useExploreHref } from "@/lib/explore";
import { tableToBars } from "@/lib/bars";
import { rankedRows } from "@/lib/ranked";
import { formatCount, formatMs, formatPercent, formatUsd, num, optionalNum } from "@/lib/format";
import {
  anyModel,
  askedOfApps,
  CALL_PHASE_COMPUTES,
  CALL_PHASE_SLOTS,
  callPhaseParts,
  ENERGY_METRIC,
  formatEnergy,
  formatSpeed,
  MODEL_SLOTS,
  modelSlots,
  relabelCallPhases,
  seriesSlots,
  shortenModels,
  shortModel,
  stopLabel,
  TIERS,
  type Tier,
} from "@/lib/modelCalls";
import { Machine } from "@/pages/ai/Machine";
import { ModelSheet } from "@/pages/ai/ModelSheet";
import { ModelTable, type ModelRow } from "@/pages/ai/ModelTable";
import { SectionTitle } from "@/pages/ai/SectionTitle";
import type { Series, TableResult, TimeseriesResult } from "@/types";

const TIER_KEYS = TIERS.map((tier) => tier.key);
const SOURCE = "model_calls" as const;
const parseModel = (raw: string) => raw || null;

/**
 * How the models are doing: every model any app of the fleet called, told
 * by whoever ran it — how fast it writes and reads, how long the first word
 * takes, where a call's time goes, what it is asked for and by whom, what
 * fails, and the machine underneath. Evals are left out; a call one app
 * made of another is counted once, from the answerer's account.
 */
export function Ai() {
  const scope = useScope();
  const { live } = scope;
  const explore = useExploreHref();
  const navigate = useScopedNavigate();
  const apps = useApps();
  const catalog = useCatalog();
  const [tier, setTier] = useUrlEnum<Tier>("tier", TIER_KEYS, "all");
  const [open, setOpen] = useSearchParamState<string | null>("model", { parse: parseModel, fallback: null });

  // What the apps asked of each other is the askers' telling; the models are counted from the answerers'.
  const asked = askedOfApps(apps.data);
  const lens = TIERS.find((candidate) => candidate.key === tier)?.filter ?? null;
  const base = withScope(scope, "-origin:eval", lens, scope.app || !asked ? null : `-${asked}`);
  const streamed = `${base} stream:true`;
  const energyReported = (catalog.data?.metrics ?? []).some((metric) => metric.name === ENERGY_METRIC);

  const tables = useGlassBatch(
    {
      summary: { source: SOURCE, shape: "table", filter: base, compute: ["count", "errors", "error_rate", "p50(tokens_per_s)", "sum(tokens_out)", "sum(input_total)", "ratio(cache_read, input_total)", "sum(cost)", "uniq(model)"] },
      firstToken: { source: SOURCE, shape: "table", filter: streamed, compute: ["p50(ttft)", "p95(ttft)", "count"] },
      models: {
        source: SOURCE,
        shape: "table",
        filter: base,
        group_by: ["provider", "model"],
        limit: 50,
        compute: ["count", "error_rate", "p50(tokens_per_s)", "p50(prompt_per_s)", "p50(duration)", "p95(duration)", "sum(tokens_out)", "sum(input_total)", "ratio(cache_read, input_total)", "sum(cost)", "avg(duration)", ...CALL_PHASE_COMPUTES],
      },
      modelFirstToken: { source: SOURCE, shape: "table", filter: streamed, group_by: ["provider", "model"], limit: 50, compute: ["count", "p50(ttft)", "p95(ttft)"] },
      loads: { source: SOURCE, shape: "table", filter: `${base} load:>0`, group_by: ["provider", "model"], limit: 50, compute: ["count", "p50(load)"] },
      course: { source: SOURCE, shape: "timeseries", filter: base, compute: ["count", "p50(tokens_per_s)", "error_rate"] },
      firstTokenCourse: { source: SOURCE, shape: "timeseries", filter: streamed, compute: ["p50(ttft)"] },
      stops: { source: SOURCE, shape: "table", filter: `${base} status:ok`, group_by: ["stop"], compute: ["count"], limit: 8 },
      failed: { source: SOURCE, shape: "table", filter: `${base} status:error`, group_by: ["error", "model"], compute: ["count"], limit: 8 },
      callers: { source: SOURCE, shape: "table", filter: `${base} @caller:*`, group_by: ["@caller"], compute: ["count", "sum(tokens_out)"], limit: 8 },
      purposes: { source: SOURCE, shape: "table", filter: withScope(scope, "-origin:eval", asked), group_by: ["app", "purpose"], compute: ["count", "p95(duration)"], limit: 8 },
      reporters: { source: SOURCE, shape: "table", filter: base, group_by: ["app"], compute: ["count"], limit: 1 },
      evals: { source: SOURCE, shape: "table", filter: withScope(scope, "origin:eval", lens), compute: ["count"] },
    },
    { live },
  );
  const { batch, answer, failures } = tables;

  const ranked = answer<TableResult>("models")?.rows;
  const slots = useMemo(() => modelSlots((ranked ?? []).map((row) => String(row.model))), [ranked]);
  // The charts follow the busiest models, each in the colour its row wears.
  const charted = useMemo(() => [...slots.keys()].slice(0, MODEL_SLOTS), [slots]);
  const focus = charted.length > 0 ? `${base} ${anyModel(charted)}` : base;
  const byModel = { group_by: ["model"], limit: MODEL_SLOTS };
  const charts = useGlassBatch(
    {
      speed: { source: SOURCE, shape: "timeseries", filter: `${focus} tokens_out:>0`, compute: ["p50(tokens_per_s)"], ...byModel },
      firstToken: { source: SOURCE, shape: "timeseries", filter: `${focus} stream:true`, compute: ["p95(ttft)"], ...byModel },
      written: { source: SOURCE, shape: "timeseries", filter: `${focus} tokens_out:>0`, compute: ["sum(tokens_out)"], ...byModel },
      phases: { source: SOURCE, shape: "timeseries", filter: base, compute: CALL_PHASE_COMPUTES },
      queue: { source: SOURCE, shape: "timeseries", filter: `${focus} server_queue:>0`, compute: ["p95(server_queue)"], ...byModel },
      loads: { source: SOURCE, shape: "timeseries", filter: `${focus} load:>0`, compute: ["count"], ...byModel },
    },
    { live, enabled: ranked !== undefined },
  );
  const energy = useGlassBatch(
    { byModel: { source: "metrics", shape: "table", filter: scope.filter, metric: ENERGY_METRIC, compute: ["sum"], group_by: ["model"], limit: 50 } },
    { live, enabled: energyReported },
  );

  const speedCourse = charts.answer<TimeseriesResult>("speed");
  const firstTokens = answer<TableResult>("modelFirstToken")?.rows;
  const loads = answer<TableResult>("loads")?.rows;
  const joules = energy.answer<TableResult>("byModel")?.rows;
  const rows = useMemo<ModelRow[]>(() => {
    const keyOf = (row: Record<string, unknown>) => `${row.provider}|${row.model}`;
    const first = new Map((firstTokens ?? []).map((row) => [keyOf(row), row]));
    const loaded = new Map((loads ?? []).map((row) => [keyOf(row), row]));
    const used = new Map((joules ?? []).map((row) => [String(row.model), num(row.sum)]));
    const course = new Map((speedCourse?.series ?? []).map((series) => [String(series.group.model), series.values]));
    return rankedRows(ranked, "count", (row) => {
      const key = keyOf(row);
      const model = String(row.model);
      const out = num(row["sum(tokens_out)"]);
      const spent = used.get(model);
      return {
        key,
        provider: String(row.provider),
        model,
        speed: optionalNum(row["p50(tokens_per_s)"]),
        speedOverTime: course.get(model) ?? null,
        promptSpeed: optionalNum(row["p50(prompt_per_s)"]),
        ttft50: optionalNum(first.get(key)?.["p50(ttft)"]),
        ttft95: optionalNum(first.get(key)?.["p95(ttft)"]),
        p50: num(row["p50(duration)"]),
        p95: num(row["p95(duration)"]),
        tokensIn: num(row["sum(input_total)"]),
        tokensOut: out,
        cached: num(row["sum(input_total)"]) > 0 ? optionalNum(row["ratio(cache_read, input_total)"]) : null,
        errorRate: num(row.error_rate),
        cost: num(row["sum(cost)"]),
        loads: num(loaded.get(key)?.count),
        loadMs: optionalNum(loaded.get(key)?.["p50(load)"]),
        energyPer1k: spent !== undefined && out > 0 ? (spent / out) * 1000 : null,
        phases: callPhaseParts(row),
        slot: slots.get(model) ?? MODEL_SLOTS + 1,
      };
    });
  }, [ranked, firstTokens, loads, joules, speedCourse, slots]);

  const summary = answer<TableResult>("summary")?.rows[0];
  const firstToken = answer<TableResult>("firstToken")?.rows[0];
  const course = answer<TimeseriesResult>("course");
  const evals = num(answer<TableResult>("evals")?.rows[0]?.count);
  const calls = num(summary?.count);
  const errorRate = num(summary?.error_rate);
  const spent = num(summary?.["sum(cost)"]);
  const totalJoules = (joules ?? []).reduce((sum, row) => sum + num(row.sum), 0);
  const cut = (answer<TableResult>("stops")?.rows ?? []).filter((row) => stopLabel(row.stop as string | null).cut).reduce((sum, row) => sum + num(row.count), 0);
  // The deploys worth a line here are those of whoever answers the calls, not the whole fleet's.
  const reporter = scope.app ?? ((answer<TableResult>("reporters")?.rows[0]?.app as string | undefined) ?? null);
  const list = (filter: string) => explore({ source: SOURCE, shape: "list", filter });

  // A legend reads in short names; a point still leads to the whole one's rows.
  const whole = useMemo(() => new Map(charted.map((model) => [shortModel(model), model])), [charted]);
  const onPoint = useCallback(
    (extra: string) => (time: number, step: number, series: Series) =>
      navigate(explore({ source: SOURCE, shape: "list", filter: `${base} ${extra} ${exactTerm("model", whole.get(String(series.group.model)) ?? String(series.group.model))}`.replace(/\s+/g, " ") }, rangeParam(time, time + step))),
    [navigate, explore, base, whole],
  );

  return (
    <PageBody className="space-y-6 py-4">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <p className="min-w-0 text-xs text-muted">
          Every call to a model, told by whoever ran it.
          {evals > 0 ? (
            <>
              {" "}
              {formatCount(evals)} from evals and benchmarks are left out (
              <ScopedLink to={list(withScope(scope, "origin:eval", lens))} className="text-primary hover:underline">
                see them
              </ScopedLink>
              ).
            </>
          ) : null}
        </p>
        <Segmented segments={TIERS} value={tier} onChange={setTier} label="Which models" />
      </div>
      <Failures messages={[...failures, ...charts.failures, ...energy.failures]} />
      <QueryState
        query={batch}
        errorMessage="Couldn't load the models."
        isEmpty={() => batch.data !== undefined && calls === 0 && failures.length === 0}
        empty={<EmptyState title="No model was called in this range" description="An app reports each call it makes to a model as an llm record; a gateway reports each one it answers. Widen the range, or look at another app." />}
      >
        {() => (
          <>
            <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3 2xl:grid-cols-6">
              <Kpi label="Calls" value={formatCount(calls)} hint={`${formatCount(num(summary?.["uniq(model)"]))} models`} spark={course?.series[0]?.values} to={list(base)} />
              <Kpi
                label="Writes at"
                value={formatSpeed(optionalNum(summary?.["p50(tokens_per_s)"]))}
                hint="median, once the answer has begun"
                spark={course?.series[1]?.values}
                to={explore({ source: SOURCE, filter: `${base} tokens_out:>0`, compute: ["p50(tokens_per_s)"], group_by: ["model"] })}
              />
              <Kpi
                label="First token"
                value={formatMs(optionalNum(firstToken?.["p50(ttft)"]))}
                hint={`p95 ${formatMs(optionalNum(firstToken?.["p95(ttft)"]))} · streamed calls`}
                spark={answer<TimeseriesResult>("firstTokenCourse")?.series[0]?.values}
                to={explore({ source: SOURCE, filter: streamed, compute: ["p50(ttft)", "p95(ttft)"] })}
              />
              <Kpi
                label="Written"
                value={`${formatCount(num(summary?.["sum(tokens_out)"]))} tok`}
                hint={`${formatCount(num(summary?.["sum(input_total)"]))} read · ${formatPercent(optionalNum(summary?.["ratio(cache_read, input_total)"]), 0)} from cache`}
                to={explore({ source: SOURCE, filter: base, compute: ["sum(tokens_out)"], group_by: ["model"] })}
              />
              <Kpi
                label="Error rate"
                value={formatPercent(errorRate)}
                hint={cut > 0 ? `${formatCount(num(summary?.errors))} failed · ${formatCount(cut)} cut off at the limit` : `${formatCount(num(summary?.errors))} failed`}
                tone={errorRate > 0.05 ? "negative" : undefined}
                spark={course?.series[2]?.values}
                to={list(`${base} status:error`)}
              />
              {totalJoules > 0 && spent === 0 ? (
                <Kpi label="Energy" value={formatEnergy(totalJoules)} hint={`${formatEnergy(totalJoules / Math.max(calls, 1))} a call`} />
              ) : (
                <Kpi
                  label="Spent"
                  value={formatUsd(spent)}
                  hint={totalJoules > 0 ? `and ${formatEnergy(totalJoules)} of our own power` : spent > 0 ? `${formatUsd(spent / Math.max(calls, 1))} a call` : "nothing metered"}
                  to={explore({ source: SOURCE, shape: "table", filter: `${base} cost:>0`, compute: ["sum(cost)", "count"], group_by: ["model"] })}
                />
              )}
            </div>

            <section className="space-y-3">
              <SectionTitle title="Models" hint="a row opens the model" />
              <ModelTable rows={rows} onOpen={(row) => setOpen(row.model)} metered={spent > 0} energy={totalJoules > 0} />
            </section>

            <section className="space-y-3">
              <SectionTitle title="Speed" hint={charted.length < slots.size ? `the ${charted.length} most called models` : undefined} />
              <div className="grid gap-3 lg:grid-cols-3">
                <Panel title="Writing speed" subtitle="output tokens per second, median">
                  <ModelChart markersFor={reporter} batch={charts} answer="speed" slots={slots} onPoint={onPoint("tokens_out:>0")} fromZero={false} />
                </Panel>
                <Panel title="Time to first token" subtitle="p95, streamed calls">
                  <ModelChart markersFor={reporter} batch={charts} answer="firstToken" slots={slots} onPoint={onPoint("stream:true")} />
                </Panel>
                <Panel title="Tokens written" subtitle="per bucket, by model">
                  <ModelChart markersFor={reporter} batch={charts} answer="written" slots={slots} onPoint={onPoint("tokens_out:>0")} stacked />
                </Panel>
              </div>
            </section>

            <section className="space-y-3">
              <SectionTitle title="Where a call's time goes" hint="the model server's own account of it" />
              <div className="grid gap-3 lg:grid-cols-3">
                <Panel title="Time by step" subtitle="mean per call, stacked">
                  <BatchTimeseries batch={charts} answer="phases" select={relabelCallPhases} slots={CALL_PHASE_SLOTS} isEmpty={noReadings} markersFor={reporter} stacked />
                </Panel>
                <Panel title="Waiting its turn" subtitle="p95, calls that queued behind another">
                  <ModelChart markersFor={reporter} batch={charts} answer="queue" slots={slots} onPoint={onPoint("server_queue:>0")} />
                </Panel>
                <Panel title="Cold starts" subtitle="calls that had to load the model first">
                  <ModelChart markersFor={reporter} batch={charts} answer="loads" slots={slots} onPoint={onPoint("load:>0")} stacked />
                </Panel>
              </div>
            </section>

            <Machine metrics={catalog.data?.metrics} markersFor={reporter} />

            <section className="space-y-3">
              <SectionTitle title="Asked and answered" />
              <div className="grid gap-3 md:grid-cols-2 xl:grid-cols-4">
                <Panel title="Who asks" subtitle="callers, as the gateway names them">
                  <QueryBody query={batch} height={120}>
                    {() => (
                      <BarList
                        rows={tableToBars(answer<TableResult>("callers"), {
                          key: "@caller",
                          measure: "count",
                          format: formatCount,
                          secondary: (row) => `${formatCount(num(row["sum(tokens_out)"]))} tok`,
                          href: (row) => list(`${base} ${exactTerm("@caller", String(row["@caller"]))}`),
                        })}
                        emptyLabel="No call says who asked for it"
                      />
                    )}
                  </QueryBody>
                </Panel>
                <Panel title="What for" subtitle="as the apps that asked tell it · their p95 wait">
                  <QueryBody query={batch} height={120}>
                    {() => (
                      <BarList
                        rows={tableToBars(answer<TableResult>("purposes"), {
                          key: (row) => `${row.app}|${row.purpose}`,
                          measure: "count",
                          format: formatCount,
                          label: (row) => `${row.app} · ${row.purpose}`,
                          secondary: (row) => formatMs(num(row["p95(duration)"])),
                          href: (row) => list(withScope(scope, "-origin:eval", asked, term("app", row.app as string), term("purpose", row.purpose as string))),
                        })}
                        emptyLabel="No app reports calls of its own to a gateway"
                      />
                    )}
                  </QueryBody>
                </Panel>
                <Panel title="How answers end" subtitle="stop reason of calls that succeeded">
                  <QueryBody query={batch} height={120}>
                    {() => (
                      <BarList
                        rows={tableToBars(answer<TableResult>("stops"), {
                          key: (row) => String(row.stop),
                          measure: "count",
                          format: formatCount,
                          label: (row) => stopLabel(row.stop as string | null).label,
                          color: (row) => (stopLabel(row.stop as string | null).cut ? "var(--color-warning)" : undefined),
                          href: (row) => list(`${base} status:ok ${term("stop", row.stop as string | null)}`),
                        })}
                      />
                    )}
                  </QueryBody>
                </Panel>
                <Panel title="Failed calls" subtitle="by class and model">
                  <QueryBody query={batch} height={120}>
                    {() => (
                      <BarList
                        rows={tableToBars(answer<TableResult>("failed"), {
                          key: (row) => `${row.error}|${row.model}`,
                          measure: "count",
                          format: formatCount,
                          label: (row) => `${row.error ?? "(unknown)"} · ${shortModel(String(row.model ?? ""))}`,
                          color: () => "var(--color-negative)",
                          href: (row) => list(`${base} status:error ${term("error", row.error as string | null)} ${exactTerm("model", String(row.model))}`),
                        })}
                        emptyLabel="No call failed in this range"
                      />
                    )}
                  </QueryBody>
                </Panel>
              </div>
            </section>
          </>
        )}
      </QueryState>
      {open ? <ModelSheet model={open} base={base} slot={slots.get(open) ?? MODEL_SLOTS + 1} markersFor={reporter} onClose={() => setOpen(null)} /> : null}
    </PageBody>
  );
}

/** Nothing to stack: no server in range gave an account of its time. */
const noReadings = (result: TimeseriesResult) => result.series.every((series) => series.values.every((value) => value === null || value === 0));

/** One answer grouped by model: each series in its model's colour, the legend in short names. */
function ModelChart<K extends string>({
  batch,
  answer,
  slots,
  markersFor,
  ...chart
}: {
  markersFor: string | null;
  batch: GlassBatch<K>;
  answer: K;
  slots: Map<string, number>;
  stacked?: boolean;
  fromZero?: boolean;
  onPoint?: (time: number, step: number, series: Series) => void;
}) {
  const result = batch.answer<TimeseriesResult>(answer);
  const worn = useMemo(() => seriesSlots(result, slots), [result, slots]);
  return <BatchTimeseries batch={batch} answer={answer} select={shortenModels} slots={worn} isEmpty={noReadings} markersFor={markersFor} {...chart} />;
}
