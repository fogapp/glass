import type { ReactNode } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { ExternalLink, Send, Undo2 } from "lucide-react";
import { api, apiErrorMessage } from "@/api/client";
import { Panel } from "@/components/charts/Panel";
import { Badge, type BadgeTone } from "@/components/ui/Badge";
import { Button } from "@/components/ui/Button";
import { FormError } from "@/components/ui/Form";
import { useAuth } from "@/hooks/useAuth";
import { useFormMutation } from "@/hooks/useFormMutation";
import { appConnectionsQuery, connectLink, connectionWith } from "@/lib/appConnections";
import { formatAgo } from "@/lib/format";
import type { DevopHandover as Handover, DevopSubmission } from "@/types";

/** While Devop is still working it out, ask again this often. */
const WORKING_POLL_MS = 10_000;

/**
 * Something's way to Devop — an error line, a Triage finding: hand over
 * what Glass has on it for Devop to open an issue and investigate, and
 * read back what Devop made of it. The server finds the thing again and
 * builds what is sent; this names it and shows the answer. What Devop says
 * is another app's words — text, and a link only when the server passed
 * one.
 *
 * A Triage finding Devop found by reading Triage itself comes back
 * `watched`: that issue is shown with its link, and there is nothing to
 * hand over unless Devop's issue has resolved.
 */
export function DevopPanel({
  queryKey,
  path,
  send: sendRequest,
  subtitle,
  noun,
  sends,
}: {
  queryKey: readonly unknown[];
  /** Read and withdrawn here. */
  path: string;
  /** Hands it over. */
  send: () => Promise<Handover>;
  subtitle: string;
  /** What it is, as "Devop has this …" reads: "message", "finding". */
  noun: string;
  /** What Devop gets, said before anything is sent. */
  sends: string;
}) {
  const { user } = useAuth();
  const client = useQueryClient();
  const status = useQuery<Handover>({
    queryKey,
    queryFn: ({ signal }) => api.get<Handover>(path, { signal }),
    retry: false,
    refetchInterval: (query) => (working(query.state.data?.submission) ? WORKING_POLL_MS : false),
  });
  const keep = (answer: Handover) => client.setQueryData(queryKey, answer);
  const send = useFormMutation({ mutationFn: sendRequest, onSuccess: keep, fallback: "Couldn't hand this to Devop." });
  const withdraw = useFormMutation({ mutationFn: () => api.delete<Handover>(path), onSuccess: keep, fallback: "Couldn't withdraw it." });

  const busy = send.isPending || withdraw.isPending;
  const guest = user?.role === "guest";
  const submission = status.data?.submission ?? null;
  const watched = submission?.state === "watched";
  const standing = submission !== null && submission.state !== "withdrawn" && !watched;
  // Devop is on it already: its own issue, still open.
  const tracked = watched && submission.issue?.state === "open";

  return (
    <Panel title="Devop" subtitle={tracked ? `Devop is already tracking this ${noun}` : subtitle}>
      <div className="space-y-2 text-sm">
        {status.isPending ? (
          <p className="text-muted">Asking Devop…</p>
        ) : status.isError ? (
          <p className="text-negative">
            {apiErrorMessage(status.error, `Couldn't ask Devop about this ${noun}.`)}{" "}
            <button type="button" className="text-muted underline hover:text-foreground" onClick={() => void status.refetch()}>
              Try again
            </button>
          </p>
        ) : !status.data.connected ? (
          <ConnectDevop noun={noun} />
        ) : (
          <>
            {standing || watched ? (
              <Standing submission={submission} noun={noun} />
            ) : (
              <p className="text-muted">
                {submission ? `Withdrawn ${formatAgo(submission.withdrawn_at)}. ` : ""}
                {sends} It opens an issue and investigates; its models read what is sent.
              </p>
            )}
            {guest || tracked ? null : (
              <div className="flex flex-wrap gap-2 pt-1">
                <Button size="sm" variant={standing ? "secondary" : "primary"} disabled={busy} onClick={() => send.mutate()} title={standing ? "Send it again: the same issue, refreshed" : undefined}>
                  <Send className="h-4 w-4" aria-hidden />
                  {send.isPending ? "Sending…" : standing ? "Send again" : "Send to Devop"}
                </Button>
                {standing ? (
                  <Button size="sm" variant="ghost" disabled={busy} onClick={() => withdraw.mutate()} title="It is no longer so: Devop resolves the issue">
                    <Undo2 className="h-4 w-4" aria-hidden />
                    {withdraw.isPending ? "Withdrawing…" : "Withdraw"}
                  </Button>
                ) : null}
              </div>
            )}
            <FormError message={send.errorMessage ?? withdraw.errorMessage} className="text-xs" />
          </>
        )}
      </div>
    </Panel>
  );
}

/** Whether Devop has an investigation of it queued or running. */
function working(submission: DevopSubmission | null | undefined): boolean {
  const status = submission?.issue?.investigation?.status;
  return submission?.state !== "withdrawn" && (status === "queued" || status === "running");
}

const INVESTIGATION: Readonly<Record<string, { label: string; tone: BadgeTone }>> = {
  queued: { label: "queued", tone: "info" },
  running: { label: "investigating", tone: "info" },
  succeeded: { label: "investigated", tone: "success" },
  failed: { label: "failed", tone: "danger" },
};

function Standing({ submission, noun }: { submission: DevopSubmission; noun: string }) {
  const { issue } = submission;
  const investigation = issue?.investigation ?? null;
  const fix = issue?.fix ?? null;
  const shown = investigation?.status ? (INVESTIGATION[investigation.status] ?? { label: investigation.status, tone: "neutral" as const }) : null;
  return (
    <div className="space-y-2">
      {submission.state === "watched" ? (
        <p className="text-foreground">
          Devop found this {noun} itself, reading Glass's Triage{issue?.state === "open" ? "." : " — and has since seen it go. Hand it over to have it looked at again."}
        </p>
      ) : (
        <p className="text-foreground">
          Devop has this {noun}
          {submission.submitted_at ? `, handed over ${formatAgo(submission.submitted_at)}` : ""}
          {submission.last_submitted_at && submission.last_submitted_at !== submission.submitted_at ? ` and again ${formatAgo(submission.last_submitted_at)}` : ""}.
        </p>
      )}
      <dl className="grid grid-cols-[auto_1fr] items-baseline gap-x-4 gap-y-1.5 text-xs">
        <Row label="Issue">
          {issue ? (
            <>
              <Badge tone={issue.state === "open" ? "warning" : "neutral"}>{issue.muted ? "set aside" : (issue.state ?? "unknown")}</Badge>
              <Outside href={issue.url}>Open in Devop</Outside>
            </>
          ) : (
            <span className="text-muted">None — {submission.state === "unwatched" ? "its system is muted in Devop" : "Devop has not opened one"}</span>
          )}
        </Row>
        {issue ? (
          <Row label="Investigation">
            {shown ? <Badge tone={shown.tone}>{shown.label}</Badge> : <span className="text-muted">Not started — Devop investigates within its hourly and daily limits</span>}
            {investigation?.confidence ? <span className="text-muted">{investigation.confidence.replaceAll("_", " ")}</span> : null}
            {investigation?.classification ? <span className="text-muted">· {investigation.classification.replaceAll("_", " ")}</span> : null}
          </Row>
        ) : null}
        {investigation?.summary || investigation?.cause || investigation?.error ? (
          <Row label="It says">
            <span className="min-w-0 space-y-1 whitespace-pre-wrap break-words text-foreground">
              {investigation.summary ? <span className="block">{investigation.summary}</span> : null}
              {investigation.cause ? <span className="block text-muted">{investigation.cause}</span> : null}
              {investigation.error ? <span className="block text-negative">{investigation.error}</span> : null}
            </span>
          </Row>
        ) : null}
        {fix ? (
          <Row label="Fix">
            <Badge tone={fix.state === "merged" ? "success" : fix.state === "failed" || fix.state === "abandoned" ? "danger" : "info"}>
              {[fix.state, fix.outcome].filter(Boolean).join(" · ") || "unknown"}
            </Badge>
            {fix.title ? <span className="min-w-0 break-words text-foreground">{fix.title}</span> : null}
            <Outside href={fix.pull_url}>Pull request</Outside>
          </Row>
        ) : null}
      </dl>
    </div>
  );
}

function Row({ label, children }: { label: string; children: ReactNode }) {
  return (
    <>
      <dt className="text-muted">{label}</dt>
      <dd className="flex min-w-0 flex-wrap items-baseline gap-x-2 gap-y-1">{children}</dd>
    </>
  );
}

function Outside({ href, children }: { href: string | null; children: ReactNode }) {
  if (!href) return null;
  return (
    <a href={href} target="_blank" rel="noreferrer" className="inline-flex items-center gap-1 text-primary hover:underline">
      {children} <ExternalLink className="h-3 w-3" aria-hidden />
    </a>
  );
}

/** Devop isn't connected: a link for fog's operator, which comes back to this very page; the way there for anyone else. */
function ConnectDevop({ noun }: { noun: string }) {
  const connections = useQuery(appConnectionsQuery());
  const link = connectLink(connectionWith(connections.data, "devop"));
  return link ? (
    <p className="text-muted">
      Devop isn't connected.{" "}
      <a className="text-primary hover:underline" href={link}>
        Connect it
      </a>
      , and a {noun} like this one can be handed over from here.
    </p>
  ) : (
    <p className="text-muted">Devop isn't connected. Connect it on Glass's Integrations tab in fog, and a {noun} like this one can be handed over from here.</p>
  );
}
