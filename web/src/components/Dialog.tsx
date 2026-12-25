import { useEffect, useId, useRef, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { Title } from "./Title";

const FOCUSABLE =
  'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea, [tabindex]:not([tabindex="-1"])';

/** Opens with the cursor in the field marked `data-first`, or on Close when there is none. */
export function Dialog({
  title,
  wide,
  onClose,
  children,
}: {
  title: ReactNode;
  wide?: boolean;
  onClose: () => void;
  children: ReactNode;
}) {
  const titleId = useId();
  const dialogRef = useRef<HTMLElement>(null);
  const closeRef = useRef<HTMLButtonElement>(null);

  // In a ref so the focus trap below is set up once, although callers pass a new closure every render.
  const close = useRef(onClose);
  useEffect(() => {
    close.current = onClose;
  });

  // On the document, because clicking plain text moves focus to <body> and Escape should still work.
  useEffect(() => {
    const opener = document.activeElement;
    (dialogRef.current?.querySelector<HTMLElement>("[data-first]") ?? closeRef.current)?.focus();

    function onKeyDown(event: KeyboardEvent) {
      const dialog = dialogRef.current;
      if (dialog === null) return;

      if (event.key === "Escape") {
        event.stopPropagation();
        close.current();
        return;
      }

      if (event.key !== "Tab") return;

      const items = Array.from(dialog.querySelectorAll<HTMLElement>(FOCUSABLE));
      const first = items[0];
      const last = items[items.length - 1];
      if (first === undefined || last === undefined) return;

      const active = document.activeElement;
      if (active === null || !dialog.contains(active)) {
        event.preventDefault();
        (event.shiftKey ? last : first).focus();
      } else if (event.shiftKey && active === first) {
        event.preventDefault();
        last.focus();
      } else if (!event.shiftKey && active === last) {
        event.preventDefault();
        first.focus();
      }
    }

    document.addEventListener("keydown", onKeyDown, true);
    return () => {
      document.removeEventListener("keydown", onKeyDown, true);
      if (opener instanceof HTMLElement) opener.focus();
    };
  }, []);

  return createPortal(
    <div
      className="dialog-backdrop"
      onClick={(event) => {
        if (event.target === event.currentTarget) onClose();
      }}
    >
      <section
        ref={dialogRef}
        className={wide ? "dialog dialog--wide" : "dialog"}
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
      >
        <div className="dialog-head">
          <Title as="h2" size="sm" id={titleId}>
            {title}
          </Title>
          <button
            ref={closeRef}
            type="button"
            className="btn-secondary btn-small"
            onClick={onClose}
          >
            Close
          </button>
        </div>

        {/* Focusable so the keyboard can scroll it. */}
        <div className="dialog-body" tabIndex={0}>
          {children}
        </div>
      </section>
    </div>,
    document.body,
  );
}
