import type { ReactNode } from "react";

type TitleProps = { children: ReactNode; as?: "h1" | "h2" | "h3"; size?: "sm" | "md" | "lg"; id?: string };

/** A heading set in the dot-matrix face. */
export function Title({ children, as: Tag = "h2", size = "md", id }: TitleProps) {
  return (
    <Tag id={id} className={`title title--${size}`}>
      {children}
    </Tag>
  );
}
