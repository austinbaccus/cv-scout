import { useEffect, useRef, useState } from "react";

/** The clipboard API only exists on https and localhost, and this site is opened over plain http on the network. */
async function copy(text: string) {
  if (navigator.clipboard && window.isSecureContext) return navigator.clipboard.writeText(text);
  const area = document.createElement("textarea");
  area.value = text;
  area.style.position = "fixed";
  area.style.opacity = "0";
  document.body.append(area);
  area.select();
  const copied = document.execCommand("copy");
  area.remove();
  if (!copied) throw new Error("Copying was refused");
}

export function CopyBlock({ text, label }: { text: string; label: string }) {
  const [state, setState] = useState<"idle" | "copied" | "failed">("idle");
  const timer = useRef<number>(undefined);
  useEffect(() => () => clearTimeout(timer.current), []);

  async function onClick() {
    setState(await copy(text).then(() => "copied" as const, () => "failed" as const));
    clearTimeout(timer.current);
    timer.current = window.setTimeout(() => setState("idle"), 2000);
  }

  return (
    <div className="copy-block">
      <pre>{text}</pre>
      <button type="button" className="btn-secondary btn-small" aria-label={`Copy ${label}`} onClick={onClick}>
        <span aria-live="polite">{{ idle: "Copy", copied: "Copied", failed: "Select it" }[state]}</span>
      </button>
    </div>
  );
}
