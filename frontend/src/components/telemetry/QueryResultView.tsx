import { useMemo } from "react";
import { useNavigate } from "react-router-dom";
import { DataTable, type Column } from "@/fog-ui/fog/data-table";
import { Timeseries } from "@/components/charts/Timeseries";
import { Heatmap } from "@/components/charts/Heatmap";
import { Histogram } from "@/components/charts/Histogram";
import { BarList } from "@/components/charts/BarList";
import { ScopedLink } from "@/components/scope/ScopedLink";
import { useApps } from "@/hooks/useApps";
import { LogLines } from "@/components/telemetry/LogLines";
import { TransactionList } from "@/components/telemetry/TransactionList";
import { VisitList, type VisitRow } from "@/pages/visitors/Live";
import { useNow } from "@/hooks/useNow";
import { tableToBars } from "@/lib/bars";
import { cn } from "@/lib/cn";
import { narrow, rangeParam, useExploreHref, type ExploreState } from "@/lib/explore";
import { formatDateTime, formatUnit } from "@/lib/format";
import { useMarkers } from "@/lib/markers";
import { useScope } from "@/lib/scope";
import { useScopedNavigate } from "@/lib/scopeHref";
import { absoluteRange } from "@/lib/timeRange";
import type { CellValue, LogRow, QueryResult, QuerySource, TableResult, TransactionRow } from "@/types";

/**
 * An Explorer query's answer drawn — in the Explorer and on a dashboard
 * alike. Every number leads to its rows: a point, a bar, a cell or a bucket
 * opens the Explorer with exactly that filter and range; brushing asks the
 * scope for a new range. `fill` sizes it to its box (a dashboard cell).
 */
export function QueryResultView({ state, data, height, fill = false }: { state: ExploreState; data: QueryResult; height: number; fill?: boolean }) {
  const scope = useScope();
  const apps = useApps();
  const markers = useMarkers(scope.range, scope.app, scope.live);
  const explore = useExploreHref();
  const navigate = useNavigate();
  // A metric has no rows to list; its narrowed chart is as close as it gets.
  const rowsOf = (next: ExploreState): ExploreState => (next.source === "metrics" ? next : { ...next, shape: "list" });
  const between = (low: number, high: number) => ({ ...rowsOf(state), filter: `${state.filter} ${state.field}:${low.toFixed(1)}..${high.toFixed(1)}`.trim() });

  switch (data.shape) {
    case "timeseries":
      return (
        <Timeseries
          result={data}
          apps={apps.data}
          markers={markers.data}
          height={height}
          fill={fill}
          onBrush={(from, to) => scope.setRange(absoluteRange(from, to))}
          onPoint={(time, step, series) => void navigate(explore(rowsOf(narrow(state, series.group)), rangeParam(time, time + step)))}
          fromZero={data.kind !== "gauge"}
        />
      );
    case "table":
      return <ResultTable data={data} fill={fill} rowsHref={explore(rowsOf(state))} groupHref={(group) => explore(narrow(state, group))} />;
    case "heatmap":
      return <Heatmap result={data} height={height} onCell={(from, to, low, high) => void navigate(explore(between(low, high), rangeParam(from, to)))} />;
    case "histogram":
      return <Histogram result={data} height={height} onBucket={(low, high) => void navigate(explore(between(low, high)))} />;
    case "list":
      return (
        <div className={cn(fill && "h-full overflow-y-auto")}>
          <ResultList source={state.source} rows={data.rows} />
        </div>
      );
  }
}

function ResultTable({
  data,
  fill,
  rowsHref,
  groupHref,
}: {
  data: TableResult;
  fill: boolean;
  rowsHref: string;
  groupHref: (group: Record<string, CellValue>) => string;
}) {
  const dimensions = data.columns.filter((column) => column.kind === "dimension");
  const measures = data.columns.filter((column) => column.kind === "measure");
  const groupOf = (row: Record<string, unknown>) => Object.fromEntries(dimensions.map((dimension) => [dimension.key, (row[dimension.key] ?? null) as CellValue]));
  if (dimensions.length === 0 && measures.length === 1 && data.rows.length <= 1) {
    const measure = measures[0]!;
    return (
      <ScopedLink to={rowsHref} className={cn("tabular flex items-center justify-center py-6 font-mono text-3xl text-foreground hover:text-primary", fill && "h-full py-0")}>
        {formatUnit(Number(data.rows[0]?.[measure.key] ?? 0), measure.unit)}
      </ScopedLink>
    );
  }
  if (dimensions.length === 1 && measures.length === 1) {
    const dimension = dimensions[0]!;
    const measure = measures[0]!;
    return (
      <BarList
        className={cn(fill && "h-full overflow-y-auto")}
        rows={tableToBars(data, { key: dimension.key, measure: measure.key, format: (value) => formatUnit(value, measure.unit), href: (row) => groupHref(groupOf(row)) })}
      />
    );
  }
  return <GroupTable data={data} fill={fill} hrefOf={(row) => groupHref(groupOf(row))} />;
}

/** A query's answer has no row identity: each row is keyed by where it stands. */
interface IndexedRow {
  index: number;
  values: Record<string, unknown>;
}

const indexed = (rows: readonly Record<string, unknown>[]): IndexedRow[] => rows.map((values, index) => ({ index, values }));

/** One row per group, a column per dimension and measure; every cell, and the row, opens the rows behind it. */
function GroupTable({ data, fill, hrefOf }: { data: TableResult; fill: boolean; hrefOf: (row: Record<string, unknown>) => string }) {
  const navigate = useNavigate();
  const rows = useMemo(() => indexed(data.rows), [data.rows]);
  const columns = useMemo<Column<IndexedRow>[]>(
    () =>
      data.columns.map((column) => ({
        key: column.key,
        header: column.key,
        numeric: column.kind === "measure",
        cellClassName: cn("font-mono", column.kind === "measure" && "tabular"),
        cell: (row) => (
          <ScopedLink to={hrefOf(row.values)} className="text-foreground hover:text-primary">
            {column.kind === "measure" ? formatUnit(Number(row.values[column.key] ?? 0), column.unit) : row.values[column.key] === null ? "(none)" : String(row.values[column.key])}
          </ScopedLink>
        ),
      })),
    [data.columns, hrefOf],
  );
  return (
    <div className={cn(fill && "h-full overflow-y-auto")}>
      <DataTable
        caption="The query's answer, one row per group"
        columns={columns}
        rows={rows}
        rowKey={(row) => String(row.index)}
        density="compact"
        onRowClick={(row) => void navigate(hrefOf(row.values))}
      />
    </div>
  );
}

/** Rows drawn the way their source's own page draws them. */
function ResultList({ source, rows }: { source: QuerySource; rows: Record<string, unknown>[] }) {
  const apps = useApps();
  const navigate = useScopedNavigate();
  const now = useNow();
  switch (source) {
    case "transactions":
      return <TransactionList rows={rows as unknown as TransactionRow[]} apps={apps.data} />;
    case "logs":
      return <LogLines rows={rows as unknown as LogRow[]} apps={apps.data} />;
    case "visits":
      return <VisitList rows={rows as unknown as VisitRow[]} apps={apps.data} onOpen={(visit) => navigate(`/visitors/live/${visit}`)} now={now} />;
    default:
      return <RowTable rows={rows} />;
  }
}

function RowTable({ rows }: { rows: Record<string, unknown>[] }) {
  const first = rows[0];
  const keys = useMemo(() => (first ? Object.keys(first).filter((key) => key !== "attrs") : []), [first]);
  const tableRows = useMemo(() => indexed(rows), [rows]);
  const columns = useMemo<Column<IndexedRow>[]>(
    () =>
      keys.map((key) => ({
        key,
        header: key,
        cellClassName: "max-w-72 truncate text-foreground",
        cell: (row) => (key === "ts" ? formatDateTime(Number(row.values.ts)) : String(row.values[key] ?? "")),
      })),
    [keys],
  );
  return <DataTable caption="The query's rows" columns={columns} rows={tableRows} rowKey={(row) => String(row.index)} density="compact" tableClassName="font-mono" />;
}
