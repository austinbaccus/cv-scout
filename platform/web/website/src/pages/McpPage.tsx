import { useState, type ReactNode } from "react";
import { CopyBlock } from "../components/CopyBlock";
import { Tabs } from "../components/Tabs";
import { Title } from "../components/Title";
import { SET_UP_PROMPT } from "../lib/setUp";
import { useApi } from "../lib/useApi";

const NAME = "cv-scout";
const ADDRESS = `${location.origin}/mcp`;
const LOCAL_ONLY = ["localhost", "127.0.0.1", "[::1]"].includes(location.hostname);

/** The browser that finding and applying need. Full paths, so an agent can upload the resume it just downloaded. */
const BROWSER = ["-y", "@playwright/mcp@latest", "--isolated", "--file-paths=absolute"];
const BROWSER_SERVER = { command: "npx", args: BROWSER };
const BROWSER_COMMAND = `npx ${BROWSER.join(" ")}`;
const BROWSER_NOTE = "Add a browser too, for finding jobs and applying. It saves and uploads your resume without asking you where.";

/** Saves each command as a skill, because Claude Code puts the server's name in front of a server's own commands. */
const COMMANDS = ["set-up", "find-jobs", "rate-jobs", "make-resumes", "prepare-applications", "submit-applications", "check-email"];
const SLASH_COMMANDS = `curl -fsS --create-dirs -o "$HOME/.claude/skills/cv-#1/SKILL.md" "${location.origin}/api/commands/cv-{${COMMANDS.join(",")}}.md"`;

const json = (value: unknown) => JSON.stringify(value, null, 2);

type Step = { text: ReactNode; code?: string; label?: string };
type Harness = { id: string; label: string; steps: Step[]; note?: ReactNode; guide?: string };

const HARNESSES: Harness[] = [
  {
    id: "claude-code",
    label: "Claude Code",
    steps: [
      { text: "Run this once in a terminal. It connects Claude Code everywhere, also in the Code tab of the Claude Desktop app.", code: `claude mcp add --transport http --scope user ${NAME} ${ADDRESS}`, label: "command" },
      { text: BROWSER_NOTE, code: `claude mcp add --scope user playwright -- ${BROWSER_COMMAND}`, label: "browser command" },
      { text: <>Start a new session and type <code>/cv</code>. It lists seven commands, such as <code>/cv-find-jobs</code>, which CV Scout adds when Claude Code connects. If they aren't there, check the connection with <code>/mcp</code>.</> },
      { text: <>Run <code>/cv-set-up</code> once, so it knows what you want. After that, <code>/cv-find-jobs</code> starts finding jobs.</> },
      ...(LOCAL_ONLY ? [] : [{ text: "Only if Claude Code is on another computer than CV Scout: run this there too, because CV Scout can only add the commands on its own computer.", code: SLASH_COMMANDS, label: "slash commands" }]),
    ],
    note: <>If the terminal says it can't find <code>claude</code>, you only have the desktop app. Use the Claude Desktop tab above instead.</>,
    guide: "https://code.claude.com/docs/en/mcp",
  },
  {
    id: "codex",
    label: "Codex",
    steps: [
      { text: "Run this once in a terminal.", code: `codex mcp add ${NAME} --url ${ADDRESS}`, label: "command" },
      { text: <>Or add it to <code>~/.codex/config.toml</code> yourself.</>, code: `[mcp_servers.${NAME}]\nurl = "${ADDRESS}"`, label: "config" },
      { text: BROWSER_NOTE, code: `codex mcp add playwright -- ${BROWSER_COMMAND}`, label: "browser command" },
      { text: <>Check it with <code>codex mcp list</code>. No login is needed.</> },
    ],
    note: "In the app or the editor extension, use Settings, MCP servers, Add server, and choose Streamable HTTP.",
    guide: "https://learn.chatgpt.com/docs/extend/mcp",
  },
  {
    id: "claude-desktop",
    label: "Claude Desktop",
    steps: [
      { text: <>Install <a href="https://nodejs.org" target="_blank" rel="noreferrer">Node.js</a> if you don't have it. Claude Desktop only starts local programs, so the small <code>mcp-remote</code> package passes messages on to this server.</> },
      { text: "Open Settings. Under Desktop app, choose Extensions. Under Local MCP servers, press Edit config, and add this to the file. If it already has an mcpServers section, add only the two parts inside it. The second one is a browser, which finding jobs and applying need.", code: json({ mcpServers: { [NAME]: { command: "npx", args: ["-y", "mcp-remote", ADDRESS, "--allow-http"] }, playwright: BROWSER_SERVER } }), label: "config" },
      { text: <>Quit Claude Desktop completely and open it again. In its Code tab, type <code>/cv</code> to see seven commands, such as <code>/cv-find-jobs</code>. Run <code>/cv-set-up</code> first.</> },
    ],
    note: "Don't use “Add custom connector”. Those connect from Anthropic's cloud, which can't reach your network.",
    guide: "https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp",
  },
  {
    id: "antigravity",
    label: "Antigravity",
    steps: [
      { text: <>Open <code>~/.gemini/config/mcp_config.json</code>. In the editor, it's under “…” in the agent panel, MCP Servers, Manage MCP Servers, View raw config.</> },
      { text: "Add this and save. The second part is a browser, which finding jobs and applying need.", code: json({ mcpServers: { [NAME]: { serverUrl: ADDRESS }, playwright: BROWSER_SERVER } }), label: "config" },
      { text: "Refresh the list under Manage MCP Servers." },
    ],
    note: <>For a single project, put the same text in <code>.agents/mcp_config.json</code> in its folder.</>,
    guide: "https://antigravity.google/docs/mcp",
  },
  {
    id: "local",
    label: "Local harness",
    steps: [
      { text: <><strong>OpenCode:</strong> run these once. It works with local models from Ollama, llama.cpp and others. The second one adds a browser, which finding jobs and applying need.</>, code: `opencode mcp add ${NAME} --global --url ${ADDRESS}\nopencode mcp add playwright --global -- ${BROWSER_COMMAND}`, label: "OpenCode commands" },
      { text: <><strong>LM Studio:</strong> in the Program tab, choose Install, Edit mcp.json, and add this.</>, code: json({ mcpServers: { [NAME]: { url: ADDRESS }, playwright: BROWSER_SERVER } }), label: "LM Studio config" },
      { text: <><strong>Your own code:</strong> the official Python package (<code>pip install "mcp&gt;=2.4"</code>) connects like this.</>, code: `import asyncio\nfrom mcp.client import Client\n\nasync def main():\n    async with Client("${ADDRESS}") as client:\n        print(await client.call_tool("get_stats", {}))\n\nasyncio.run(main())`, label: "Python example" },
      { text: "Anything else needs the address above, the Streamable HTTP transport, and no login. A harness that only starts local programs can use the mcp-remote setup from the Claude Desktop tab." },
    ],
    note: "Pick a model that is good at calling tools, with a context of at least 32,000 tokens. Job descriptions are long.",
  },
];

export function McpPage() {
  const [picked, setPicked] = useState(HARNESSES[0].id);
  const { data: tools, error } = useApi<{ name: string; description: string }[]>("/mcp/tools");
  const { data: commands, error: commandsError } = useApi<{ name: string; description: string }[]>("/commands");
  const { data: setUp } = useApi<{ missing: string[] }>("/set-up");
  const harness = HARNESSES.find((h) => h.id === picked)!;

  return (
    <div className="page page--text">
      <section className="panel">
        <Title size="sm">Server address</Title>
        <CopyBlock text={ADDRESS} label="address" />
        <p className="note">
          {LOCAL_ONLY
            ? "This address only works on this computer. To connect from another one, open this page by the machine's network address first, such as http://192.168.1.20:8080. First set HOST=0.0.0.0 in settings.env (Go, Show Data Folder)."
            : "Works from any computer on your network. The setup below already uses this address."}
        </p>
      </section>

      <section className="panel">
        <Title size="sm">Connect</Title>
        <Tabs tabs={HARNESSES} current={picked} onPick={setPicked} label="Which harness" />
        <ol className="steps" key={harness.id}>
          {harness.steps.map((step, i) => (
            <li key={i}>
              <p>{step.text}</p>
              {step.code && <CopyBlock text={step.code} label={step.label!} />}
            </li>
          ))}
        </ol>
        {harness.note && <p className="banner">{harness.note}</p>}
        {harness.guide && <a className="link" href={harness.guide} target="_blank" rel="noreferrer">Official guide</a>}
      </section>

      <section className="panel">
        <Title size="sm">Set up</Title>
        <p>
          {setUp && setUp.missing.length === 0
            ? "You've done this. Paste it into your agent again to change your experience, form answers or the jobs you want."
            : "Do this once you're connected. Have your resumes ready, all of them. Paste this into your agent, and it asks about your experience, your answers for application forms, and the jobs you want."}
        </p>
        <CopyBlock text={SET_UP_PROMPT} label="set-up prompt" />
      </section>

      <section className="panel">
        <Title size="sm">Run a step</Title>
        <p>Paste one of these into any harness you connected, or use it as the prompt of a scheduled task. The instructions come from this server.</p>
        {commandsError && <p className="banner banner--error">{commandsError}</p>}
        <ol className="steps">
          {commands?.filter(({ name }) => name !== "set-up").map(({ name, description }) => (
            <li key={name}>
              <p>{description}</p>
              <CopyBlock text={`Call get_instructions("${name}") on the ${NAME} MCP server and follow what it returns.`} label={`prompt for ${name}`} />
            </li>
          ))}
        </ol>
        <p className="note">
          Run them in this order. A step with nothing to do just ends. Schedule them on a computer in your network that stays awake, because cloud agents can't reach this server. Run each one by hand first and allow the tools it asks for, or later runs will stall.
        </p>
      </section>

      <section className="panel">
        <Title size="sm">Try it</Title>
        <CopyBlock text="Use cv-scout to show my job search stats and the three best jobs to apply to." label="prompt" />
      </section>

      <section className="panel">
        <Title size="sm">What agents can do here</Title>
        <p className="note">Agents can only send applications you approved under Applications, “To send”.</p>
        {error && <p className="banner banner--error">{error}</p>}
        <dl className="tools">
          {tools?.map((tool) => (
            <div key={tool.name}><dt>{tool.name}</dt><dd>{tool.description}</dd></div>
          ))}
        </dl>
      </section>
    </div>
  );
}
