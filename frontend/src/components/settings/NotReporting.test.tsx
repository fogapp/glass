import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { api } from "@/api/client";
import { NotReporting } from "@/components/settings/NotReporting";
import type { AppConnection } from "@/lib/appConnections";

const back = `&return_to=${encodeURIComponent(window.location.href)}`;

function connection(over: Partial<AppConnection>): AppConnection {
  return { app: "immich", title: "Immich", role: "consumer", installed: true, state: "available", incomplete: false, consent: false,
    restarts: false, problem: null, connect_url: null, ...over };
}

function show(connections: AppConnection[]) {
  vi.spyOn(api, "get").mockResolvedValue(connections as never);
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(<QueryClientProvider client={client}><NotReporting /></QueryClientProvider>);
}

describe("Settings › Apps › Not reporting yet", () => {
  afterEach(() => vi.restoreAllMocks());

  it("lists the apps that could report and links fog's operator to connect each, back to this page", async () => {
    const link = "https://fog.home.test/apps/immich/integrations?connect=glass";
    show([
      connection({ connect_url: link, restarts: true }),
      connection({ app: "newtab", title: null, problem: "glass is not running" }),
      connection({ app: "hook", title: "Hook", state: "connected" }),
      connection({ app: "think", title: "Think", role: "provider" }),
    ]);
    expect(await screen.findByRole("link", { name: "Connect Immich" })).toHaveAttribute("href", link + back);
    expect(screen.getByText("Immich stops for a moment while it redeploys.")).toBeInTheDocument();
    expect(screen.getByText("newtab")).toBeInTheDocument();
    expect(screen.getByText("glass is not running")).toBeInTheDocument();
    expect(screen.queryByText("Hook")).toBeNull();
    expect(screen.queryByText("Think")).toBeNull();
    expect(screen.getAllByRole("link")).toHaveLength(1);
  });

  it("tells anyone who isn't fog's operator where it is done", async () => {
    show([connection({})]);
    expect(await screen.findByText(/on the app's Integrations tab in fog/)).toBeInTheDocument();
    expect(screen.queryByRole("link")).toBeNull();
  });

  it("shows nothing when every app reports, or outside fog", async () => {
    const { container } = show([connection({ state: "connected" })]);
    await waitFor(() => expect(api.get).toHaveBeenCalled());
    expect(container.innerHTML).toBe("");
  });
});
