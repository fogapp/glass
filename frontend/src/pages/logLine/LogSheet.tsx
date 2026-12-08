import { useMemo, useState, type ReactNode } from "react";
import { Check, Copy } from "lucide-react";
import { Panel, QueryBody } from "@/components/charts/Panel";
import { Timeseries } from "@/components/charts/Timeseries";
import { AppDot } from "@/components/scope/AppDot";
import { ScopedLink } from "@/components/scope/ScopedLink";
import { LogLines } from "@/components/telemetry/LogLines";
import { TransactionList } from "@/components/telemetry/TransactionList";
import { Button } from "@/components/ui/Button";
import { CodeBlock } from "@/components/ui/CodeBlock";
import { EmptyState } from "@/components/ui/PageState";
import { Segmented } from "@/components/ui/Segmented";
import { Sheet } from "@/components/ui/Sheet";
import { useCopied } from "@/hooks/useCopied";
import { cn } from "@/lib/cn";
import { exactTerm, term } from "@/lib/explore";
import { formatCount, formatDateTime } from "@/lib/format";
import { useGlassQuery } from "@/lib/glassQuery";
import { listRows } from "@/lib/listRows";
import { isErrorLine, isLine, sameLine, type LineRef } from "@/lib/logLine";
import { levelClass } from "@/lib/logLevels";
import { useScope } from "@/lib/scope";
import { DevopHandover } from "@/pages/logLine/DevopHandover";
import type { App, ListResult, LogRow, TimeseriesResult, TransactionRow } from "@/types";

/** How far either side of a line its trace is looked for. */
const TRACE_REACH = 3600;
/** What the same process logged: this long before the line, and this long after. */
const PROCESS_BEFORE = 30;
const PROCESS_AFTER = 10;
const AROUND_LIMIT = 200;

/**
 * One log line, with everything Glass has around it: where it came from,
 * its attributes, the request or job that wrote it, what was logged around
 * it, and how often the same thing has been said. An error can be handed to
 * Devop from here. The line is the one the list handed over (`picked`), or —
 * opened from a link — the one `at` names, looked up.
 */
export function LogSheet({
  at,
  picked,
  apps,
  onOpen,
  onClose,
}: {
  at: LineRef | null;
  picked: LogRow | null;
  apps: App[] | undefined;
  onOpen: (line: LogRow) => void;
  onClose: () => void;
}) {
  const inHand = picked && (at === null || isLine(picked, at)) ? picked : null;
  // Strictly older than a moment past it, newest first: the line is the first row.
  const lookup = useGlassQuery<ListResult>(
    at && !inHand ? { source: "logs", shape: "list", from: at.ts - 1, to: at.ts + 1, filter: term("app", at.app), before: at.ts + 0.000002, limit: 20 } : null,
  );
  const found = useMemo(() => {
    const rows = listRows<LogRow>(lookup.data);
    // The line itself; failing that (a link whose mark no longer matches), the first of its instant, or the nearest.
    return rows.find((row) => isLine(row, at)) ?? rows.find((row) => at !== null && Math.abs(row.ts - at.ts) < 0.001) ?? null;
  }, [lookup.data, at]);
  const line = inHand ?? found;
  const app = apps?.find((candidate) => candidate.slug === line?.app);

  return (
    <Sheet open onClose={onClose} title="Log line" description={line ? `${app?.name ?? line.app ?? "unknown app"} · ${formatDateTime(line.ts)}` : undefined} size="lg">
      {line ? (
        <LineDetail key={`${line.app}@${line.ts}~${line.message}`} line={line} app={app} apps={apps} onOpen={onOpen} />
      ) : lookup.isError ? (
        <QueryBody query={lookup}>{() => null}</QueryBody>
      ) : lookup.isPending ? (
        <p className="py-12 text-center text-sm text-muted">Finding the line…</p>
      ) : (
        <EmptyState title="That line is no longer kept" description="Logs are dropped a day at a time once they are older than their retention." />
      )}
    </Sheet>
  );
}

function LineDetail({ line, app, apps, onOpen }: { line: LogRow; app: App | undefined; apps: App[] | undefined; onOpen: (line: LogRow) => void }) {
  const attrs = Object.entries(line.attrs ?? {});
  return (
    <div className="space-y-3">
      <div className="space-y-2">
        <div className="flex flex-wrap items-center gap-2 font-mono text-xs">
          <span className={cn("rounded-[var(--radius-control)] border px-1.5 py-0.5 uppercase", levelClass(line.level, true))}>{line.level}</span>
          <span className="flex items-center gap-1 text-foreground">
            <AppDot app={app} />
            {line.app ?? "unknown app"}
          </span>
          <time className="tabular text-muted" dateTime={new Date(line.ts * 1000).toISOString()} title="UTC">
            {utcStamp(line.ts)}
          </time>
        </div>
        <CodeBlock value={line.message} copyable className="whitespace-pre-wrap break-words" />
      </div>

      <Panel title="Where it came from" actions={<CopyJson line={line} />}>
        <dl className="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 font-mono text-xs">
          <Fact label="app" value={line.app} filter={line.app ? term("app", line.app) : null} />
          <Fact label="level" value={line.level} filter={term("level", line.level)} />
          <Fact label="source" value={line.source} filter={exactTerm("source", line.source)} />
          <Fact label="process" value={line.process} filter={exactTerm("process", line.process)} />
          <Fact label="host" value={line.host} filter={line.host ? exactTerm("host", line.host) : null} />
          <Fact label="release" value={line.release} filter={line.release ? exactTerm("release", line.release) : null} />
          <Fact label="trace" value={line.trace} filter={line.trace ? term("trace", line.trace) : null}>
            {line.trace ? (
              <ScopedLink to={`/traces/${line.trace}`} className="ml-2 inline-block whitespace-nowrap text-primary hover:underline">
                open trace
              </ScopedLink>
            ) : null}
          </Fact>
          <Fact label="span" value={line.span} filter={null} />
          {attrs.map(([key, value]) => (
            <Fact key={key} label={`@${key}`} value={attrText(value)} filter={isScalar(value) ? exactTerm(`@${key}`, value) : null} />
          ))}
        </dl>
      </Panel>

      {line.trace ? <WrittenUnder line={line} trace={line.trace} apps={apps} /> : null}
      <Around line={line} apps={apps} onOpen={onOpen} />
      <HowOften line={line} />
      {isErrorLine(line) ? <DevopHandover line={line} /> : null}
    </div>
  );
}

/** A labelled value that leads to the lines sharing it: the filter opens the list narrowed to it. */
function Fact({ label, value, filter, children }: { label: string; value: string | null; filter: string | null; children?: ReactNode }) {
  return (
    <>
      <dt className="text-muted">{label}</dt>
      <dd className="min-w-0 break-all text-foreground">
        {value === null || value === "" ? (
          <span className="text-muted">—</span>
        ) : filter ? (
          <ScopedLink to={`/logs?q=${encodeURIComponent(filter)}`} className="hover:text-primary hover:underline" title={`Lines where ${filter}`}>
            {value}
          </ScopedLink>
        ) : (
          value
        )}
        {children}
      </dd>
    </>
  );
}

function CopyJson({ line }: { line: LogRow }) {
  const { copied, copy } = useCopied();
  return (
    <Button size="sm" variant="ghost" className="h-6 px-2 text-xs" onClick={() => void copy(JSON.stringify({ ...line, time: new Date(line.ts * 1000).toISOString() }, null, 2))}>
      {copied ? <Check className="h-3.5 w-3.5" aria-hidden /> : <Copy className="h-3.5 w-3.5" aria-hidden />}
      {copied ? "Copied" : "Copy as JSON"}
    </Button>
  );
}

/** The request, job or run the line was logged under. */
function WrittenUnder({ line, trace, apps }: { line: LogRow; trace: string; apps: App[] | undefined }) {
  const work = useGlassQuery<ListResult>({ source: "transactions", shape: "list", from: line.ts - TRACE_REACH, to: line.ts + TRACE_REACH, filter: term("trace", trace), limit: 5 });
  return (
    <Panel title="Written under" subtitle="the request or job that logged it" bodyClassName="p-0">
      <QueryBody query={work} height={48} isEmpty={(data) => data.rows.length === 0}>
        {(data) => <TransactionList rows={listRows<TransactionRow>(data)} apps={apps} compact />}
      </QueryBody>
    </Panel>
  );
}

type AroundView = "trace" | "process";

/** What was logged around the line, every level: under the same trace, or by the same process just before and after. */
function Around({ line, apps, onOpen }: { line: LogRow; apps: App[] | undefined; onOpen: (line: LogRow) => void }) {
  const [view, setView] = useState<AroundView>(line.trace ? "trace" : "process");
  const process = [line.app ? term("app", line.app) : null, exactTerm("process", line.process), line.host ? exactTerm("host", line.host) : null].filter(Boolean).join(" ");
  const around = useGlassQuery<ListResult>(
    view === "trace" && line.trace
      ? { source: "logs", shape: "list", from: line.ts - TRACE_REACH, to: line.ts + TRACE_REACH, filter: term("trace", line.trace), limit: AROUND_LIMIT }
      : { source: "logs", shape: "list", from: line.ts - PROCESS_BEFORE, to: line.ts + PROCESS_AFTER, filter: process, limit: AROUND_LIMIT },
  );
  const rows = useMemo(() => listRows<LogRow>(around.data), [around.data]);
  const subtitle = view === "trace" ? "every line under the same trace" : `the same process, ${PROCESS_BEFORE}s before to ${PROCESS_AFTER}s after`;
  return (
    <Panel
      title="Around it"
      subtitle={rows.length === AROUND_LIMIT ? `${subtitle} — the newest ${AROUND_LIMIT}` : subtitle}
      bodyClassName="p-0"
      actions={
        line.trace ? (
          <Segmented<AroundView>
            label="Lines around it"
            value={view}
            onChange={setView}
            segments={[
              { key: "trace", label: "Trace" },
              { key: "process", label: "Process" },
            ]}
          />
        ) : null
      }
    >
      <QueryBody query={around} height={72} isEmpty={(data) => data.rows.length === 0}>
        {() => <LogLines rows={rows} apps={apps} onOpen={onOpen} selected={(row) => sameLine(row, line)} />}
      </QueryBody>
    </Panel>
  );
}

/** The same message over the scope's range: whether it is new, constant, or a burst — and the way to all of them. */
function HowOften({ line }: { line: LogRow }) {
  const scope = useScope();
  const filter = [line.app ? term("app", line.app) : null, exactTerm("message", line.message)].filter(Boolean).join(" ");
  const counts = useGlassQuery<TimeseriesResult>({ source: "logs", shape: "timeseries", from: scope.range.from, to: scope.range.to, filter, compute: ["count"] });
  const total = counts.data?.series.reduce((sum, series) => sum + series.values.reduce((all: number, value) => all + (value ?? 0), 0), 0);
  return (
    <Panel
      title="How often"
      subtitle={total === undefined ? "this exact message, over the range" : `this exact message, ${formatCount(total)} in range`}
      actions={
        <ScopedLink to={`/logs?q=${encodeURIComponent(filter)}&levels=debug,info,warn,error,fatal`} className="text-xs text-primary hover:underline">
          All of them
        </ScopedLink>
      }
    >
      <QueryBody query={counts} height={80} isEmpty={(data) => data.series.length === 0}>
        {(data) => <Timeseries result={data} height={80} legend={false} />}
      </QueryBody>
    </Panel>
  );
}

function isScalar(value: unknown): value is string | number | boolean {
  return typeof value === "string" || typeof value === "number" || typeof value === "boolean";
}

function attrText(value: unknown): string {
  return isScalar(value) ? String(value) : JSON.stringify(value);
}

/** 2026-11-19 18:04:11.123456 UTC — the moment as the server keeps it, to the microsecond. */
function utcStamp(seconds: number): string {
  const whole = Math.floor(seconds);
  const micros = Math.round((seconds - whole) * 1_000_000);
  const date = new Date((micros === 1_000_000 ? whole + 1 : whole) * 1000).toISOString();
  return `${date.slice(0, 10)} ${date.slice(11, 19)}.${String(micros % 1_000_000).padStart(6, "0")} UTC`;
}
