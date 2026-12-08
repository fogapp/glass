import { describe, expect, it } from "vitest";
import { sameQuestions } from "@/lib/glassQuery";
import type { QuerySpec } from "@/types";

const spec = (over: Partial<QuerySpec>): QuerySpec => ({ source: "transactions", shape: "table", from: 0, to: 3600, compute: ["count"], group_by: ["app"], ...over });

describe("sameQuestions", () => {
  it("holds across a new range, filter or step", () => {
    const before = [spec({}), spec({ shape: "timeseries" })];
    const after = [spec({ from: 60, to: 3660, filter: "app:fog" }), spec({ shape: "timeseries", from: 60, to: 3660, step: 120 })];
    expect(sameQuestions(before, after)).toBe(true);
  });

  it("fails when a position changes shape, so a table is never read as a timeseries", () => {
    expect(sameQuestions([spec({}), spec({})], [spec({}), spec({ shape: "timeseries" })])).toBe(false);
  });

  it("fails when the same shape asks something else", () => {
    expect(sameQuestions([spec({ filter: "kind:job" })], [spec({ source: "visits" })])).toBe(false);
    expect(sameQuestions([spec({})], [spec({ compute: ["p95(duration)"] })])).toBe(false);
  });

  it("fails for a batch of another length, or none", () => {
    expect(sameQuestions([spec({})], [spec({}), spec({})])).toBe(false);
    expect(sameQuestions(undefined, [spec({})])).toBe(false);
  });
});
