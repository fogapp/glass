// Where a sign-in goes next. Someone who opens a link into a fog app and is
// asked to sign in lands where the link pointed, not on the app's home: the
// address rides along as ?return_to= on /login, through fog's sign-in
// (/auth/oidc/start?return_to=, sealed in the flow's state) and back to
// /auth/complete. Every way the app sends someone to /login keeps it: the
// route guard, the 401 that says a session ran out, and the buttons.
//
// The address only ever names a path on this host. It passes through the
// browser, which is the browser's to tamper with, so anything that could
// leave the host ("//evil.example", "/\evil.example", an absolute URL, a
// control character a browser would drop) becomes "/".

const PARAM = "return_to"

/** A path on this host, or "/". */
function safeReturnPath(raw: string | null | undefined): string {
  if (!raw || !raw.startsWith("/") || raw.startsWith("//")) return "/"
  // A browser drops tabs and newlines from a URL and reads a backslash as a
  // slash; refuse them rather than lean on how a parser normalises them.
  // eslint-disable-next-line no-control-regex
  if (/[\u0000-\u001f\u007f\\]/.test(raw)) return "/"
  try {
    const base = "http://return-to.invalid"
    if (new URL(raw, base).origin !== base) return "/"
  } catch {
    return "/"
  }
  return raw
}

/** The sign-in pages themselves: never somewhere to come back to, or a
 *  sign-in would end where it began. */
function isSigninPath(path: string): boolean {
  const p = path.split(/[?#]/, 1)[0] ?? ""
  return p === "/login" || p === "/auth" || p.startsWith("/auth/")
}

/** Where the browser is now: the path, query and fragment. */
function currentPath(): string {
  const { pathname, search, hash } = window.location
  return pathname + search + hash
}

/** /login, carrying where to go once signed in. The home page, a sign-in
 *  page and anything unsafe are not worth carrying. */
function loginPath(returnTo: string = currentPath()): string {
  const to = safeReturnPath(returnTo)
  if (to === "/" || isSigninPath(to)) return "/login"
  return `/login?${new URLSearchParams({ [PARAM]: to })}`
}

/** What /login was asked to return to: "/" when nothing (or nothing safe). */
function readReturnTo(search: string = window.location.search): string {
  const to = safeReturnPath(new URLSearchParams(search).get(PARAM))
  return isSigninPath(to) ? "/" : to
}

/** The "Sign in with fog" address: fog's flow brings the person back to
 *  /auth/complete with return_to, which the app then follows. */
function fogSigninUrl(returnTo: string = readReturnTo(), extra: Record<string, string> = {}): string {
  return `/auth/oidc/start?${new URLSearchParams({ ...extra, [PARAM]: safeReturnPath(returnTo) })}`
}

/** The 401 handler's way out: a full load of /login that remembers where
 *  the person was. Does nothing on a sign-in page (no loop). */
function bounceToLogin(): void {
  if (isSigninPath(window.location.pathname)) return
  window.location.assign(loginPath(currentPath()))
}

export { bounceToLogin, currentPath, fogSigninUrl, isSigninPath, loginPath, readReturnTo, safeReturnPath }
