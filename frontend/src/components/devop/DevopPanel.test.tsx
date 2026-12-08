import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { api } from "@/api/client";
import type { DevopHandover, DevopSubmission } from "@/types";
import { DevopPanel } from "./DevopPanel";

vi.mock("@/api/client", async (original) => ({
  ...(await original<typeof import("@/api/client")>()),
  api: { get: vi.fn(), put: vi.fn(), delete: vi.fn() },
}));

let role: "member" | "guest" = "member";
vi.mock("@/hooks/useAuth", () => ({ useAuth: () => ({ user: { role } }) }));

const issue = (state: string): NonNullable<DevopSubmission["issue"]> => ({
  url: "https://devop.example/issues/i1",
  state,
  muted: false,
  investigation: { status: "running", error: null, finished_at: null, summary: null, cause: null, classification: null, confidence: null },
  fix: null,
});

const answer = (submission: DevopSubmission | null): DevopHandover => ({ connected: true, key: "triage:e20e2d37f62cd0360791af024e805d07", submission });

const watched = (state: string): DevopSubmission => ({
  state: "watched", severity: "critical", submitted_at: null, last_submitted_at: null, withdrawn_at: null, issue: issue(state),
});

function renderPanel() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <DevopPanel queryKey={["devop", "finding", "x"]} path="/triage/x/devop" send={() => api.put("/triage/x/devop")} subtitle="hand this finding over" noun="finding" sends="Devop gets this finding." />
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  role = "member";
  vi.mocked(api.get).mockReset();
});

describe("DevopPanel", () => {
  it("shows the issue Devop keeps for a finding it found itself, with its link, and offers no hand-over", async () => {
    vi.mocked(api.get).mockResolvedValue(answer(watched("open")));
    renderPanel();
    expect(await screen.findByText(/Devop found this finding itself/)).toBeInTheDocument();
    expect(screen.getByText("Devop is already tracking this finding")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /Open in Devop/ })).toHaveAttribute("href", "https://devop.example/issues/i1");
    expect(screen.getByText("investigating")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Send/ })).toBeNull();
    expect(screen.queryByRole("button", { name: /Withdraw/ })).toBeNull();
  });

  it("offers it again once Devop's own issue has resolved", async () => {
    vi.mocked(api.get).mockResolvedValue(answer(watched("resolved")));
    renderPanel();
    expect(await screen.findByText(/has since seen it go/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Send to Devop/ })).toBeInTheDocument();
  });

  it("offers a finding Devop doesn't have — to anyone but a guest", async () => {
    vi.mocked(api.get).mockResolvedValue(answer(null));
    const { unmount } = renderPanel();
    expect(await screen.findByRole("button", { name: /Send to Devop/ })).toBeInTheDocument();
    expect(screen.getByText(/Devop gets this finding\./)).toBeInTheDocument();
    unmount();

    role = "guest";
    renderPanel();
    expect(await screen.findByText(/Devop gets this finding\./)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Send/ })).toBeNull();
  });
});
