import { useState } from "react";
import { describe, expect, it, vi } from "vitest";
import { act, fireEvent, render, screen } from "@testing-library/react";
import { Sheet } from "./Sheet";

const tick = () => act(() => new Promise((resolve) => setTimeout(resolve)));

describe("Sheet", () => {
  it("renders nothing while closed and a labelled dialog while open", () => {
    const { rerender } = render(
      <Sheet open={false} onClose={() => {}} title="Want it">
        body
      </Sheet>,
    );
    expect(screen.queryByRole("dialog")).toBeNull();

    rerender(
      <Sheet open onClose={() => {}} title="Want it" description="Choose a profile.">
        body
      </Sheet>,
    );
    const dialog = screen.getByRole("dialog", { name: "Want it", description: "Choose a profile." });
    expect(dialog).toHaveAttribute("aria-modal", "true");
    expect(dialog).toHaveFocus();
  });

  it("closes on Escape, the close button and the backdrop", async () => {
    const onClose = vi.fn();
    render(
      <Sheet open onClose={onClose} title="Want it">
        body
      </Sheet>,
    );
    fireEvent.keyDown(document.activeElement!, { key: "Escape" });
    fireEvent.click(screen.getByRole("button", { name: "Close" }));
    // Radix starts listening for a press outside a tick after opening.
    await tick();
    const backdrop = document.querySelector('[data-slot="dialog-overlay"]')!;
    fireEvent.pointerDown(backdrop);
    fireEvent.click(backdrop);
    expect(onClose).toHaveBeenCalledTimes(3);
  });

  it("hands focus back to the button that opened it", async () => {
    function Opener() {
      const [open, setOpen] = useState(false);
      return (
        <>
          <button type="button" onClick={() => setOpen(true)}>Want it</button>
          <Sheet open={open} onClose={() => setOpen(false)} title="Want it">
            body
          </Sheet>
        </>
      );
    }
    render(<Opener />);
    const opener = screen.getByRole("button", { name: "Want it" });
    opener.focus();
    fireEvent.click(opener);
    fireEvent.click(screen.getByRole("button", { name: "Close" }));
    await tick();
    expect(document.activeElement).toBe(opener);
  });
});
