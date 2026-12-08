import { useState, type FormEvent } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useSearchParams } from "react-router-dom";
import { api, apiErrorMessage } from "@/api/client";
import { useAuth } from "@/hooks/useAuth";
import { PageBody } from "@/components/layout/PageBody";
import { Button } from "@/components/ui/Button";
import { Card, CardBody } from "@/components/ui/Card";
import { FormError } from "@/components/ui/Form";
import { Input } from "@/components/ui/Input";
import { LoadingState } from "@/components/ui/PageState";

/** A machine asking to report, as /api/v1/device_authorizations/:code shows it. */
interface DeviceAuthorization {
  user_code: string;
  client: string;
  device: string;
  app: string;
  app_name: string | null;
  app_exists: boolean;
  status: "pending" | "approved" | "denied" | "redeemed" | "expired";
  expires_at: string;
}

/**
 * /connect — where a machine sends a person to let it report: `think glass
 * connect` on a Mac opens this page with its code. Approving mints nothing
 * here; the machine collects a key of its own, named for it, which is
 * revoked from Settings › Apps like any other.
 */
export function Connect() {
  const [params, setParams] = useSearchParams();
  const code = params.get("code") ?? "";
  return (
    <PageBody className="flex justify-center">
      <Card className="w-full max-w-md">
        <CardBody className="space-y-4">
          <h1 className="text-base font-semibold text-foreground">Connect a machine</h1>
          {code ? <Decide code={code} /> : <AskForCode onCode={(typed) => setParams({ code: typed })} />}
        </CardBody>
      </Card>
    </PageBody>
  );
}

function AskForCode({ onCode }: { onCode: (code: string) => void }) {
  const [typed, setTyped] = useState("");
  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (typed.trim()) onCode(typed.trim().toUpperCase());
  };
  return (
    <form onSubmit={submit} className="space-y-3">
      <p className="text-sm text-muted">Type the code the machine shows, like BCDF-GHJK.</p>
      <Input id="device-code" label="Code" value={typed} onChange={(event) => setTyped(event.target.value)} placeholder="BCDF-GHJK" autoFocus autoComplete="off" />
      <Button type="submit" className="w-full">
        Continue
      </Button>
    </form>
  );
}

function Decide({ code }: { code: string }) {
  const { user } = useAuth();
  const admin = user?.role === "admin";
  const client = useQueryClient();
  const queryKey = ["device_authorizations", code];
  const asking = useQuery({ queryKey, queryFn: () => api.get<DeviceAuthorization>(`/device_authorizations/${encodeURIComponent(code)}`), retry: false, enabled: admin });
  const decide = useMutation({
    mutationFn: (verdict: "approve" | "deny") => api.post<DeviceAuthorization>(`/device_authorizations/${encodeURIComponent(code)}/${verdict}`, {}),
    onSuccess: (decided) => client.setQueryData(queryKey, decided),
  });

  if (!admin) {
    return <p className="text-sm text-muted">Only an admin can let a machine report to Glass. Ask one to open this page.</p>;
  }
  if (asking.isPending) return <LoadingState label="Finding the machine…" />;
  if (asking.isError) return <FormError message={apiErrorMessage(asking.error, "Couldn't find that code.")} />;

  const d = asking.data;
  const target = d.app_exists ? `the app ${d.app_name ?? d.app}` : `a new app, ${d.app}`;
  switch (d.status) {
    case "approved":
    case "redeemed":
      return <p className="text-sm text-foreground">Connected. {d.client} on {d.device} has its key; you can close this tab.</p>;
    case "denied":
      return <p className="text-sm text-foreground">Turned down. {d.client} on {d.device} won't report.</p>;
    case "expired":
      return <p className="text-sm text-muted">This code has expired. Start again on {d.device}.</p>;
  }
  return (
    <div className="space-y-4">
      <p className="text-sm text-foreground">
        <strong>{d.client}</strong> on <strong>{d.device}</strong> wants to report to Glass as {target}.
      </p>
      <p className="text-sm text-muted">
        Check that {d.device} shows <span className="font-mono text-foreground">{d.user_code}</span>. Approving gives it an ingest key of its own, named
        “{d.client} on {d.device}”, which can report for {d.app} and read nothing. Revoke it in Settings › Apps.
      </p>
      <div className="flex gap-2">
        <Button onClick={() => decide.mutate("approve")} disabled={decide.isPending} className="flex-1">
          Approve
        </Button>
        <Button variant="ghost" onClick={() => decide.mutate("deny")} disabled={decide.isPending}>
          Turn down
        </Button>
      </div>
      <FormError message={decide.isError ? apiErrorMessage(decide.error, "Couldn't save that.") : null} />
    </div>
  );
}
