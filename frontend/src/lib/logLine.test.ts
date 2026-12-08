import { describe, expect, it } from "vitest";
import { exactTerm } from "@/lib/explore";
import { isLine, lineMark, lineRef, parseLineRef, serializeLineRef } from "@/lib/logLine";

describe("a log line's ref", () => {
  const line = { app: "hub", ts: 1763575451.123456, message: "deadlock detected" };

  it("round-trips an app, a microsecond timestamp and the message's mark through the URL", () => {
    const ref = lineRef(line);
    expect(ref).toEqual({ app: "hub", ts: 1763575451.123456, mark: lineMark("deadlock detected") });
    expect(serializeLineRef(ref!)).toBe(`hub@1763575451.123456~${lineMark("deadlock detected")}`);
    expect(parseLineRef(serializeLineRef(ref!))).toEqual(ref);
    expect(isLine(line, ref)).toBe(true);
    expect(isLine({ ...line, app: "hook" }, ref)).toBe(false);
  });

  it("tells apart two lines of one instant, and without a mark names either", () => {
    const twin = { ...line, message: "Performed FetchMailJob in 2014ms" };
    expect(isLine(twin, lineRef(line))).toBe(false);
    expect(parseLineRef("hub@1763575451.123456")).toEqual({ app: "hub", ts: 1763575451.123456 });
    expect(isLine(twin, parseLineRef("hub@1763575451.123456"))).toBe(true);
    expect(parseLineRef("hub@1763575451.123456~nothex")).toEqual({ app: "hub", ts: 1763575451.123456 });
  });

  it("marks a message as the server does (Devop::LogReport.mark)", () => {
    expect(["", "a", "héllo ✓ 😀"].map(lineMark)).toEqual(["811c9dc5", "e40c292c", "00b7bc6b"]);
  });

  it("is nothing for a line whose app is gone, or a param that names no line", () => {
    expect(lineRef({ ...line, app: null })).toBeNull();
    expect(parseLineRef("hub")).toBeNull();
    expect(parseLineRef("@12")).toBeNull();
    expect(parseLineRef("hub@soon")).toBeNull();
    expect(parseLineRef("hub@-1")).toBeNull();
  });
});

describe("exactTerm", () => {
  it("quotes a value whole, escaping quotes and backslashes", () => {
    expect(exactTerm("message", "timeout, retrying")).toBe('message:"timeout, retrying"');
    expect(exactTerm("message", 'no "name" in C:\\feeds')).toBe('message:"no \\"name\\" in C:\\\\feeds"');
  });
});
