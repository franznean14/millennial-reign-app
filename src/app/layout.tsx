import type { Metadata, Viewport } from "next";
import type { CSSProperties } from "react";
import { Geist, Geist_Mono } from "next/font/google";
import "./globals.css";
import { AppChrome } from "@/components/AppChrome";
import ThemeInit from "@/components/ThemeInit";
import { SPAProvider } from "@/components/SPAProvider";
import { SpeedInsights } from "@vercel/speed-insights/next";
import { studyBibleDarkPalette, studyBibleLightPalette } from "@/lib/theme/study-bible-dark";

const geistSans = Geist({
  variable: "--font-geist-sans",
  subsets: ["latin"],
});

const geistMono = Geist_Mono({
  variable: "--font-geist-mono",
  subsets: ["latin"],
});

export const metadata: Metadata = {
  title: "Millennial Reign App",
  description: "PWA with Supabase auth and offline support",
  applicationName: "Millennial Reign App",
  // Ensure browsers can discover the PWA manifest on every route.
  manifest: "/manifest.webmanifest",
  icons: {
    icon: [
      "/favicon.ico",
      { url: "/favicon-32x32.png", sizes: "32x32", type: "image/png" },
      { url: "/favicon-16x16.png", sizes: "16x16", type: "image/png" },
    ],
    apple: "/apple-touch-icon.png",
    other: [{ rel: "mask-icon", url: "/safari-pinned-tab.svg", color: "#24231f" }],
  },
};

const appPageColors = {
  "--app-page-light": studyBibleLightPalette.page,
  "--app-page-dark": studyBibleDarkPalette.page,
} as CSSProperties;

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en" style={appPageColors} suppressHydrationWarning>
      <head>
        {/* Leave status-bar style to WebKit; black-translucent forces the soft edge on Home Screen apps. */}
        <meta name="apple-mobile-web-app-capable" content="yes" />
        <meta name="theme-color" content={studyBibleLightPalette.page} suppressHydrationWarning />
        <meta name="apple-mobile-web-app-title" content="CONG" />
        <meta name="mobile-web-app-capable" content="yes" />
      </head>
      <body suppressHydrationWarning className={`${geistSans.variable} ${geistMono.variable} antialiased`}>
        <div className="pwa-top-surface pwa-top-surface-light" aria-hidden="true" />
        <div className="pwa-top-surface pwa-top-surface-dark" aria-hidden="true" />
        {/* FAB portal: fixed layer above sheets/dialogs; children use pointer-events-auto */}
        <div id="fab-root" className="pointer-events-none fixed inset-0 z-[100010]" />
        <ThemeInit />
        <SPAProvider>
          <AppChrome>{children}</AppChrome>
        </SPAProvider>
        {/* Toasts show in header via UnifiedPortaledControls (no floating Toaster) */}
        {/* Vercel Speed Insights for performance monitoring */}
        <SpeedInsights />
      </body>
    </html>
  );
}

export const viewport: Viewport = {
  width: "device-width",
  initialScale: 1,
  maximumScale: 1,
  userScalable: false,
  viewportFit: "cover",
};
