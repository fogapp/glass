import { useMemo, useState } from "react";
import { DataTable, type Column } from "@/fog-ui/fog/data-table";
import type { SortState } from "@/fog-ui/fog/table-engine";
import { PhaseBar, type PhasePart } from "@/components/charts/PhaseBar";
import { Sparkline } from "@/components/charts/Sparkline";
import { Meter } from "@/components/ui/Meter";
import { formatCount, formatMs, formatPercent, formatUsd } from "@/lib/format";
import { formatEnergy, formatSpeed, MODEL_SLOTS, shortModel } from "@/lib/modelCalls";
import { figure, figureColumn, type Ranked } from "@/lib/ranked";
import { cn } from "@/lib/cn";

/** One model as the page ranks it: `total` is its calls. */
export interface ModelRow extends Ranked {
  key: string;
  provider: string;
  model: string;
  /** Output tokens per second while writing, median; null for a model that writes nothing (an embedder). */
  speed: number | null;
  /** The course of that speed over the range, when the model is one of the charted ones. */
  speedOverTime: (number | null)[] | null;
  /** Uncached input tokens read per second, median, when the server times its prompt evaluation. */
  promptSpeed: number | null;
  /** Streamed calls only: a call answered whole has no first token to time. */
  ttft50: number | null;
  ttft95: number | null;
  p50: number;
  p95: number;
  tokensIn: number;
  tokensOut: number;
  cached: number | null;
  errorRate: number;
  cost: number;
  /** How many calls had to load the model first, and how long that took (median). */
  loads: number;
  loadMs: number | null;
  /** Joules per thousand output tokens, when the machine measures energy. */
  energyPer1k: number | null;
  phases: PhasePart[];
  /** 1..8, the colour the model wears on every chart of the page. */
  slot: number;
}

/**
 * The models, one row each: how much each is asked, how fast it reads and
 * writes, how long a person waits for its first word, where a call's time
 * goes, and what fails. A row opens the model beside the list.
 */
export function ModelTable({ rows, onOpen, metered, energy }: { rows: ModelRow[]; onOpen: (row: ModelRow) => void; metered: boolean; energy: boolean }) {
  const [sort, setSort] = useState<SortState | null>({ key: "calls", direction: "desc" });
  const speed = (value: number) => (value < 10 ? value.toFixed(1) : formatCount(Math.round(value)));
  const columns = useMemo<Column<ModelRow>[]>(
    () => [
      {
        key: "model",
        header: "Model",
        truncate: true,
        sortValue: (row) => row.model,
        cell: (row) => (
          <span className="flex min-w-0 items-center gap-2" title={`${row.model} · ${row.provider}`}>
            <span className={cn("inline-block h-2 w-2 shrink-0 rounded-full", row.slot > MODEL_SLOTS && "opacity-50")} style={{ background: `var(--color-series-${row.slot})` }} aria-hidden />
            <span className="truncate font-mono text-[13px] text-foreground">
              {shortModel(row.model)} <span className="text-muted">· {row.provider}</span>
            </span>
          </span>
        ),
      },
      {
        key: "calls",
        header: "Calls",
        numeric: true,
        firstDirection: "desc",
        className: "w-14 sm:w-28",
        sortValue: (row) => row.total,
        cell: (row) => (
          <span className="flex items-center justify-end gap-2">
            <Meter value={row.share} floor={0.01} className="hidden md:block" />
            <span className={figure}>{formatCount(row.total)}</span>
          </span>
        ),
      },
      {
        key: "speed",
        header: "Writes tok/s",
        numeric: true,
        firstDirection: "desc",
        className: "w-24 lg:w-36",
        sortValue: (row) => row.speed,
        cell: (row) => (
          <span className="flex items-center justify-end gap-2">
            {row.speedOverTime ? <Sparkline values={row.speedOverTime} width={64} height={18} fill={false} color={`var(--color-series-${row.slot})`} className="hidden lg:block" /> : null}
            <span className={figure} title={formatSpeed(row.speed)}>{row.speed === null ? "—" : speed(row.speed)}</span>
          </span>
        ),
      },
      figureColumn<ModelRow>("prompt", "Reads tok/s", (row) => row.promptSpeed, speed, { width: "w-28", hideBelow: "lg", muted: true }),
      figureColumn<ModelRow>("ttft", "First token", (row) => row.ttft50, formatMs, { width: "w-24", hideBelow: "sm" }),
      figureColumn<ModelRow>("ttft95", "p95", (row) => row.ttft95, formatMs, { width: "w-16", hideBelow: "md", muted: true }),
      {
        key: "phases",
        header: "Where a call goes",
        className: "w-36",
        hideBelow: "lg",
        cell: (row) => <PhaseBar parts={row.phases} format={formatMs} legend={false} height="h-2" />,
      },
      figureColumn<ModelRow>("p95d", "Call p95", (row) => row.p95, formatMs, { width: "w-20", hideBelow: "md" }),
      {
        key: "loads",
        header: "Loads",
        numeric: true,
        firstDirection: "desc",
        className: "w-28",
        hideBelow: "xl",
        sortValue: (row) => row.loads,
        cell: (row) =>
          row.loads > 0 ? (
            <span className={figure} title="Calls that waited for the model to be loaded, and the median wait">
              {formatCount(row.loads)}× <span className="text-muted">{formatMs(row.loadMs)}</span>
            </span>
          ) : (
            <span className={cn(figure, "text-muted")}>—</span>
          ),
      },
      figureColumn<ModelRow>("cached", "Cached", (row) => row.cached, (value) => formatPercent(value, 0), { width: "w-20", hideBelow: "xl", muted: true }),
      ...(energy ? [figureColumn<ModelRow>("energy", "J / 1K out", (row) => row.energyPer1k, formatEnergy, { width: "w-24", hideBelow: "xl", muted: true })] : []),
      ...(metered ? [figureColumn<ModelRow>("cost", "Spent", (row) => row.cost, formatUsd, { width: "w-20", hideBelow: "md" })] : []),
      figureColumn<ModelRow>("errors", "Errors", (row) => row.errorRate, formatPercent, { width: "w-20", tone: (row) => (row.errorRate > 0.05 ? "text-negative" : row.errorRate === 0 && "text-muted") }),
    ],
    [energy, metered],
  );
  return (
    <div className="rounded-[var(--radius-card)] border border-border bg-surface">
      <DataTable caption="Models ranked by calls" columns={columns} rows={rows} rowKey={(row) => row.key} sort={sort} onSortChange={setSort} fixed onRowClick={onOpen} />
    </div>
  );
}
