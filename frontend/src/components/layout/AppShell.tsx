import { Suspense, useEffect, useState, type CSSProperties } from "react";
import { HintProvider } from "@/fog-ui/fog/hint";
import { Outlet, useLocation } from "react-router-dom";
import { Command, Moon, Sun } from "lucide-react";
import { useAuth } from "@/hooks/useAuth";
import { useTheme } from "@/hooks/useTheme";
import { ScopeProvider } from "@/lib/scope";
import { useScopedNavigate } from "@/lib/scopeHref";
import { ScopedNavLink } from "@/components/scope/ScopedLink";
import { Toasts } from "@/components/ui/Toast";
import { RouteErrorBoundary } from "@/components/layout/RouteErrorBoundary";
import { LoadingState } from "@/components/ui/PageState";
import { BrandMark } from "@/components/layout/BrandMark";
import { NAV } from "@/components/layout/nav";
import { AppPicker } from "@/components/scope/AppPicker";
import { TimeRangePicker } from "@/components/scope/TimeRangePicker";
import { isTyping } from "@/lib/keyboard";
import { StatusLine } from "@/components/layout/StatusLine";
import { CommandPalette } from "@/components/layout/CommandPalette";
import { SidebarBrand, SidebarDock, SidebarMobileBar } from "@/fog-ui/fog/sidebar";
import { DropdownMenuItem } from "@/fog-ui/ui/dropdown-menu";
import { Dialog } from "@/components/ui/Dialog";
import {
  Sidebar,
  SidebarContent,
  SidebarGroup,
  SidebarInset,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  SidebarProvider,
  SidebarRail,
  useSidebar,
} from "@/fog-ui/ui/sidebar";

/**
 * The console frame: fog-ui's sidebar (fog-ui SIDEBAR.md) at the left, a
 * scope bar across the top that every page obeys, the page, and a status
 * line along the bottom. The frame never reloads; pages change the canvas.
 *
 * The sidebar starts folded to its icons — a console wants the width for
 * the canvas — and remembers being opened (⌘B, in fog-ui's cookie). On a
 * phone it is a sheet, opened from the bar across the top.
 *
 * Keyboard: ⌘K the palette; `g` then a letter jumps to a section; `?` lists
 * the rest; the scope bar has its own (`t`, `[`, `]`, `l`).
 */
export function AppShell() {
  return (
    <ScopeProvider>
      <SidebarProvider defaultOpen={startsOpen()} style={{ "--sidebar-width": "14rem" } as CSSProperties} className="h-dvh overflow-hidden">
        <Frame />
      </SidebarProvider>
    </ScopeProvider>
  );
}

/** Folded to icons unless this browser opened it last (fog-ui's cookie). */
const startsOpen = () => document.cookie.split("; ").includes("sidebar_state=true");

/** Rows are muted until hovered, and the current section wears the primary tint. */
const ROW = "text-muted hover:text-foreground data-[active=true]:bg-primary/10 data-[active=true]:text-primary";

/** Settings is the dock's cog, not a row; `g s` still goes there. */
const ROWS = NAV.filter(({ to }) => to !== "/settings");

function Frame() {
  const { pathname } = useLocation();
  // Moving between sections keeps the scope: the range you were reading in is the one you arrive in.
  const navigate = useScopedNavigate();
  const { setOpenMobile } = useSidebar();
  const [paletteOpen, setPaletteOpen] = useState(false);
  const [helpOpen, setHelpOpen] = useState(false);

  const section = NAV.find(({ to, end }) => (end ? pathname === to : pathname.startsWith(to)))?.label;
  useEffect(() => {
    document.title = section ? `${section} · Glass` : "Glass";
  }, [section]);

  // `g` then a letter, within a second; ⌘K; `?`.
  useEffect(() => {
    let pendingGo = 0;
    const onKey = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k") {
        event.preventDefault();
        setPaletteOpen((open) => !open);
        return;
      }
      if (isTyping(event)) return;
      if (event.key === "Escape") {
        setHelpOpen(false);
        setOpenMobile(false);
        return;
      }
      if (event.key === "?") {
        setHelpOpen((open) => !open);
        return;
      }
      const now = Date.now();
      if (event.key === "g") {
        pendingGo = now;
        return;
      }
      if (pendingGo && now - pendingGo < 1000) {
        const target = NAV.find((item) => item.key === event.key);
        if (target) navigate(target.to);
        pendingGo = 0;
      }
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [navigate, setOpenMobile]);

  return (
    <>
      <GlassSidebar onPalette={() => setPaletteOpen(true)} />

      {/* The sidebar sets its own tooltip provider with no delay; the pages keep fog's. */}
      <HintProvider>
        <SidebarInset className="min-h-0 min-w-0">
          <SidebarMobileBar mark={<BrandMark />} name="Glass" link={<ScopedNavLink to="/" />} />
          <header className="flex h-11 shrink-0 items-center gap-2 border-b border-border bg-surface px-2 sm:px-3">
            <p className="hidden min-w-0 truncate text-sm font-medium text-foreground sm:block">{section ?? "Glass"}</p>
            <div className="ml-auto flex items-center gap-2 overflow-x-auto scrollbar-none">
              <AppPicker />
              <TimeRangePicker />
            </div>
          </header>

          <main className="min-w-0 flex-1 overflow-y-auto">
            <RouteErrorBoundary>
              <Suspense fallback={<LoadingState />}>
                <Outlet />
              </Suspense>
            </RouteErrorBoundary>
          </main>

          <StatusLine />
        </SidebarInset>
      </HintProvider>

      <CommandPalette open={paletteOpen} onClose={() => setPaletteOpen(false)} />
      {helpOpen ? <ShortcutHelp onClose={() => setHelpOpen(false)} /> : null}
      <Toasts />
    </>
  );
}

function GlassSidebar({ onPalette }: { onPalette: () => void }) {
  const { user, signOut } = useAuth();
  const { theme, toggle } = useTheme();
  const { pathname } = useLocation();
  const { setOpenMobile } = useSidebar();
  // Following a link closes the phone's sheet; on a wider screen this is a no-op.
  const closeSheet = () => setOpenMobile(false);
  const ThemeIcon = theme === "dark" ? Sun : Moon;

  return (
    <Sidebar collapsible="icon">
      <SidebarBrand mark={<BrandMark />} name="Glass" link={<ScopedNavLink to="/" onClick={closeSheet} />} />
      <SidebarContent className="gap-0">
        <SidebarGroup>
          <nav aria-label="Sections">
            <SidebarMenu>
              <SidebarMenuItem>
                <SidebarMenuButton
                  tooltip="Command palette · ⌘K"
                  className={ROW}
                  onClick={() => {
                    closeSheet();
                    onPalette();
                  }}
                >
                  <Command aria-hidden />
                  <span>Command palette</span>
                  <kbd className="ml-auto text-xs">⌘K</kbd>
                </SidebarMenuButton>
              </SidebarMenuItem>
              {ROWS.map(({ to, label, icon: Icon, end, key }) => (
                <SidebarMenuItem key={to}>
                  <SidebarMenuButton
                    asChild
                    isActive={end ? pathname === to : pathname === to || pathname.startsWith(`${to}/`)}
                    tooltip={`${label} · g ${key}`}
                    className={ROW}
                  >
                    <ScopedNavLink to={to} end={end} onClick={closeSheet}>
                      <Icon aria-hidden />
                      <span>{label}</span>
                    </ScopedNavLink>
                  </SidebarMenuButton>
                </SidebarMenuItem>
              ))}
            </SidebarMenu>
          </nav>
        </SidebarGroup>
      </SidebarContent>
      <SidebarDock
        user={{ name: user?.name ?? "", detail: user?.email, image: user?.avatar_url ?? undefined }}
        menu={
          <DropdownMenuItem onSelect={toggle}>
            <ThemeIcon aria-hidden />
            {theme === "dark" ? "Light theme" : "Dark theme"}
          </DropdownMenuItem>
        }
        onSignOut={signOut}
        settings={{ link: <ScopedNavLink to="/settings" onClick={closeSheet} />, active: pathname.startsWith("/settings") }}
      />
      <SidebarRail />
    </Sidebar>
  );
}

function ShortcutHelp({ onClose }: { onClose: () => void }) {
  const rows: [string, string][] = [
    ["⌘K", "Command palette"],
    [`g then ${NAV.map((item) => item.key).join(" / ")}`, "Go to a section"],
    ["t", "Time range"],
    ["[ and ]", "Step the window back / forward"],
    ["l", "Follow the clock"],
    ["m", "Show / hide marker lines on charts"],
    ["/", "Focus the query bar"],
    ["+ − 0 and arrows", "Zoom and pan a focused flamegraph"],
    ["arrows and ⇧ arrows", "Move / resize a focused dashboard widget while editing"],
    ["j and k", "Next / previous finding in Triage"],
    ["Esc", "Close a drawer"],
    ["?", "This list"],
  ];
  return (
    <Dialog label="Keyboard shortcuts" onClose={onClose} className="max-w-md p-4 shadow-2xl">
      <h2 className="mb-3 text-sm font-semibold text-foreground">Keyboard</h2>
      <dl className="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1.5 text-sm">
        {rows.map(([key, what]) => (
          <div key={key} className="contents">
            <dt>
              <kbd className="rounded border border-border bg-surface-raised px-1.5 py-0.5 font-mono text-xs text-foreground">{key}</kbd>
            </dt>
            <dd className="text-muted">{what}</dd>
          </div>
        ))}
      </dl>
    </Dialog>
  );
}
