import { queryOptions } from "@tanstack/react-query";
import { api } from "@/api/client";
import { keys } from "@/lib/queryKeys";

/**
 * Another app on this fog on one end of a connection with Glass
 * (AppConnectionSerializer; fog's GET /app/v1/integrations). `role` is the
 * other app's part: "consumer" when it can report to Glass, "provider" when
 * Glass wants it. `title` is its name as people know it, when fog's catalog
 * has one. `connect_url` is the page in fog that connects the two, there
 * only when the person looking is fog's operator and could use it.
 */
export interface AppConnection {
  app: string;
  title: string | null;
  role: "provider" | "consumer";
  installed: boolean;
  state: "available" | "pending" | "connected";
  incomplete: boolean;
  consent: boolean;
  restarts: boolean;
  problem: string | null;
  connect_url: string | null;
}

/** The other fog apps on either end of a connection with Glass; empty outside fog. */
export const appConnectionsQuery = () =>
  queryOptions({
    queryKey: keys.appConnections.all,
    queryFn: () => api.get<AppConnection[]>("/app_connections"),
    staleTime: 60_000,
  });

/** Glass's connection with an app it wants. */
export function connectionWith(list: AppConnection[] | undefined, app: string) {
  return Array.isArray(list) ? list.find((c) => c.app === app && c.role === "provider") : undefined;
}

/** The apps that could report to Glass and aren't connected to it yet. */
export function notReporting(list: AppConnection[] | undefined): AppConnection[] {
  return Array.isArray(list) ? list.filter((c) => c.role === "consumer" && c.state === "available") : [];
}

/** What to call an app: its name as people know it, or fog's name for it. */
export const appTitle = (connection: AppConnection) => connection.title ?? connection.app;

/**
 * The link into fog that connects the two and comes back to `returnTo`
 * (this page, unless told another); nothing when this person can't. fog
 * takes the way back as return_to (fog:docs/integrations-contract.md, "The
 * link"). fog-ui's fog-integration-link does the same: use it once Glass is
 * on a fog-ui that has it.
 */
export function connectLink(connection: AppConnection | undefined, returnTo: string = window.location.href): string | undefined {
  if (!connection?.connect_url) return undefined;
  if (!returnTo) return connection.connect_url;
  const sep = connection.connect_url.includes("?") ? "&" : "?";
  return `${connection.connect_url}${sep}return_to=${encodeURIComponent(returnTo)}`;
}
