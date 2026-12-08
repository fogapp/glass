import { useEffect, useMemo, useState } from "react";
import { useScope } from "@/lib/scope";
import { useScopedNavigate } from "@/lib/scopeHref";
import { RANGE_PRESETS, parseRange } from "@/lib/timeRange";
import { useApps } from "@/hooks/useApps";
import { NAV } from "@/components/layout/nav";
import { Palette, PaletteItem } from "@/fog-ui/fog/palette";

interface Command {
  id: string;
  label: string;
  hint?: string;
  keywords?: string;
  run: () => void;
}

/**
 * ⌘K: go anywhere, scope to any app, pick any range. Everything the rail
 * and scope bar do, from the keyboard, with the query bar's fuzziness.
 * The shell is fog-ui's palette; Glass scores the commands itself (a
 * subsequence, word starts first), so the palette shows them as ranked.
 */
export function CommandPalette({ open, onClose }: { open: boolean; onClose: () => void }) {
  const navigate = useScopedNavigate();
  const scope = useScope();
  const apps = useApps();
  const [query, setQuery] = useState("");

  const commands = useMemo<Command[]>(() => {
    const go = (to: string) => () => navigate(to);
    return [
      ...NAV.map((item) => ({ id: `nav:${item.to}`, label: item.label, hint: "go", keywords: "go page", run: go(item.to) })),
      ...(apps.data ?? []).flatMap((app) => [
        { id: `app:${app.slug}`, label: `Scope to ${app.name}`, hint: "app", keywords: `app ${app.slug}`, run: () => scope.setApp(app.slug) },
        { id: `open:${app.slug}`, label: `Open ${app.name}`, hint: "app", keywords: `app ${app.slug}`, run: go(`/apps/${app.slug}`) },
      ]),
      { id: "app:all", label: "Scope to all apps", hint: "app", run: () => scope.setApp(null) },
      ...RANGE_PRESETS.map((preset) => ({
        id: `range:${preset.key}`,
        label: `Last ${preset.label}`,
        hint: "range",
        keywords: `time range ${preset.key}`,
        run: () => scope.setRange(parseRange(preset.key)),
      })),
      { id: "live", label: scope.live ? "Stop following the clock" : "Follow the clock (live)", hint: "live", run: () => scope.setLive(!scope.live) },
      { id: "markers", label: scope.markers ? "Hide marker lines on charts" : "Show marker lines on charts", hint: "markers", keywords: "deploys incidents lines", run: () => scope.setMarkers(!scope.markers) },
    ];
  }, [apps.data, navigate, scope]);

  const matches = useMemo(() => {
    const needle = query.trim().toLowerCase();
    if (!needle) return commands.slice(0, 14);
    return commands
      .map((command) => ({ command, score: score(`${command.label} ${command.keywords ?? ""}`.toLowerCase(), needle) }))
      .filter((entry) => entry.score > 0)
      .sort((a, b) => b.score - a.score)
      .slice(0, 14)
      .map((entry) => entry.command);
  }, [commands, query]);

  useEffect(() => {
    if (open) setQuery("");
  }, [open]);

  const run = (command: Command) => {
    command.run();
    onClose();
  };

  return (
    <Palette
      open={open}
      onOpenChange={(next) => !next && onClose()}
      title="Command palette"
      placeholder="Go to a page, scope to an app, pick a range…"
      search={query}
      onSearchChange={setQuery}
      filter={false}
      empty="Nothing matches"
      footer={
        <>
          <span>↑↓ to move · ↵ to run</span>
          <span>esc to close</span>
        </>
      }
      className="max-w-lg"
    >
      {matches.map((command) => (
        <PaletteItem
          key={command.id}
          value={command.id}
          onSelect={() => run(command)}
          hint={command.hint ? <span className="text-[10px] uppercase tracking-wider">{command.hint}</span> : null}
        >
          {command.label}
        </PaletteItem>
      ))}
    </Palette>
  );
}

/** Subsequence match with a bonus for word starts; 0 when it does not match. */
function score(haystack: string, needle: string): number {
  let points = 0;
  let position = 0;
  for (const char of needle) {
    const found = haystack.indexOf(char, position);
    if (found < 0) return 0;
    points += found === position ? 3 : found === 0 || haystack[found - 1] === " " ? 2 : 1;
    position = found + 1;
  }
  return points + (haystack.startsWith(needle) ? 10 : 0);
}
