import type { CSSProperties, ReactNode } from "react";

type LoadingProps = { size?: number; glyph?: string; label?: string };

export function Loading({ size = 5, glyph = "+", label = "Loading" }: LoadingProps) {
  const cells: ReactNode[] = [];

  for (let row = 0; row < size; row += 1) {
    for (let col = 0; col < size; col += 1) {
      cells.push(
        <span
          key={`${row}-${col}`}
          className="loading-cell"
          style={{ "--wave-step": row + col } as CSSProperties}
          aria-hidden="true"
        >
          {glyph}
        </span>,
      );
    }
  }

  return (
    <span
      className="loading"
      role="status"
      aria-label={label}
      style={{ "--loading-edge": size } as CSSProperties}
    >
      {cells}
    </span>
  );
}
