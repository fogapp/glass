import { useSyncExternalStore } from "react";
import { toast as sonner } from "sonner";
import { Toaster } from "@/fog-ui/fog/toaster";

/**
 * The console's one transient-message surface.
 *
 * Exists because the UI is server-state-driven: a failed mutation refetches
 * the unchanged value and the control quietly snaps back, which reads as a
 * no-op rather than a failure. Queries have LoadingState/ErrorState; this is
 * the mutation-side counterpart, wired once through MutationCache.onError so
 * no individual button has to remember to report bad news.
 *
 * fog-ui's toaster (sonner) draws and announces them; this keeps Glass's
 * small vocabulary in front of it.
 */

// Errors only for now: nothing has ever had good news urgent enough for a
// toast; "info" arrived with remediations — a bulk action that returns
// in 200ms needs one line saying what it did.
export type ToastKind = "error" | "info";

const DISMISS_MS = 6_000;
const MAX_VISIBLE = 4;

/** Imperative, so non-component code (the mutation cache) can speak. */
export const toast = {
  error(message: string) {
    sonner.error(message, { duration: DISMISS_MS });
  },
  info(message: string) {
    sonner(message, { duration: DISMISS_MS });
  },
};

// The theme lives on <html data-theme>, set by useTheme; the toaster follows it.
function subscribe(onChange: () => void) {
  const observer = new MutationObserver(onChange);
  observer.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });
  return () => observer.disconnect();
}
const currentTheme = () => (document.documentElement.dataset.theme === "light" ? "light" : "dark");

export function Toasts() {
  const theme = useSyncExternalStore(subscribe, currentTheme, () => "dark" as const);
  return <Toaster theme={theme} position="bottom-right" visibleToasts={MAX_VISIBLE} closeButton />;
}
