import { useMutation, useQueryClient } from "@tanstack/react-query";
import { api } from "@/api/client";
import { toast } from "@/components/ui/Toast";
import { ScopedLink } from "@/components/scope/ScopedLink";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuTrigger,
} from "@/fog-ui/ui/dropdown-menu";
import { useDashboards } from "@/hooks/useDashboards";
import { keys } from "@/lib/queryKeys";
import type { ExploreState } from "@/lib/explore";
import type { Dashboard } from "@/types";

/**
 * Pin the current query to a dashboard as a widget — with the limit it was
 * asked with, so the dashboard draws the series that were pinned. A menu of
 * the dashboards; choosing one pins and says so in a toast.
 */
export function PinButton({ state, limit }: { state: ExploreState; limit: number }) {
  const dashboards = useDashboards();
  const queryClient = useQueryClient();
  const pin = useMutation({
    mutationFn: (dashboard: Dashboard) =>
      api.post<Dashboard>(`/dashboards/${dashboard.id}/widgets`, {
        // No title of its own: the dashboard reads its labels from the query (`lib/widgetLabels`).
        widget: { title: "", spec: { source: state.source, shape: state.shape, filter: state.filter, compute: state.compute, group_by: state.group_by, metric: state.metric, field: state.field, limit }, w: 4, h: 6 },
      }),
    onSuccess: (dashboard) => {
      void queryClient.invalidateQueries({ queryKey: keys.dashboards.all });
      toast.info(`Pinned to ${dashboard.name}`);
    },
  });
  const list = dashboards.data ?? [];
  return (
    <DropdownMenu>
      <DropdownMenuTrigger className="rounded-[var(--radius-control)] border border-border bg-surface-raised px-2 py-1 text-xs font-medium text-muted transition-colors hover:text-foreground data-[state=open]:text-foreground">
        Pin to dashboard
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end" className="w-64 max-w-[calc(100vw-2rem)]">
        {list.length === 0 ? (
          <>
            <DropdownMenuLabel className="text-xs font-normal text-muted">No dashboards yet</DropdownMenuLabel>
            <DropdownMenuItem asChild>
              <ScopedLink to="/dashboards">Create one</ScopedLink>
            </DropdownMenuItem>
          </>
        ) : (
          list.map((dashboard) => (
            <DropdownMenuItem key={dashboard.id} disabled={pin.isPending} onSelect={() => pin.mutate(dashboard)}>
              {dashboard.name}
            </DropdownMenuItem>
          ))
        )}
      </DropdownMenuContent>
    </DropdownMenu>
  );
}
