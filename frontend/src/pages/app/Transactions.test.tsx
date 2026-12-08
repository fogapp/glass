import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen, within } from "@testing-library/react";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { api } from "@/api/client";
import { ScopeProvider } from "@/lib/scope";
import { TransactionsTab } from "./Transactions";
import type { App, TableResult } from "@/types";

vi.mock("@/api/client", async (original) => ({
  ...(await original<typeof import("@/api/client")>()),
  api: { get: vi.fn(), post: vi.fn(), put: vi.fn(), delete: vi.fn() },
}));

const app = { slug: "hook", name: "Hook" } as App;

const answer: TableResult = {
  shape: "table",
  from: 0,
  to: 1,
  columns: [],
  rows: [
    { name: "GET /a", count: 10, rate: 1, "p50(duration)": 5, "p95(duration)": 9, error_rate: 0, "sum(duration)": 50, "avg(db)": 1 },
    { name: "GET /b", count: 30, rate: 3, "p50(duration)": 2, "p95(duration)": 4, error_rate: 0, "sum(duration)": 60, "avg(db)": 1 },
  ],
};

function Where() {
  const location = useLocation();
  return <p data-testid="where">{location.pathname}</p>;
}

function renderTab() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={["/apps/hook"]}>
        <ScopeProvider>
          <Routes>
            <Route path="/apps/hook" element={<TransactionsTab app={app} kind="request" />} />
            <Route path="*" element={<Where />} />
          </Routes>
        </ScopeProvider>
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

const names = () => within(screen.getByRole("table")).getAllByRole("row").slice(1).map((row) => row.textContent?.match(/GET \/\w/)?.[0]);

describe("TransactionsTab", () => {
  beforeEach(() => {
    vi.mocked(api.post).mockReset();
    vi.mocked(api.post).mockResolvedValue(answer);
  });

  it("opens an endpoint's page from its row", async () => {
    renderTab();
    fireEvent.click(await screen.findByText("GET /a"));
    expect(screen.getByTestId("where")).toHaveTextContent("/apps/hook/endpoints/GET%20%2Fa");
  });

  it("sorts a figure biggest first on the first click", async () => {
    renderTab();
    await screen.findByText("GET /a");
    expect(names()).toEqual(["GET /b", "GET /a"]);
    fireEvent.click(screen.getByRole("button", { name: /p95/ }));
    expect(names()).toEqual(["GET /a", "GET /b"]);
  });
});
