import type { ReactNode } from "react";

/** A quiet line over a band of the page: what the charts under it are about. */
export function SectionTitle({ title, hint, actions }: { title: string; hint?: ReactNode; actions?: ReactNode }) {
  return (
    <div className="flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1">
      <h2 className="text-sm font-semibold text-foreground">
        {title}
        {hint ? <span className="ml-2 text-xs font-normal text-muted">{hint}</span> : null}
      </h2>
      {actions}
    </div>
  );
}
