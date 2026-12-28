import { useEffect } from "react";

export type Update = { version: string; page: string; failed: boolean };

declare global {
  interface Window {
    /** What the Mac app offers the website in its window. A browser doesn't have it. */
    pywebview?: {
      api?: {
        update?: () => Promise<Update | null>;
        install_update?: () => Promise<string | null>;
        drag_window?: () => Promise<void>;
        double_click_title_bar?: () => Promise<void>;
      };
    };
  }
}

const CONTROLS = "a, button, input, select, textarea, label, [role='dialog']";

/** The Mac app's window has no title bar of its own, so the top of the page works as one. */
export function useTitleBar() {
  useEffect(() => {
    function onMouseDown(event: MouseEvent) {
      // The app sets the height on the page. In a browser it isn't there.
      const height = parseFloat(document.documentElement.style.getPropertyValue("--title-bar"));
      if (event.button !== 0 || !(event.clientY < height) || (event.target as Element).closest(CONTROLS)) return;
      event.preventDefault();
      if (event.detail === 2) void window.pywebview?.api?.double_click_title_bar?.();
      else void window.pywebview?.api?.drag_window?.();
    }
    addEventListener("mousedown", onMouseDown);
    return () => removeEventListener("mousedown", onMouseDown);
  }, []);
}
