/**
 * True while a key press belongs to a text field (or carries a modifier), or
 * to an open menu, popover or dialog (a typed letter in a menu picks an
 * item), not to the page's shortcuts.
 */
export function isTyping(event: KeyboardEvent): boolean {
  const target = event.target as HTMLElement | null;
  if (!target) return false;
  const tag = target.tagName;
  if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || target.isContentEditable || event.metaKey || event.ctrlKey || event.altKey) return true;
  return typeof target.closest === "function" && target.closest("[role=menu], [role=dialog], [role=alertdialog]") !== null;
}
