import "@testing-library/jest-dom/vitest";

// Node 22+ ships its own `localStorage` global, which without
// --localstorage-file is undefined — and it shadows jsdom's. Anything that
// signs in (tokenStore, useAuth) needs a real one, so give the test window a
// plain in-memory Storage when the runtime left a hole.
if (typeof globalThis.localStorage === "undefined") {
  const data = new Map<string, string>();
  const storage: Storage = {
    get length() {
      return data.size;
    },
    clear: () => data.clear(),
    getItem: (key) => data.get(key) ?? null,
    key: (index) => Array.from(data.keys())[index] ?? null,
    removeItem: (key) => void data.delete(key),
    setItem: (key, value) => void data.set(key, String(value)),
  };
  Object.defineProperty(globalThis, "localStorage", { value: storage, configurable: true });
}

// jsdom has no matchMedia, and fog-ui's sidebar (shadcn's useIsMobile) reads
// it on mount. Nothing matches, as when it's absent.
if (!window.matchMedia) {
  window.matchMedia = (query: string) =>
    ({
      matches: false,
      media: query,
      onchange: null,
      addEventListener: () => {},
      removeEventListener: () => {},
      addListener: () => {},
      removeListener: () => {},
      dispatchEvent: () => false,
    }) as MediaQueryList;
}

// sonner keeps its toasts in a module-level store and replays the live ones
// to every new <Toaster />, so one test's toasts would reach the next.
import { afterEach } from "vitest";
import { toast } from "sonner";
afterEach(() => {
  toast.dismiss();
});

// cmdk (fog-ui's command palette) measures its list and scrolls the
// highlighted row into view; jsdom has neither.
globalThis.ResizeObserver ??= class {
  observe() {}
  unobserve() {}
  disconnect() {}
} as unknown as typeof ResizeObserver;
Element.prototype.scrollIntoView ??= function scrollIntoView() {};
