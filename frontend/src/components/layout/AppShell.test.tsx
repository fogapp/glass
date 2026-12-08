import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen, within } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { api } from "@/api/client";
import { AppShell } from "./AppShell";

vi.mock("@/api/client", async (original) => ({
  ...(await original<typeof import("@/api/client")>()),
  api: { get: vi.fn(), post: vi.fn(), put: vi.fn(), delete: vi.fn() },
}));
vi.mock("@/hooks/useAuth", () => ({
  useAuth: () => ({ user: { id: "u", name: "Ada Lovelace", email: "ada@example.com" }, signOut: vi.fn() }),
}));

function renderShell(path = "/logs") {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={[path]}>
        <Routes>
          <Route element={<AppShell />}>
            <Route path="*" element={<p>page</p>} />
          </Route>
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

const sidebar = () => document.querySelector('[data-slot="sidebar"]');

describe("AppShell's sidebar", () => {
  beforeEach(() => {
    document.cookie = "sidebar_state=; max-age=0; path=/";
    vi.mocked(api.get).mockReset().mockResolvedValue([]);
  });

  it("starts folded to its icons, leaving the canvas the width", () => {
    renderShell();
    expect(sidebar()).toHaveAttribute("data-state", "collapsed");
    fireEvent.click(screen.getByRole("button", { name: "Expand sidebar" }));
    expect(sidebar()).toHaveAttribute("data-state", "expanded");
    expect(document.cookie).toContain("sidebar_state=true");
  });

  it("lists the sections, with Settings on the dock's cog", () => {
    renderShell();
    const sections = within(screen.getByRole("navigation", { name: "Sections" }));
    expect(sections.getByRole("link", { name: "Logs" })).toHaveAttribute("data-active", "true");
    expect(sections.queryByRole("link", { name: "Settings" })).toBeNull();
    expect(screen.getByRole("link", { name: "Settings" })).toHaveAttribute("href", expect.stringMatching(/^\/settings/));
    expect(screen.getByRole("button", { name: "Account: Ada Lovelace" })).toBeInTheDocument();
  });
});
