import { type FormEvent } from "react";
import { useQuery } from "@tanstack/react-query";
import { api } from "@/api/client";
import { useDraft } from "@/hooks/useDraft";
import { useFormMutation } from "@/hooks/useFormMutation";
import { appConnectionsQuery, connectLink, connectionWith } from "@/lib/appConnections";
import { keys } from "@/lib/queryKeys";
import { ButtonLink } from "@/components/ui/Button";
import { FormError, FormFooter } from "@/components/ui/Form";
import { QueryState } from "@/components/ui/PageState";
import { SectionHeader } from "@/components/ui/SectionHeader";
import { Select } from "@/components/ui/Select";
import { useSettings } from "@/components/settings/Notifications";
import type { Settings } from "@/types";

/**
 * Settings › Triage: the embedding model think places Triage's problems
 * with, so the same one said in other words is found in more than one app.
 */
export function TriageSettings() {
  const settings = useSettings();
  return (
    <QueryState query={settings} errorMessage="Couldn't load settings.">
      {(data) => <EmbeddingForm settings={data} />}
    </QueryState>
  );
}

const DESCRIPTION =
  "Triage compares what goes wrong in each app with every other app — the same error line, the same failing model, the same last words of a failed deploy — " +
  "and with what Devop already fixed elsewhere. Word for word it needs no model; with one, think places problems said in other words together " +
  "(a Ruby app's “Connection refused” and a Node app's ECONNREFUSED). Only a background job asks it, every ten minutes.";

function EmbeddingForm({ settings }: { settings: Settings }) {
  const connected = settings.triage.think_connected;
  const models = useQuery({
    queryKey: keys.settings.thinkModels(),
    queryFn: () => api.get<{ models: string[] }>("/app_setting/think_models"),
    enabled: connected,
    retry: false,
  });
  const { draft, set } = useDraft({ model: settings.triage.embedding_model ?? "" });
  const save = useFormMutation<Settings, void>({
    mutationFn: () => api.patch<Settings>("/app_setting", { triage_embedding_model: draft.model }),
    meta: { invalidates: [keys.settings.all] },
    fallback: "Couldn't save.",
  });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    save.mutate();
  };
  const offered = models.data?.models ?? [];
  // A model chosen before that think no longer lists stays visible, so saving does not drop it silently.
  const options = draft.model && !offered.includes(draft.model) ? [draft.model, ...offered] : offered;
  return (
    <form onSubmit={submit} className="max-w-xl space-y-4">
      <SectionHeader title="Problems across apps" description={DESCRIPTION} />
      {connected ? (
        <Select
          label="Embedding model"
          name="embedding_model"
          value={draft.model}
          onChange={(event) => set("model", event.target.value)}
          hint={models.isError ? "think didn't list its models — try again shortly." : "One of think's embedding models. None: match problems word for word."}
        >
          <option value="">None</option>
          {options.map((model) => (
            <option key={model} value={model}>
              {model}
            </option>
          ))}
        </Select>
      ) : (
        <ConnectThink />
      )}
      <FormError message={save.errorMessage} />
      {connected ? <FormFooter label="Save" pending={save.isPending} /> : null}
    </form>
  );
}

/** think isn't connected: a Connect for fog's operator, the way there for anyone else. */
function ConnectThink() {
  const connections = useQuery(appConnectionsQuery());
  const think = connectionWith(connections.data, "think");
  const link = connectLink(think);
  if (!link) {
    return (
      <p className="text-sm text-muted">
        {think?.problem
          ? `${think.problem}. Until then Triage matches problems word for word.`
          : "Connect think on Glass's Integrations tab in fog to choose a model. Until then Triage matches problems word for word."}
      </p>
    );
  }
  return (
    <div className="space-y-3">
      <p className="text-sm text-muted">
        Connect think to choose a model. fog sets it up and redeploys Glass{think?.restarts ? ", which stops for a moment" : ""}. Until then Triage
        matches problems word for word.
      </p>
      <ButtonLink href={link} size="sm">
        Connect think
      </ButtonLink>
    </div>
  );
}
