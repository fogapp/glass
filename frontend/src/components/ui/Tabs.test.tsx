import { useState } from "react";
import { describe, expect, it, vi } from "vitest";
import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { TabList, TabNav, TabPanel, Tabs } from "./Tabs";

const LENSES = [
  { key: "traffic", label: "Traffic" },
  { key: "errors", label: "Errors" },
  { key: "jobs", label: "Background jobs" },
] as const;
type Key = (typeof LENSES)[number]["key"];

/** Radix switches a tab on the press, as a mouse does, not on the click. */
function press(tab: HTMLElement) {
  fireEvent.mouseDown(tab, { button: 0, ctrlKey: false });
}

function Section({ start = "traffic", onChange = () => {} }: { start?: Key; onChange?: (key: Key) => void }) {
  const [active, setActive] = useState<Key>(start);
  return (
    <Tabs
      active={active}
      onChange={(key) => {
        setActive(key);
        onChange(key);
      }}
    >
      <TabList tabs={LENSES} active={active} label="What the app tiles show" />
      <TabPanel value={active}>The {active} panel</TabPanel>
    </Tabs>
  );
}

describe("Tabs", () => {
  it("marks the active tab, switches on a press, and labels the panel by its tab", () => {
    const onChange = vi.fn();
    render(<Section onChange={onChange} />);

    expect(screen.getByRole("tab", { name: "Traffic" })).toHaveAttribute("aria-selected", "true");
    press(screen.getByRole("tab", { name: "Background jobs" }));
    expect(onChange).toHaveBeenCalledWith("jobs");
    expect(screen.getByRole("tabpanel", { name: "Background jobs" })).toHaveTextContent("The jobs panel");
  });

  it("moves with arrow keys, switching as it goes, and wraps at the ends", async () => {
    const onChange = vi.fn();
    render(<Section onChange={onChange} />);
    const traffic = screen.getByRole("tab", { name: "Traffic" });
    traffic.focus();

    fireEvent.keyDown(traffic, { key: "ArrowLeft" });
    await waitFor(() => expect(screen.getByRole("tab", { name: "Background jobs" })).toHaveFocus());
    expect(onChange).toHaveBeenLastCalledWith("jobs");
  });

  it("is one stop in the tab order, landing on the active tab", async () => {
    render(<Section start="errors" />);

    expect(screen.getByRole("tab", { name: "Traffic" })).toHaveAttribute("tabindex", "-1");
    screen.getByRole("tablist").focus();
    await waitFor(() => expect(screen.getByRole("tab", { name: "Errors" })).toHaveFocus());
  });
});

describe("TabNav", () => {
  it("is links in a nav that keep the scope, the current page marked", () => {
    render(
      <MemoryRouter initialEntries={["/apps/hook/jobs?range=-1h"]}>
        <TabNav
          label="App sections"
          active="jobs"
          tabs={[
            { key: "overview", label: "Overview", to: "/apps/hook" },
            { key: "jobs", label: "Jobs", to: "/apps/hook/jobs" },
          ]}
        />
      </MemoryRouter>,
    );
    expect(screen.getByRole("navigation", { name: "App sections" })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Jobs" })).toHaveAttribute("aria-current", "page");
    expect(screen.getByRole("link", { name: "Overview" })).toHaveAttribute("href", "/apps/hook?range=-1h");
    expect(screen.queryByRole("tab")).not.toBeInTheDocument();
  });
});
