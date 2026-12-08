import { defineConfig } from "vitest/config";
import react from "@vitejs/plugin-react";
import path from "node:path";

export default defineConfig({
  plugins: [react()],
  resolve: { alias: [{ find: "@", replacement: path.resolve(__dirname, "./src") }, { find: /^cn$/, replacement: path.resolve(__dirname, "./src/fog-ui.cn.ts") }] },
  test: {
    environment: "jsdom",
    globals: true,
    setupFiles: ["./src/test/setup.ts"],
    // The browser harness is Playwright's, not vitest's.
    exclude: ["e2e/**", "node_modules/**"],
  },
});
