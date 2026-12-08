import type { LogRow } from "@/types";

/**
 * A log line has no id: it is named by the app that wrote it and the moment
 * it was written, to the microsecond the server keeps — and, because one
 * app can write two lines in one microsecond (an error and the "Performed"
 * line after it), by a mark of what it says. That is what the URL carries
 * (`?line=hub@1763575451.123456~1a2b3c4d`) and what the server finds the
 * line by again. A ref without a mark names the first line of its instant.
 */
export interface LineRef {
  app: string;
  ts: number;
  mark?: string;
}

/**
 * A message as eight hex digits: FNV-1a over its UTF-16 code units. The
 * server computes the same (`Devop::LogReport.mark`); both are pinned to the
 * same vectors by test.
 */
export function lineMark(message: string): string {
  let hash = 0x811c9dc5;
  for (let index = 0; index < message.length; index += 1) {
    hash = Math.imul(hash ^ message.charCodeAt(index), 0x01000193) >>> 0;
  }
  return hash.toString(16).padStart(8, "0");
}

export function lineRef(line: Pick<LogRow, "app" | "ts" | "message">): LineRef | null {
  return line.app ? { app: line.app, ts: line.ts, mark: lineMark(line.message) } : null;
}

export function serializeLineRef(ref: LineRef): string {
  return `${ref.app}@${ref.ts}${ref.mark ? `~${ref.mark}` : ""}`;
}

export function parseLineRef(raw: string): LineRef | null {
  const at = raw.lastIndexOf("@");
  if (at <= 0) return null;
  const [time = "", mark] = raw.slice(at + 1).split("~");
  const ts = Number(time);
  if (!Number.isFinite(ts) || ts <= 0) return null;
  return mark && /^[0-9a-f]{8}$/.test(mark) ? { app: raw.slice(0, at), ts, mark } : { app: raw.slice(0, at), ts };
}

/** Whether a row is the line a ref names. */
export function isLine(row: Pick<LogRow, "app" | "ts" | "message">, ref: LineRef | null): boolean {
  return ref !== null && row.app === ref.app && row.ts === ref.ts && (ref.mark === undefined || lineMark(row.message) === ref.mark);
}

/** The same line, as two reads of it: lines one process wrote in one microsecond are told apart by what they say. */
export function sameLine(a: LogRow, b: LogRow): boolean {
  return a.ts === b.ts && a.app === b.app && a.message === b.message;
}

/** Error and fatal: what an app logs when it knows something went wrong. */
export function isErrorLine(line: Pick<LogRow, "level">): boolean {
  return line.level === "error" || line.level === "fatal";
}
