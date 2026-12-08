import { waitFor, render } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { api, ApiError } from "@/api/client";
import { createQueryClient } from "@/lib/queryClient";
import type { SetupStatus } from "@/types";
import { App } from "./App";

vi.mock("@/api/client", async (original) => ({
  ...(await original<typeof import("@/api/client")>()),
  api: { get: vi.fn(), post: vi.fn(), postForm: vi.fn(), delete: vi.fn() },
}));

const STATUS: SetupStatus = { setup_required: false, signin: { enabled: true, fog_only: false } };

describe("a signed-out link into Glass", () => {
  beforeEach(() => {
    localStorage.clear();
    vi.mocked(api.get).mockReset().mockResolvedValue(STATUS);
  });

  afterEach(() => vi.unstubAllGlobals());

  it("goes to /login carrying the page it pointed at", async () => {
    window.history.replaceState(null, "", "/traces?app=net&since=-1h#t1");
    render(<App />);

    await waitFor(() => expect(window.location.pathname).toBe("/login"));
    expect(new URLSearchParams(window.location.search).get("return_to")).toBe("/traces?app=net&since=-1h#t1");
  });

  it("is carried by a 401 that ends a stale session", async () => {
    const assign = vi.fn();
    vi.stubGlobal("location", { ...window.location, pathname: "/apps/net", search: "?tab=jobs", hash: "", assign });
    const client = createQueryClient();

    await client
      .fetchQuery({ queryKey: ["stale"], queryFn: () => Promise.reject(new ApiError(401, ["Unauthorized"])) })
      .catch(() => undefined);

    expect(assign).toHaveBeenCalledWith("/login?return_to=%2Fapps%2Fnet%3Ftab%3Djobs");
  });
});
