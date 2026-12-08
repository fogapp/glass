import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { api } from "@/api/client";
import { PinButton } from "./PinButton";
import type { ExploreState } from "@/lib/explore";

vi.mock("@/api/client", async (original) => ({
  ...(await original<typeof import("@/api/client")>()),
  api: { get: vi.fn(), post: vi.fn(), put: vi.fn(), delete: vi.fn() },
}));

const state = { source: "logs", shape: "timeseries", filter: "", compute: [], group_by: [] } as unknown as ExploreState;

function renderPin() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <PinButton state={state} limit={10} />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

const open = () => fireEvent.pointerDown(screen.getByRole("button", { name: "Pin to dashboard" }), { button: 0, ctrlKey: false, pointerType: "mouse" });

describe("PinButton", () => {
  beforeEach(() => {
    vi.mocked(api.get).mockReset();
    vi.mocked(api.post).mockReset();
  });

  it("lists the dashboards and pins to the one chosen", async () => {
    vi.mocked(api.get).mockResolvedValue([
      { id: "d1", name: "Fleet" },
      { id: "d2", name: "Hook" },
    ]);
    vi.mocked(api.post).mockResolvedValue({ id: "d2", name: "Hook" });
    renderPin();
    open();
    const item = await screen.findByRole("menuitem", { name: "Hook" });
    expect(screen.getByRole("menuitem", { name: "Fleet" })).toBeInTheDocument();
    fireEvent.click(item);
    expect(screen.queryByRole("menu")).toBeNull();
    await waitFor(() => expect(api.post).toHaveBeenCalledWith("/dashboards/d2/widgets", expect.objectContaining({ widget: expect.objectContaining({ w: 4, h: 6 }) })));
  });

  it("offers to create a dashboard when there are none", async () => {
    vi.mocked(api.get).mockResolvedValue([]);
    renderPin();
    open();
    await waitFor(() => expect(screen.getByRole("menuitem", { name: "Create one" })).toHaveAttribute("href", expect.stringMatching(/^\/dashboards/)));
  });
});
