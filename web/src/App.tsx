import { useEffect, useState, type MouseEvent } from "react";
import { Title } from "./components/Title";
import { UpdateBanner } from "./components/UpdateBanner";
import { AboutPage } from "./pages/AboutPage";
import { ApplicationsPage } from "./pages/ApplicationsPage";
import { JobsPage } from "./pages/JobsPage";
import { McpPage } from "./pages/McpPage";
import { SettingsPage } from "./pages/SettingsPage";
import { SourcesPage } from "./pages/SourcesPage";
import { StatsPage } from "./pages/StatsPage";
import { useApi } from "./lib/useApi";

const PAGES = [
  { path: "/", label: "Stats", Page: StatsPage },
  { path: "/jobs", label: "Jobs", Page: JobsPage },
  { path: "/applications", label: "Applications", Page: ApplicationsPage },
  { path: "/sources", label: "Sources", Page: SourcesPage },
  { path: "/me", label: "About me", Page: AboutPage },
  { path: "/mcp-setup", label: "MCP", Page: McpPage },
  { path: "/settings", label: "Settings", Page: SettingsPage },
];

export function App() {
  const [path, setPath] = useState(location.pathname);

  useEffect(() => {
    const update = () => setPath(location.pathname);
    addEventListener("popstate", update);
    return () => removeEventListener("popstate", update);
  }, []);

  function follow(event: MouseEvent, to: string) {
    if (event.metaKey || event.ctrlKey || event.shiftKey) return;
    event.preventDefault();
    if (to !== path) history.pushState(null, "", to);
    setPath(to);
  }

  const { data: setUp, reload } = useApi<{ missing: string[] }>("/set-up");
  // An agent finishes the set-up elsewhere, so look again on every page.
  useEffect(() => void reload(), [path, reload]);

  const current = PAGES.find((page) => page.path === path) ?? PAGES[0];

  useEffect(() => {
    document.title = `${current.label} · Career Blops`;
  }, [current]);

  return (
    <div className="app-shell">
      <header className="app-bar">
        <a className="app-bar-home" href="/" onClick={(event) => follow(event, "/")}>
          <img src="/favicon.svg" alt="" width={28} height={28} />
          <Title as="h1" size="sm">CAREER BLOPS</Title>
        </a>
        <nav className="tabs" aria-label="Pages">
          {PAGES.map(({ path: to, label }) => (
            <a
              key={to}
              href={to}
              className={`${to === current.path ? "btn-primary" : "btn-secondary"} btn-small`}
              aria-current={to === current.path ? "page" : undefined}
              onClick={(event) => follow(event, to)}
            >
              {label}
            </a>
          ))}
        </nav>
      </header>
      <UpdateBanner />
      {setUp && setUp.missing.length > 0 && current.path !== "/me" && current.path !== "/mcp-setup" && (
        <p className="banner welcome">
          Welcome! Before jobs can be found for you, your agent has to know about you.{" "}
          <a className="link" href="/mcp-setup" onClick={(event) => follow(event, "/mcp-setup")}>Start the set-up</a>
        </p>
      )}
      <main className="app-main">
        <current.Page />
      </main>
    </div>
  );
}
