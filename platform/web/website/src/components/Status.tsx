import type { ReactNode } from "react";
import { Loading } from "./Loading";

/** What to show in place of a list: an error, a loading mark, or a note that it's empty. */
export function Status({ error, loading, children }: { error?: string | null; loading?: boolean; children?: ReactNode }) {
  if (error) return <p className="banner banner--error" role="alert">{error}</p>;
  if (loading) return <div className="center"><Loading /></div>;
  return <p className="empty note">{children}</p>;
}
