import { DevopPanel } from "@/components/devop/DevopPanel";
import { api } from "@/api/client";
import { lineMark } from "@/lib/logLine";
import { keys } from "@/lib/queryKeys";
import type { DevopHandover as Handover, LogRow } from "@/types";

/**
 * An error line's way to Devop: the line, the request or job that wrote
 * it, the lines around it and how often it has been said, for Devop to
 * open an issue and investigate (`Devop::LogReport`).
 */
export function DevopHandover({ line }: { line: LogRow }) {
  const app = line.app ?? "";
  if (app === "") return null;
  const mark = lineMark(line.message);
  return (
    <DevopPanel
      queryKey={keys.devop.submission(app, line.ts, mark)}
      path={`/devop/submission?app=${encodeURIComponent(app)}&ts=${line.ts}&mark=${mark}`}
      send={() => api.put<Handover>("/devop/submission", { app, ts: line.ts, mark })}
      subtitle="hand this error over to be investigated"
      noun="message"
      sends="Devop gets this line, the request or job that wrote it, the lines around it and how often it has been logged."
    />
  );
}
