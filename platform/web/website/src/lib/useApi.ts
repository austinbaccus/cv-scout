import { useCallback, useEffect, useRef, useState } from "react";
import { api } from "./api";

/** Loads a path, keeping the previous answer on screen while a new one is on its way. */
export function useApi<T>(path: string | null) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState<string | null>(null);
  const latest = useRef(0);

  const reload = useCallback(async () => {
    if (path === null) return;
    const request = ++latest.current;
    try {
      const answer = await api<T>(path);
      if (request !== latest.current) return;
      setData(answer);
      setError(null);
    } catch (problem) {
      if (request === latest.current) setError((problem as Error).message);
    }
  }, [path]);

  useEffect(() => {
    void reload();
    return () => {
      latest.current++;
    };
  }, [reload]);

  return { data, error, reload };
}

/** Runs a change and holds on to its error, so a page can show what went wrong. */
export function useAction() {
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const run = useCallback(async (action: () => Promise<unknown>) => {
    setBusy(true);
    setError(null);
    try {
      await action();
      return true;
    } catch (problem) {
      setError((problem as Error).message);
      return false;
    } finally {
      setBusy(false);
    }
  }, []);
  return { run, busy, error };
}
