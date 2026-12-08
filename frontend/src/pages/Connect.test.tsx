import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { api } from "@/api/client";
import { Connect } from "./Connect";

vi.mock("@/api/client", async (original) => ({
  ...(await original<typeof import("@/api/client")>()),
  api: { get: vi.fn(), post: vi.fn(), postForm: vi.fn(), delete: vi.fn() },
}));

let role: "admin" | "member" = "admin";
vi.mock("@/hooks/useAuth", () => ({ useAuth: () => ({ user: { role } }) }));

const waiting = {
  user_code: "BCDF-GHJK", client: "think", device: "msix", app: "think", app_name: null, app_exists: false,
  status: "pending", expires_at: "2026-12-01T07:10:00Z",
};

function renderAt(path: string) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={[path]}>
        <Routes>
          <Route path="/connect" element={<Connect />} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  role = "admin";
  vi.mocked(api.get).mockReset();
  vi.mocked(api.post).mockReset();
});

describe("Connect", () => {
  it("says what's asking, and lets an admin approve it", async () => {
    vi.mocked(api.get).mockResolvedValue(waiting);
    vi.mocked(api.post).mockResolvedValue({ ...waiting, status: "approved" });
    renderAt("/connect?code=BCDF-GHJK");

    expect(await screen.findByText(/wants to report to Glass as a new app, think/)).toBeInTheDocument();
    expect(api.get).toHaveBeenCalledWith("/device_authorizations/BCDF-GHJK");
    fireEvent.click(screen.getByRole("button", { name: "Approve" }));
    expect(await screen.findByText(/Connected\. think on msix has its key/)).toBeInTheDocument();
    expect(api.post).toHaveBeenCalledWith("/device_authorizations/BCDF-GHJK/approve", {});
  });

  it("asks for the code when the link didn't carry one", async () => {
    vi.mocked(api.get).mockResolvedValue(waiting);
    renderAt("/connect");
    fireEvent.change(screen.getByLabelText("Code"), { target: { value: "bcdf-ghjk" } });
    fireEvent.click(screen.getByRole("button", { name: "Continue" }));
    expect(await screen.findByText(/wants to report to Glass/)).toBeInTheDocument();
    expect(api.get).toHaveBeenCalledWith("/device_authorizations/BCDF-GHJK");
  });

  it("is an admin's to decide", () => {
    role = "member";
    renderAt("/connect?code=BCDF-GHJK");
    expect(screen.getByText(/Only an admin can let a machine report/)).toBeInTheDocument();
    expect(api.get).not.toHaveBeenCalled();
  });
});
