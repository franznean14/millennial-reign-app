import { studyBibleDarkPalette, studyBibleLightPalette } from "./study-bible-dark";

export const THEME_KEY = "theme:dark";

export function readSavedTheme(): boolean | null {
  try {
    const value = localStorage.getItem(THEME_KEY);
    return value === "true" ? true : value === "false" ? false : null;
  } catch {
    return null;
  }
}

export function applyAppTheme(isDark: boolean) {
  document.documentElement.classList.toggle("dark", isDark);
  const color = (isDark ? studyBibleDarkPalette : studyBibleLightPalette).page;
  const meta = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]');
  // A single unconditional tag follows the in-app choice, not the phone's setting.
  if (meta && meta.content !== color) meta.content = color;
}

export function saveThemeLocally(isDark: boolean) {
  try {
    localStorage.setItem(THEME_KEY, String(isDark));
  } catch {
    // Appearance still changes with storage blocked.
  }
}
