import { useState } from "react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter, useLocation } from "react-router-dom";
import { describe, expect, it, vi } from "vitest";
import { api } from "@/api/client";
import { ScopeProvider } from "@/lib/scope";
import { CommandPalette } from "./CommandPalette";

vi.mock("@/api/client", async (original) => ({
  ...(await original<typeof import("@/api/client")>()),
  api: { get: vi.fn() },
}));

function Where() {
  const { pathname, search } = useLocation();
  return <p data-testid="where">{pathname + search}</p>;
}

function Harness() {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button type="button" onClick={() => setOpen(true)}>
        open
      </button>
      <CommandPalette open={open} onClose={() => setOpen(false)} />
    </>
  );
}

function renderPalette() {
  vi.mocked(api.get).mockResolvedValue([{ slug: "hook", name: "Hook" }]);
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={["/"]}>
        <ScopeProvider>
          <Harness />
          <Where />
        </ScopeProvider>
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

describe("CommandPalette", () => {
  it("ranks Glass's commands as typed and runs the highlighted one on Enter", async () => {
    renderPalette();
    const opener = screen.getByRole("button", { name: "open" });
    opener.focus();
    fireEvent.click(opener);
    const field = screen.getByRole("combobox");
    await waitFor(() => expect(field).toHaveFocus());

    fireEvent.change(field, { target: { value: "scope hook" } });
    const first = await screen.findByRole("option", { name: /Scope to Hook/ });
    expect(screen.getAllByRole("option")[0]).toBe(first);
    expect(first).toHaveAttribute("aria-selected", "true");
    fireEvent.keyDown(field, { key: "Enter" });

    expect(screen.getByTestId("where").textContent).toContain("app=hook");
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    await waitFor(() => expect(opener).toHaveFocus());
  });

  it("says when nothing matches, and closes on Escape", async () => {
    renderPalette();
    fireEvent.click(screen.getByRole("button", { name: "open" }));
    fireEvent.change(screen.getByRole("combobox"), { target: { value: "zzzz" } });
    expect(screen.getByText("Nothing matches")).toBeInTheDocument();
    fireEvent.keyDown(screen.getByRole("combobox"), { key: "Escape" });
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  });
});
