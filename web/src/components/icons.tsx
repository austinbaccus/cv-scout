import type { ReactNode } from "react";

function Icon({ children }: { children: ReactNode }) {
  return (
    <svg viewBox="0 0 16 16" width="16" height="16" fill="none" stroke="currentColor" strokeWidth="1.25" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      {children}
    </svg>
  );
}

const THUMB = (
  <>
    <path d="M2 7h3v7H2z" />
    <path d="M5 7l3-5h.5a1.5 1.5 0 0 1 1.5 1.5V7h3.2a1.3 1.3 0 0 1 1.3 1.5l-1 4.5A1.3 1.3 0 0 1 12.2 14H5" />
  </>
);

export const ThumbUp = () => <Icon>{THUMB}</Icon>;

export const ThumbDown = () => <Icon><g transform="rotate(180 8 8)">{THUMB}</g></Icon>;

export const Check = () => <Icon><path d="M2.5 8.5l3.5 3.5 7.5-8" /></Icon>;

export const Sidebar = () => (
  <Icon>
    <rect x="2" y="2.5" width="12" height="11" rx="2" />
    <path d="M6.5 2.5v11" />
  </Icon>
);

export const OpenOutside = () => (
  <Icon>
    <path d="M9.5 2.5h4v4" />
    <path d="M13.5 2.5L7.5 8.5" />
    <path d="M11.5 9.5v4h-9v-9h4" />
  </Icon>
);
