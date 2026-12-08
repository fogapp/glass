import { useState } from "react";
import { describe, expect, it, vi } from "vitest";
import { act, fireEvent, render, screen } from "@testing-library/react";
import { Dialog } from "@/components/ui/Dialog";

describe("Dialog", () => {
  it("is named, focuses its first control, and closes on Escape and the backdrop", async () => {
    const onClose = vi.fn();
    render(
      <Dialog label="Seinfeld" onClose={onClose}>
        <button type="button">Watch</button>
      </Dialog>,
    );
    expect(screen.getByRole("dialog", { name: "Seinfeld" })).toHaveAttribute("aria-modal", "true");
    expect(document.activeElement).toBe(screen.getByRole("button", { name: "Watch" }));
    fireEvent.keyDown(document.activeElement!, { key: "Escape" });
    expect(onClose).toHaveBeenCalledTimes(1);
    // Radix starts listening for a press outside a tick after opening.
    await act(() => new Promise((resolve) => setTimeout(resolve)));
    const backdrop = document.querySelector('[data-slot="dialog-overlay"]')!;
    fireEvent.pointerDown(backdrop);
    fireEvent.click(backdrop);
    expect(onClose).toHaveBeenCalledTimes(2);
  });

  it("hands focus back to the button that opened it", async () => {
    function Opener() {
      const [open, setOpen] = useState(false);
      return (
        <>
          <button type="button" onClick={() => setOpen(true)}>Open</button>
          {open && (
            <Dialog label="Seinfeld" onClose={() => setOpen(false)}>
              <button type="button">Watch</button>
            </Dialog>
          )}
        </>
      );
    }
    render(<Opener />);
    const open = screen.getByRole("button", { name: "Open" });
    open.focus();
    fireEvent.click(open);
    fireEvent.click(screen.getByRole("button", { name: "Close" }));
    await act(() => new Promise((resolve) => setTimeout(resolve)));
    expect(document.activeElement).toBe(open);
  });
});
