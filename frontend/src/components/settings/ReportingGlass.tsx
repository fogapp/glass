import { useQuery, useQueryClient } from "@tanstack/react-query";
import { api } from "@/api/client";
import { useAuth } from "@/hooks/useAuth";
import { useFormMutation } from "@/hooks/useFormMutation";
import { keys } from "@/lib/queryKeys";
import { formatAgo } from "@/lib/format";
import { AppDot } from "@/components/scope/AppDot";
import { Badge } from "@/components/ui/Badge";
import { Card } from "@/components/ui/Card";
import { FormError } from "@/components/ui/Form";
import { SectionHeader } from "@/components/ui/SectionHeader";
import { Toggle } from "@/components/ui/Toggle";
import type { SelfReport } from "@/types";

/**
 * Settings › Apps: Glass reporting itself. fog will not connect an app to
 * itself, so instead of a key copied into Glass's own environment, the
 * switch has Glass mint a key for its own app and keep it; every Glass
 * process picks it up before its next request or job, with no restart.
 * Switching it off revokes the key.
 */
export function ReportingGlass() {
  const { user } = useAuth();
  const admin = user?.role === "admin";
  const queryClient = useQueryClient();
  const status = useQuery({
    queryKey: keys.apps.selfReport(),
    queryFn: () => api.get<SelfReport>("/self_report"),
    // Switched on and not heard from yet: look again until it is.
    refetchInterval: (query) => (query.state.data?.on && !query.state.data.app?.reporting ? 10_000 : false),
  });
  const toggle = useFormMutation<SelfReport, boolean>({
    mutationFn: (on) => api.put<SelfReport>("/self_report", { on }),
    // The apps list gains Glass's app, or its key is revoked.
    meta: { invalidates: [keys.apps.list()] },
    onSuccess: (answer) => queryClient.setQueryData(keys.apps.selfReport(), answer),
    fallback: "Couldn't change whether Glass reports itself.",
  });
  const data = status.data;
  if (!data) return null;

  const app = data.app;
  return (
    <section className="space-y-4">
      <SectionHeader title="Reporting Glass" description="Glass's own requests, jobs, logs and profiles, watched like any other app's." />
      <Card className="space-y-3 px-4 py-3 sm:px-5">
        <div className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
          <Toggle
            label="Report Glass to itself"
            hint={hint(data, admin)}
            checked={data.on}
            disabled={!admin || data.env || toggle.isPending}
            onChange={(on) => toggle.mutate(on)}
          />
          {data.on && app ? (
            <span className="flex shrink-0 items-center gap-2 text-sm">
              <AppDot app={app} live={app.reporting} className="h-2.5 w-2.5" />
              <span className="font-mono text-xs text-muted">app:{app.slug}</span>
              {app.reporting ? (
                <Badge tone="success">reporting</Badge>
              ) : (
                <Badge tone="warning">{app.last_seen_at ? `silent since ${formatAgo(app.last_seen_at)}` : "starting"}</Badge>
              )}
            </span>
          ) : null}
        </div>
        <FormError message={toggle.errorMessage} />
      </Card>
    </section>
  );
}

function hint(data: SelfReport, admin: boolean): string {
  if (data.env) return "Glass reports with GLASS_API_KEY from its own environment. Remove that there to switch it here.";
  if (data.on) return "Glass keeps the key itself, and each of its processes starts reporting within a minute, with no restart. Off revokes the key.";
  const how = "Glass mints a key for its own app and keeps it: nothing to copy into fog, and no restart.";
  return admin ? how : `${how} Only an admin can switch it.`;
}
