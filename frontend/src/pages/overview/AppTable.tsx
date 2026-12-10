import { useMemo } from "react";
import { DataTable, type Column, type ContainerSize } from "@/fog-ui/fog/data-table";
import { Sparkline } from "@/components/charts/Sparkline";
import { AppDot, appColor } from "@/components/scope/AppDot";
import { shortSha } from "@/lib/format";
import { figure as figureClass } from "@/lib/ranked";
import { cn } from "@/lib/cn";
import type { Lens, Tile } from "@/pages/overview/lenses";
import type { App } from "@/types";

/** One app as the table reads it: what its tile would say, in a row. */
export interface AppRow {
  app: App;
  /** Null when the app has nothing to show through the lens. */
  tile: Tile | null;
  deploys: number;
}

// The first figures are the ones a narrow table keeps; the rest wait for room.
const FIGURE_ROOM: (ContainerSize | undefined)[] = [undefined, undefined, "md", "xl", "3xl", "3xl"];

/**
 * The Overview's apps as rows instead of tiles: the same figures through
 * the same lens, lined up so they can be compared and sorted. A column is a
 * figure some app's tile carries — a harness's runs beside another app's
 * requests — and an app without it reads "—". A row leads where its tile
 * does.
 */
export function AppTable({ lens, rows, onOpen }: { lens: Lens; rows: AppRow[]; onOpen: (app: App) => void }) {
  // Every figure the rows carry, in the order the tiles first say them.
  const labels = [...new Set(rows.flatMap((row) => row.tile?.figures.map((figure) => figure.label) ?? []))];
  const signature = labels.join("\n");

  const columns = useMemo<Column<AppRow>[]>(() => {
    const figureOf = (row: AppRow, label: string) => row.tile?.figures.find((figure) => figure.label === label);
    return [
      {
        key: "app",
        header: "App",
        truncate: true,
        sortValue: (row) => row.app.name,
        cell: (row) => (
          <span className="flex min-w-0 items-center gap-2">
            <AppDot app={row.app} live={row.app.reporting} />
            <span className="truncate font-medium text-foreground">{row.app.name}</span>
            {!row.app.reporting ? (
              <span className="shrink-0 rounded-full border border-warning/40 bg-warning/10 px-1.5 text-[10px] font-medium uppercase tracking-wider text-warning">silent</span>
            ) : null}
          </span>
        ),
      },
      {
        key: "release",
        header: "Release",
        hideBelow: "2xl",
        sortValue: (row) => row.app.release,
        cell: (row) => <span className="font-mono text-[11px] text-muted">{shortSha(row.app.release)}</span>,
      },
      ...signature.split("\n").filter(Boolean).map((label, index): Column<AppRow> => {
        const room = FIGURE_ROOM[index] ?? "3xl";
        return {
          key: `figure:${label}`,
          header: label,
          numeric: true,
          firstDirection: "desc",
          ...(room ? { hideBelow: room } : {}),
          sortValue: (row) => figureOf(row, label)?.amount ?? null,
          cell: (row) => {
            const figure = figureOf(row, label);
            return <span className={cn(figureClass, !figure && "text-muted", figure?.tone === "negative" && "text-negative", figure?.tone === "warning" && "text-warning")}>{figure?.value ?? "—"}</span>;
          },
        };
      }),
      {
        key: "trend",
        header: "Trend",
        hideBelow: "4xl",
        className: "w-40",
        cell: (row) =>
          row.tile ? (
            <span title={row.tile.primary.label} className="flex justify-end">
              <Sparkline values={row.tile.primary.values ?? []} width={140} height={20} color={appColor(row.app)} />
            </span>
          ) : null,
      },
      {
        key: "deploys",
        header: "Deploys",
        numeric: true,
        firstDirection: "desc",
        hideBelow: "lg",
        sortValue: (row) => row.deploys,
        cell: (row) => <span className={cn(figureClass, row.deploys === 0 && "text-muted")}>{row.deploys}</span>,
      },
    ];
  }, [signature]);

  return (
    <div className="rounded-[var(--radius-card)] border border-border bg-surface">
      <DataTable
        caption={`Apps, by ${lens.label.toLowerCase()}`}
        columns={columns}
        rows={rows}
        rowKey={(row) => row.app.slug}
        sortClearable
        onRowClick={(row) => onOpen(row.app)}
        rowClassName={(row) => (row.tile ? undefined : "opacity-60")}
      />
    </div>
  );
}
