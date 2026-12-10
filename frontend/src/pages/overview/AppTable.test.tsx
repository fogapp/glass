import { describe, expect, it, vi } from "vitest";
import { fireEvent, render, screen, within } from "@testing-library/react";
import { AppTable, type AppRow } from "@/pages/overview/AppTable";
import { TRAFFIC, type Tile } from "@/pages/overview/lenses";
import type { App } from "@/types";

const app = (slug: string) => ({ slug, name: slug, kinds: ["request"], reporting: true, release: "abc1234", color_slot: 1 }) as unknown as App;
const tile = (figures: [string, number][]): Tile => ({
  figures: figures.map(([label, amount]) => ({ label, amount, value: String(amount) })),
  primary: { label: "requests per second", values: [1, 2] },
  secondary: { label: "p95 request time", values: [3, 4] },
});

const ROWS: AppRow[] = [
  { app: app("hook"), tile: tile([["req/s", 2], ["errors", 0.5]]), deploys: 1 },
  { app: app("aio"), tile: tile([["runs", 9], ["errors", 0.1]]), deploys: 0 },
  { app: app("quiet"), tile: null, deploys: 0 },
];

const appsInOrder = () => screen.getAllByRole("row").slice(1).map((row) => within(row).getAllByRole("cell")[0]!.textContent);

describe("the Overview's apps as a table", () => {
  it("gives every figure some tile carries a column, and a dash where an app has none", () => {
    render(<AppTable lens={TRAFFIC} rows={ROWS} onOpen={() => {}} />);
    expect(screen.getAllByRole("columnheader").map((header) => header.textContent)).toEqual(["App", "Release", "req/s", "errors", "runs", "Trend", "Deploys"]);
    const aio = within(screen.getAllByRole("row")[2]!).getAllByRole("cell");
    expect(aio[2]!.textContent).toBe("—");
    expect(aio[4]!.textContent).toBe("9");
  });

  it("sorts by a figure's number, an app without it last, and opens the app a row is", () => {
    const onOpen = vi.fn();
    render(<AppTable lens={TRAFFIC} rows={ROWS} onOpen={onOpen} />);
    expect(appsInOrder()).toEqual(["hook", "aio", "quiet"]);
    fireEvent.click(within(screen.getByRole("columnheader", { name: /errors/ })).getByRole("button"));
    expect(appsInOrder()).toEqual(["hook", "aio", "quiet"]);
    fireEvent.click(within(screen.getByRole("columnheader", { name: /errors/ })).getByRole("button"));
    expect(appsInOrder()).toEqual(["aio", "hook", "quiet"]);
    fireEvent.click(screen.getByText("aio"));
    expect(onOpen).toHaveBeenCalledWith(ROWS[1]!.app);
  });
});
