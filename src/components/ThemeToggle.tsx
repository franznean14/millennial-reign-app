"use client";

import { Moon, Sun } from "lucide-react";
import { Button } from "@/components/ui/button";
import { cacheSet } from "@/lib/offline/store";
import { applyAppTheme, saveThemeLocally, THEME_KEY } from "@/lib/theme/app-theme";

export function ThemeToggle() {
  const toggleTheme = async () => {
    const newDark = !document.documentElement.classList.contains("dark");
    applyAppTheme(newDark);
    saveThemeLocally(newDark);

    // Cache the new theme
    try {
      await cacheSet(THEME_KEY, newDark);
    } catch (error) {
      console.error("Failed to cache theme:", error);
    }
  };

  return (
    <Button
      variant="ghost"
      size="icon"
      onClick={toggleTheme}
      className="h-9 w-9"
    >
      <Sun className="h-4 w-4 rotate-0 scale-100 transition-all dark:-rotate-90 dark:scale-0" />
      <Moon className="absolute h-4 w-4 rotate-90 scale-0 transition-all dark:rotate-0 dark:scale-100" />
      <span className="sr-only">Toggle theme</span>
    </Button>
  );
}
