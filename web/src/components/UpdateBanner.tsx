import { useEffect, useState } from "react";

type Update = { version: string; page: string; failed: boolean };

declare global {
  interface Window {
    /** What the Mac app offers the website in its window. A browser doesn't have it. */
    pywebview?: { api?: { update?: () => Promise<Update | null>; install_update?: () => Promise<string | null> } };
  }
}

const HOURS = 6;

/** Offers a newer version of the app. */
export function UpdateBanner() {
  const [update, setUpdate] = useState<Update | null>(null);
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);

  useEffect(() => {
    const look = () => void window.pywebview?.api?.update?.().then(setUpdate, () => {});
    look();
    // The app adds its functions a moment after the page has loaded.
    addEventListener("pywebviewready", look);
    const timer = setInterval(look, HOURS * 3_600_000);
    return () => {
      removeEventListener("pywebviewready", look);
      clearInterval(timer);
    };
  }, []);

  if (!update) return null;

  async function install() {
    setBusy(true);
    setProblem(null);
    const error = await window.pywebview!.api!.install_update!().catch((reason: unknown) => String(reason));
    if (!error) return; // The app restarts now.
    setProblem(error);
    setBusy(false);
  }

  const wrong = problem ?? (update.failed && !busy ? "The last try didn't replace the app." : null);
  return (
    <div className="banner update" role="status">
      <span>
        {busy ? `Downloading version ${update.version}. The app restarts by itself.` : `Version ${update.version} is available.`}
        {wrong && <> {wrong} You can also <a className="link" href={update.page} target="_blank" rel="noreferrer">download it</a> and replace the app yourself.</>}
      </span>
      <button type="button" className="btn-primary btn-small" disabled={busy} onClick={install}>{busy ? "Updating…" : "Update"}</button>
    </div>
  );
}
