import { cn } from "@/lib/cn";

/**
 * The mark beside the name: Glass's brushed pane with its glint, alone on
 * the surface. Which drawing — the one coloured for dark surfaces or for
 * light — is the `--brand-mark` token's to say (index.css), so this never
 * branches on theme. The drawing leaves room around the pane for its
 * spatter; it is scaled up here so the pane itself fills the box.
 * Decorative: the word "Glass" beside it, or the link's label, names it.
 */
export function BrandMark({ className }: { className?: string }) {
  return (
    <span
      aria-hidden
      className={cn(
        "block h-6 w-6 shrink-0 bg-(image:--brand-mark) bg-size-[145%] bg-center bg-no-repeat",
        className,
      )}
    />
  );
}
