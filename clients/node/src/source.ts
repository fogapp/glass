import { createHash } from "node:crypto";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

let digest: string | null | undefined;

/**
 * Which copy of this library is running: 16 hex of a SHA-256 over every
 * file under src/, each as its path from src/ (sorted bytewise), a newline,
 * its bytes, a newline — the gem's Glass.source_digest, over its own lib/.
 * An app vendors the package (bin/sync-client) and VERSION never moves, so
 * this is how Glass tells a copy synced last month from the one it carries
 * itself. null when the files cannot be read.
 */
export function sourceDigest(): string | null {
  if (digest !== undefined) return digest;
  try {
    const root = fileURLToPath(new URL(".", import.meta.url));
    const paths = readdirSync(root, { recursive: true, encoding: "utf8" })
      .map((path) => path.split("\\").join("/"))
      .filter((path) => !path.split("/").some((part) => part.startsWith(".")) && statSync(join(root, path)).isFile())
      .sort((a, b) => Buffer.compare(Buffer.from(a), Buffer.from(b)));
    const hash = createHash("sha256");
    for (const path of paths) {
      hash.update(`${path}\n`);
      hash.update(readFileSync(join(root, path)));
      hash.update("\n");
    }
    digest = hash.digest("hex").slice(0, 16);
  } catch {
    digest = null;
  }
  return digest;
}
