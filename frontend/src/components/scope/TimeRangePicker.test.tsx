import { act, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter, useLocation } from "react-router-dom";
import { describe, expect, it } from "vitest";
import { ScopeProvider } from "@/lib/scope";
import { TimeRangePicker } from "./TimeRangePicker";

const tick = () => act(() => new Promise((resolve) => setTimeout(resolve)));

function Search() {
  return <p data-testid="search">{useLocation().search}</p>;
}

function renderPicker() {
  return render(
    <MemoryRouter initialEntries={["/logs"]}>
      <ScopeProvider>
        <TimeRangePicker />
        <Search />
      </ScopeProvider>
    </MemoryRouter>,
  );
}

const trigger = () => screen.getByRole("button", { name: "Last 3 hours" });

describe("TimeRangePicker", () => {
  it("opens a popover of presets on click, and a preset closes it", async () => {
    renderPicker();
    const button = trigger();
    expect(button).toHaveAttribute("aria-haspopup", "dialog");
    fireEvent.click(button);
    const panel = screen.getByRole("dialog", { name: "Time range" });
    expect(button).toHaveAttribute("aria-expanded", "true");
    fireEvent.click(screen.getByRole("button", { name: "Last 7 days" }));
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(panel).not.toBeInTheDocument();
    expect(screen.getByTestId("search").textContent).toContain("range=7d");
  });

  it("opens on t, closes on Escape, and ignores page shortcuts typed inside it", async () => {
    renderPicker();
    fireEvent.keyDown(document.body, { key: "t" });
    const panel = screen.getByRole("dialog", { name: "Time range" });
    await tick();
    // A `t` from inside the panel belongs to the panel, not the page.
    fireEvent.keyDown(panel, { key: "t" });
    expect(screen.getByRole("dialog", { name: "Time range" })).toBeInTheDocument();
    fireEvent.keyDown(panel, { key: "Escape" });
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  });
});
