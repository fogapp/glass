import { useEffect, useRef, type ReactNode } from "react";
import { Tabs as TabsRoot, TabsContent, TabsList, TabsTrigger } from "@/fog-ui/ui/tabs";
import { ScopedLink } from "@/components/scope/ScopedLink";
import { cn } from "@/lib/cn";

export interface TabDescriptor<K extends string> {
  key: K;
  label: string;
}

/**
 * Tabs across the top of a page section: the strip (TabList) and the active
 * tab's panel (TabPanel), inside one Tabs. fog-ui's tabs (Radix) give the
 * strip its semantics — one stop in the Tab order, arrows move between tabs
 * and switch as they go, each panel labelled by its tab. The page still
 * decides what each tab shows and where the value lives (state, ?lens=).
 */
export function Tabs<K extends string>({
  active,
  onChange,
  children,
  className,
}: {
  active: K;
  onChange: (key: K) => void;
  children: ReactNode;
  className?: string;
}) {
  return (
    <TabsRoot value={active} onValueChange={(key) => onChange(key as K)} className={cn("block", className)}>
      {children}
    </TabsRoot>
  );
}

// The underline Glass's tabs and nav tabs share: the active one on the primary line.
const TAB =
  "h-10 flex-none shrink-0 whitespace-nowrap rounded-none border-0 border-b-2 border-transparent px-3 text-sm font-normal text-muted shadow-none transition-colors hover:border-border hover:text-foreground lg:h-9 after:hidden focus-visible:ring-0 focus-visible:outline-2 focus-visible:-outline-offset-2";
const ACTIVE = "border-primary font-medium text-foreground";

/**
 * The strip. It scrolls sideways rather than wrapping: a dozen tabs on a
 * phone are a swipe, not a stack, and the active one is scrolled into view
 * so a deep link never lands on a tab that is off the edge.
 */
export function TabList<K extends string>({ tabs, label, active }: { tabs: readonly TabDescriptor<K>[]; label: string; active: K }) {
  const listRef = useActiveInView<HTMLDivElement>(active, "[aria-selected=true]");
  // h-auto! because the list's own h-9 (a group variant) outranks a plain
  // h-auto, and the 40px tabs below lg would lose their underline to the
  // scroll clip.
  return (
    <TabsList
      ref={listRef}
      variant="line"
      aria-label={label}
      className="scrollbar-none -mb-px flex h-auto! w-full justify-start gap-1 overflow-x-auto rounded-none p-0"
    >
      {tabs.map((tab) => (
        <TabsTrigger key={tab.key} value={tab.key} className={cn(TAB, "data-[state=active]:border-primary! data-[state=active]:font-medium data-[state=active]:text-foreground")}>
          {tab.label}
        </TabsTrigger>
      ))}
    </TabsList>
  );
}

/** The active tab's panel; labelled by its tab. */
export function TabPanel({ value, children, className }: { value: string; children: ReactNode; className?: string }) {
  return (
    <TabsContent value={value} className={className}>
      {children}
    </TabsContent>
  );
}

/**
 * Tabs that are pages (an app's sections, the visitor sections): links in a
 * nav that keep the scope, the current one marked, looking like the tabs.
 * They go somewhere, so they're links, not a tablist.
 */
export function TabNav<K extends string>({ tabs, active, label }: { tabs: readonly (TabDescriptor<K> & { to: string })[]; active: K; label: string }) {
  const navRef = useActiveInView<HTMLElement>(active, "[aria-current=page]");
  return (
    <nav ref={navRef} aria-label={label} className="scrollbar-none -mb-px flex gap-1 overflow-x-auto">
      {tabs.map((tab) => (
        <ScopedLink
          key={tab.key}
          to={tab.to}
          aria-current={tab.key === active ? "page" : undefined}
          className={cn(TAB, "inline-flex items-center", tab.key === active && ACTIVE)}
        >
          {tab.label}
        </ScopedLink>
      ))}
    </nav>
  );
}

/** Scrolls a strip that overflows so its current tab (`selector`) is in view. */
function useActiveInView<E extends HTMLElement>(active: string, selector: string) {
  const ref = useRef<E>(null);
  useEffect(() => {
    const strip = ref.current;
    if (!strip || strip.scrollWidth <= strip.clientWidth) return;
    strip.querySelector<HTMLElement>(selector)?.scrollIntoView({ block: "nearest", inline: "center" });
  }, [active, selector]);
  return ref;
}
