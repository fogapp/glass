import { useCallback, useEffect, useState } from "react";

const THEMES = ["light", "dark"] as const;
export type Theme = (typeof THEMES)[number];

const THEME_KEY = "glass_theme";

function initialTheme(): Theme {
  const stored = localStorage.getItem(THEME_KEY);
  if (stored === "light" || stored === "dark") return stored;
  // Dark first: an instrument read at night. Light is the deliberate choice.
  return "dark";
}

/** Puts a theme on the page: the tokens, and the browser's own chrome, which
 *  wears the page's background — read from the token rather than said twice. */
function applyTheme(theme: Theme) {
  document.documentElement.dataset.theme = theme;
  const background = getComputedStyle(document.documentElement).getPropertyValue("--color-background").trim();
  if (background) document.querySelector('meta[name="theme-color"]')?.setAttribute("content", background);
}

/** The chosen theme before anything renders, so the pages outside the shell
 *  (sign-in, setup) wear it too. */
export function applyStoredTheme() {
  applyTheme(initialTheme());
}

export function useTheme() {
  const [theme, setThemeState] = useState<Theme>(initialTheme);

  useEffect(() => {
    applyTheme(theme);
    localStorage.setItem(THEME_KEY, theme);
  }, [theme]);

  const toggle = useCallback(() => {
    setThemeState((current) => (current === "dark" ? "light" : "dark"));
  }, []);

  return { theme, toggle, setTheme: setThemeState };
}
