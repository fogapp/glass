import { act, render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { Toasts, toast } from "./Toast";

describe("Toasts", () => {
  it("announces an error in the notifications region", async () => {
    render(<Toasts />);

    act(() => toast.error("Couldn't save this dashboard."));

    const message = await screen.findByText("Couldn't save this dashboard.");
    expect(message.closest("[aria-live]")).toHaveAttribute("aria-live", "polite");
    expect(message.closest("[data-sonner-toast]")).toHaveAttribute("data-type", "error");
  });

  it("says what a quick action did", async () => {
    render(<Toasts />);

    act(() => toast.info("Pinned to Overview"));

    const message = await screen.findByText("Pinned to Overview");
    expect(message.closest("[data-sonner-toast]")).not.toHaveAttribute("data-type", "error");
  });

  it("shows no toast until something is said", () => {
    render(<Toasts />);
    expect(document.querySelector("[data-sonner-toast]")).toBeNull();
  });
});
