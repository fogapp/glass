import { useState, type ReactNode } from "react";
import { X } from "lucide-react";
import { Dialog as DialogPrimitive } from "radix-ui";
import { Dialog as DialogRoot, DialogOverlay, DialogPortal, DialogTitle } from "@/fog-ui/ui/dialog";
import { IconButton } from "@/components/ui/IconButton";
import { cn } from "@/lib/cn";

/** Where the panel sits: in the middle (a sheet up from the bottom on a phone), or as a drawer down the right edge. */
const PLACEMENTS = {
  center:
    "inset-x-0 bottom-0 mx-auto max-w-lg rounded-t-[var(--radius-card)] border sm:inset-x-6 sm:top-1/2 sm:bottom-auto sm:-translate-y-1/2 sm:rounded-[var(--radius-card)]",
  right: "inset-y-0 right-0 h-full max-w-xl overflow-y-auto overscroll-contain border-l",
} as const;

export type DialogPlacement = keyof typeof PLACEMENTS;

/**
 * A modal panel on fog-ui's dialog (Radix): named, closed by Escape, the
 * backdrop or its close button, Tab kept inside it, the page behind held
 * still, and focus handed back to where it came from.
 *
 * `placement="right"` makes it a drawer: full height, scrolling inside
 * itself, for one record read beside the list it came from.
 */
export function Dialog({
  label,
  onClose,
  children,
  placement = "center",
  className,
}: {
  label: string;
  onClose: () => void;
  children: ReactNode;
  placement?: DialogPlacement;
  className?: string;
}) {
  const [opener] = useState(openerOf);
  return (
    <DialogRoot open onOpenChange={(open) => !open && onClose()}>
      <DialogPortal>
        {/* Above the page's own floating layers (60); menus and toasts sit higher still. */}
        <DialogOverlay className="z-[70] bg-background/70" />
        <DialogPrimitive.Content
          aria-modal="true"
          aria-describedby={undefined}
          // Escape is the dialog's alone: nothing behind it hears the keystroke.
          onEscapeKeyDown={(event) => {
            event.preventDefault();
            event.stopPropagation();
            onClose();
          }}
          onCloseAutoFocus={(event) => {
            event.preventDefault();
            opener?.focus({ preventScroll: true });
          }}
          className={cn("fixed z-[70] w-full border-border bg-surface p-5 text-foreground shadow-xl outline-none", PLACEMENTS[placement], className)}
        >
          <DialogTitle className="sr-only">{label}</DialogTitle>
          {children}
          {/* Last, so opening the dialog focuses its first control rather than this; drawn in the corner. */}
          <IconButton label="Close" className="absolute right-3 top-3" onClick={onClose}>
            <X className="h-4 w-4" aria-hidden />
          </IconButton>
        </DialogPrimitive.Content>
      </DialogPortal>
    </DialogRoot>
  );
}

/**
 * What had focus as the dialog opened: the button that opened it, as a rule.
 * Radix hands focus back only to its own trigger, so the dialog remembers it.
 * A menu item is gone by the time the dialog closes; for one of those it is
 * the button that opened the menu.
 */
function openerOf(): HTMLElement | null {
  const active = document.activeElement;
  if (!(active instanceof HTMLElement)) return null;
  const menu = active.closest<HTMLElement>("[role=menu][id]");
  return (menu && document.querySelector<HTMLElement>(`[aria-controls="${CSS.escape(menu.id)}"]`)) ?? active;
}
