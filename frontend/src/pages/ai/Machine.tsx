import { useCallback, useMemo } from "react";
import { Panel } from "@/components/charts/Panel";
import { BatchTimeseries } from "@/components/charts/BatchTimeseries";
import { Failures } from "@/components/ui/Failures";
import { SectionTitle } from "@/pages/ai/SectionTitle";
import { useGlassBatch } from "@/lib/glassQuery";
import { useScope } from "@/lib/scope";
import { MACHINE_CHARTS, type MachineChart } from "@/lib/modelCalls";
import type { MetricInfo, TimeseriesResult } from "@/types";

/**
 * The machine the models run on, on the page's time axis: a slow stretch
 * above can be read against a busy GPU, memory under pressure or a hot
 * machine. Drawn from the gauges the gateway reports; nothing when it
 * reports none.
 */
export function Machine({ metrics, markersFor }: { metrics: MetricInfo[] | undefined; markersFor: string | null }) {
  const scope = useScope();
  const charts = useMemo(() => MACHINE_CHARTS.filter((chart) => (metrics ?? []).some((metric) => metric.name === chart.metric && (!scope.app || metric.apps.includes(scope.app)))), [metrics, scope.app]);
  const glass = useGlassBatch(
    Object.fromEntries(charts.map((chart) => [chart.metric, { source: "metrics", shape: "timeseries", filter: scope.filter, metric: chart.metric, compute: [chart.compute], group_by: ["app"] } as const])),
    { live: scope.live, enabled: charts.length > 0 },
  );
  if (charts.length === 0) return null;
  return (
    <section className="space-y-3">
      <SectionTitle title="The machine" hint="what the gateway says of the hardware the local models share" />
      <Failures messages={glass.failures} />
      <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
        {charts.map((chart) => (
          <MachinePanel key={chart.metric} chart={chart} batch={glass} markersFor={markersFor} />
        ))}
      </div>
    </section>
  );
}

function MachinePanel({ chart, batch, markersFor }: { chart: MachineChart; batch: ReturnType<typeof useGlassBatch<string>>; markersFor: string | null }) {
  // A gauge is reported without a unit; the chart knows what it is.
  const select = useCallback((result: TimeseriesResult): TimeseriesResult => ({ ...result, series: result.series.map((series) => ({ ...series, unit: chart.unit })) }), [chart.unit]);
  return (
    <Panel title={chart.title} subtitle={chart.subtitle}>
      <BatchTimeseries batch={batch} answer={chart.metric} height={110} select={select} markersFor={markersFor} fromZero />
    </Panel>
  );
}
