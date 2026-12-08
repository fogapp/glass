import { describe, expect, it } from "vitest";
import { anyModel, askedOfApps, callPhaseParts, formatEnergy, formatSpeed, modelSlots, MODEL_SLOTS, seriesSlots, shortModel, stopLabel } from "@/lib/modelCalls";
import type { App, TimeseriesResult } from "@/types";

describe("shortModel", () => {
  it("drops where a model was published and how it was packed", () => {
    expect(shortModel("ggml-org/Qwen3.8-27B-GGUF:Q4_K_M")).toBe("Qwen3.8-27B:Q4_K_M");
    expect(shortModel("anthropic/claude-opus-5.5")).toBe("claude-opus-5.5");
    expect(shortModel("qwen3:8b")).toBe("qwen3:8b");
    expect(shortModel("chat")).toBe("chat");
  });
});

describe("modelSlots", () => {
  const ranked = Array.from({ length: 10 }, (_, index) => `m${index}`);

  it("gives the busiest models a slot each, in rank order, and never cycles", () => {
    const slots = modelSlots(ranked);
    expect(slots.get("m0")).toBe(1);
    expect(slots.get("m6")).toBe(MODEL_SLOTS);
    expect(slots.get("m7")).toBe(MODEL_SLOTS + 1);
    expect(slots.get("m9")).toBe(MODEL_SLOTS + 1);
  });

  it("colours a chart's series by model, whatever order the chart ranked them in", () => {
    const result = { series: [{ group: { model: "m3" } }, { group: { model: "m0" } }, { group: { model: "unranked" } }] } as unknown as TimeseriesResult;
    expect(seriesSlots(result, modelSlots(ranked))).toEqual([4, 1, MODEL_SLOTS + 1]);
  });
});

describe("callPhaseParts", () => {
  it("leaves what the server did not account for as the remainder of the call", () => {
    const parts = callPhaseParts({ "avg(server_queue)": 100, "avg(load)": 0, "avg(prompt)": 300, "avg(decode)": 500, "avg(duration)": 1000 });
    expect(parts.map((part) => [part.key, part.value])).toEqual([["queue", 100], ["load", 0], ["prompt", 300], ["decode", 500], ["other", 100]]);
  });

  it("is all remainder for a server that gives no account", () => {
    expect(callPhaseParts({ "avg(duration)": 800 }).at(-1)).toMatchObject({ key: "other", value: 800 });
  });
});

describe("filters", () => {
  it("matches any of the models whole, whatever their names hold", () => {
    expect(anyModel(["a/b:Q4", 'odd "one"'])).toBe('model:"a/b:Q4","odd \\"one\\""');
  });

  it("knows the asker's telling of a call by its provider being an app", () => {
    expect(askedOfApps([{ slug: "think" }, { slug: "hook" }] as App[])).toBe("provider:think,hook");
    expect(askedOfApps([])).toBeNull();
  });
});

describe("figures", () => {
  it("reads a speed and an energy at the size they are", () => {
    expect(formatSpeed(8.44)).toBe("8.4 tok/s");
    expect(formatSpeed(66.9)).toBe("67 tok/s");
    expect(formatSpeed(null)).toBe("—");
    expect(formatEnergy(42)).toBe("42 J");
    expect(formatEnergy(3600 * 1.5)).toBe("1.50 Wh");
  });

  it("marks an answer cut off at the limit", () => {
    expect(stopLabel("length").cut).toBe(true);
    expect(stopLabel("stop").cut).toBe(false);
    expect(stopLabel(null).label).toBe("not said");
  });
});
