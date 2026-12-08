import { exactTerm } from "@/lib/explore";
import { num } from "@/lib/format";
import type { App, TimeseriesResult } from "@/types";

/**
 * A model call's time as the server that ran it accounts for it
 * (`queue_ms`, `load_ms`, `prompt_ms`, `decode_ms` of an `llm` record), in
 * the order it happens, each with the slot it wears wherever a call's time
 * is drawn — the stacked chart, a model's bar. Waiting wears what a run's
 * "waiting its turn" wears (`lib/runs.ts`), and the model talking wears
 * what a run's "model" does.
 */
export interface CallPhase {
  key: "queue" | "load" | "prompt" | "decode" | "other";
  /** The model_calls field that holds it; none for what no phase covers. */
  field: string | null;
  label: string;
  /** 1..8: the series slot (index.css `--color-series-N`). */
  slot: number;
}

export const CALL_PHASES: CallPhase[] = [
  { key: "queue", field: "server_queue", label: "Waiting its turn", slot: 7 },
  { key: "load", field: "load", label: "Loading the model", slot: 4 },
  { key: "prompt", field: "prompt", label: "Reading the prompt", slot: 3 },
  { key: "decode", field: "decode", label: "Writing the answer", slot: 1 },
  { key: "other", field: null, label: "Not accounted for", slot: 8 },
];

/** What no phase covers is drawn quiet: it is an absence of account, not a step of its own. */
const UNACCOUNTED = "color-mix(in srgb, var(--color-muted) 40%, transparent)";

/** The phases a server reports: every one but the remainder. */
export const SERVER_PHASES = CALL_PHASES.filter((phase): phase is CallPhase & { field: string } => phase.field !== null);

/** What a query computes for the mean of each reported phase, in phase order. */
export const CALL_PHASE_COMPUTES = SERVER_PHASES.map((phase) => `avg(${phase.field})`);

export const CALL_PHASE_SLOTS = SERVER_PHASES.map((phase) => phase.slot);

/**
 * A call's phases as the parts of a bar, from a row of `avg(<phase>)`
 * figures and `avg(duration)`: what the phases leave of the duration is
 * the network, the gateway, or a server that gives no account at all.
 */
export function callPhaseParts(row: Record<string, unknown> | undefined) {
  const parts = SERVER_PHASES.map((phase) => ({ key: phase.key as string, label: phase.label, value: num(row?.[`avg(${phase.field})`]), color: `var(--color-series-${phase.slot})` }));
  const accounted = parts.reduce((sum, part) => sum + part.value, 0);
  const other = CALL_PHASES[CALL_PHASES.length - 1]!;
  return [...parts, { key: other.key, label: other.label, value: Math.max(num(row?.["avg(duration)"]) - accounted, 0), color: UNACCOUNTED }];
}

/** A stacked phase chart's legend reads in words, not in `avg(server_queue)`. */
export function relabelCallPhases(result: TimeseriesResult): TimeseriesResult {
  return { ...result, series: result.series.map((series, index) => ({ ...series, key: SERVER_PHASES[index]?.label ?? series.key })) };
}

/**
 * A model's name without where it was published or how it was packed:
 * `ggml-org/Qwen3.8-27B-GGUF:Q4_K_M` reads `Qwen3.8-27B:Q4_K_M`. For a
 * legend or a narrow cell; the whole name is one hover away.
 */
export function shortModel(name: string): string {
  const [repo = name, ...tag] = name.slice(name.lastIndexOf("/") + 1).split(":");
  const base = repo.replace(/[-_.]gguf$/i, "") || repo;
  return [base, ...tag].join(":") || name;
}

/** How many models get a colour of their own: the eighth slot is everything after them. */
export const MODEL_SLOTS = 7;

/**
 * The slot each model wears on this page, from the order the page ranked
 * them in: colour follows the model, so the busiest one is the same colour
 * on every chart whatever that chart would have ranked first. Slots are
 * never cycled — past the seventh, a model shares the eighth.
 */
export function modelSlots(ranked: readonly string[]): Map<string, number> {
  const slots = new Map<string, number>();
  for (const model of ranked) if (!slots.has(model)) slots.set(model, Math.min(slots.size + 1, MODEL_SLOTS + 1));
  return slots;
}

/** The slot of each series of an answer grouped by model, in series order. */
export function seriesSlots(result: TimeseriesResult | undefined, slots: Map<string, number>): number[] {
  return (result?.series ?? []).map((series) => slots.get(String(series.group.model)) ?? MODEL_SLOTS + 1);
}

/** An answer grouped by model with its legend in short names. */
export function shortenModels(result: TimeseriesResult): TimeseriesResult {
  return { ...result, series: result.series.map((series) => ({ ...series, group: { model: shortModel(String(series.group.model)) } })) };
}

/** `model:"a","b"`: any of these models, each matched whole. */
export function anyModel(models: readonly string[]): string {
  return `model:${models.map((model) => exactTerm("model", model).slice("model:".length)).join(",")}`;
}

/**
 * A call an app made to another app of the fleet is told twice: once by the
 * app that asked (why, and how long it waited) and once by the one that
 * answered (which model, and where its time went). A call's `provider`
 * being an app's slug is how the asker's telling is known, so the models
 * are counted from the answerer's alone.
 */
export function askedOfApps(apps: readonly App[] | undefined): string | null {
  const slugs = (apps ?? []).map((app) => app.slug).filter((slug) => /^[\w.-]+$/.test(slug));
  return slugs.length > 0 ? `provider:${slugs.join(",")}` : null;
}

/** 41 tok/s · 8.4 tok/s — how fast a model reads or writes. */
export function formatSpeed(perSecond: number | null | undefined): string {
  if (perSecond === null || perSecond === undefined || !Number.isFinite(perSecond)) return "—";
  return `${perSecond < 10 ? perSecond.toFixed(1) : Math.round(perSecond).toLocaleString()} tok/s`;
}

/** 0.42 Wh · 310 J — energy given in joules. */
export function formatEnergy(joules: number | null | undefined): string {
  if (joules === null || joules === undefined || !Number.isFinite(joules)) return "—";
  if (joules < 360) return `${joules < 10 ? joules.toFixed(1) : Math.round(joules)} J`;
  const wh = joules / 3600;
  if (wh < 1000) return `${wh < 10 ? wh.toFixed(2) : wh.toFixed(1)} Wh`;
  return `${(wh / 1000).toFixed(2)} kWh`;
}

/** How a call ended, in words: a provider's own spelling grouped with the others'. */
export function stopLabel(stop: string | null): { label: string; cut: boolean } {
  switch (stop) {
    case null:
    case "":
      return { label: "not said", cut: false };
    case "length":
    case "max_tokens":
    case "tokens":
      return { label: `${stop} — cut off at the limit`, cut: true };
    default:
      return { label: stop, cut: false };
  }
}

/** The lens over the page: every model, the ones on our own machines, or the ones we pay for. */
export const TIERS = [
  { key: "all", label: "All", filter: null },
  { key: "local", label: "Local", filter: "tier:local" },
  { key: "frontier", label: "Frontier", filter: "tier:frontier" },
] as const;

export type Tier = (typeof TIERS)[number]["key"];

export function parseTier(value: string | null): Tier {
  return TIERS.some((tier) => tier.key === value) ? (value as Tier) : "all";
}

/**
 * The machine a model runs on, as the gateway that runs it reports it:
 * gauges drawn on the page's time axis, so a slow stretch can be read
 * against a hot or a full machine. Only the ones reported are drawn.
 */
export interface MachineChart {
  title: string;
  subtitle: string;
  metric: string;
  compute: string;
  unit: string | null;
}

export const MACHINE_CHARTS: MachineChart[] = [
  { title: "GPU", subtitle: "utilisation, mean", metric: "think.gpu.utilization", compute: "avg", unit: "percent" },
  { title: "GPU memory", subtitle: "in use, highest", metric: "think.gpu.in_use_bytes", compute: "max", unit: "bytes" },
  { title: "Memory pressure", subtitle: "1 normal · 2 warning · 4 critical", metric: "think.memory.pressure", compute: "max", unit: null },
  { title: "Thermal state", subtitle: "0 nominal · 1 fair · 2 serious · 3 critical", metric: "think.thermal", compute: "max", unit: null },
];

/** Energy a call used, reported per call as a distribution tagged with its model. */
export const ENERGY_METRIC = "think.energy";
