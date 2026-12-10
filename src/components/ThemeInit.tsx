"use client";

import { useEffect } from "react";
import { cacheGet } from "@/lib/offline/store";
import { applyAppTheme, readSavedTheme, saveThemeLocally, THEME_KEY } from "@/lib/theme/app-theme";

export default function ThemeInit() {
  useEffect(() => {
    const system = window.matchMedia("(prefers-color-scheme: dark)");
    const followSystem = () => applyAppTheme(readSavedTheme() ?? system.matches);
    followSystem();
    system.addEventListener("change", followSystem);

    let active = true;
    if (readSavedTheme() === null) {
      const initialDark = document.documentElement.classList.contains("dark");
      void cacheGet<boolean>(THEME_KEY).then((cached) => {
        // IndexedDB is a recovery path, not a newer preference than a live switch.
        if (active && typeof cached === "boolean" && readSavedTheme() === null &&
            document.documentElement.classList.contains("dark") === initialDark) {
          applyAppTheme(cached);
          saveThemeLocally(cached);
        }
      }).catch(() => {});
    }

    return () => {
      active = false;
      system.removeEventListener("change", followSystem);
    };
  }, []);

  return null;
}
