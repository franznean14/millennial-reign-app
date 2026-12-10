import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";

export function middleware(req: NextRequest) {
  const { pathname } = req.nextUrl;

  // Always allow health checks/ping to pass through
  if (pathname === "/__ping" || pathname.startsWith("/__ping/") || pathname === "/ping" || pathname.startsWith("/ping/")) {
    return NextResponse.next();
  }

  // Allow auth routes to pass through without auth check
  if (pathname.startsWith("/auth/")) {
    return NextResponse.next();
  }

  // The worker explicitly loads the prerendered, client-only app shell without
  // credentials. Personal data is never rendered by this route; it is loaded
  // by the browser from the current session and scoped stores.
  if (pathname === "/cong-offline-shell") {
    if (req.method !== "GET" || req.nextUrl.search ||
        req.headers.get("x-cong-offline-request") !== "shell-v1" ||
        ["cookie", "authorization", "rsc", "next-router-state-tree", "next-router-prefetch", "next-url"].some((name) => req.headers.has(name))) {
      return new NextResponse(null, { status: 403 });
    }
    const response = NextResponse.next();
    response.headers.set("x-cong-public-offline-shell", "1");
    return response;
  }
  if (pathname === "/offline.html") return NextResponse.next();

  // Allow diagnostics page without auth for troubleshooting user devices.
  if (pathname === "/diag" || pathname.startsWith("/diag/")) {
    return NextResponse.next();
  }

  // Heuristic: Supabase sets cookies containing 'sb-' and '-auth-token' with JSON value including access_token
  const authCookie = req.cookies
    .getAll()
    .find((c) => c.name.includes("sb-") && c.name.endsWith("-auth-token"));
  let hasAuthCookie = false;
  if (authCookie?.value) {
    try {
      const parsed = JSON.parse(authCookie.value);
      hasAuthCookie = typeof parsed?.access_token === "string" && parsed.access_token.length > 10;
    } catch {
      hasAuthCookie = false;
    }
  }

  // Prevent accessing /login when already authenticated
  if (pathname === "/login" && hasAuthCookie) {
    const url = req.nextUrl.clone();
    url.pathname = "/";
    return NextResponse.redirect(url);
  }

  // Allow /login to pass through if not authenticated (prevents redirect loop)
  if (pathname === "/login") {
    return NextResponse.next();
  }

  // Redirect to login if not authenticated
  if (!hasAuthCookie) {
    const url = req.nextUrl.clone();
    url.pathname = "/login";
    url.searchParams.set("redirect", pathname);
    return NextResponse.redirect(url);
  }

  // SPA sections: rewrite known section paths (and subpaths) to root so refreshes don't 404
  if (/^\/(congregation|business|account)(?:\/.*)?$/.test(pathname)) {
    const url = req.nextUrl.clone();
    url.pathname = "/";
    return NextResponse.rewrite(url);
  }

  return NextResponse.next();
}

export const config = {
  // Skip middleware for static assets and public files so resources like
  // the manifest and icons are available on first paint.
  matcher: [
    "/((?!api|__ping|ping|_next/static|_next/image|favicon.ico|favicon-16x16.png|favicon-32x32.png|manifest.webmanifest|apple-touch-icon.png|safari-pinned-tab.svg|icons|sw.js).*)",
  ],
};
