/** Five boxes, filled up to the rating: more orange is a better chance. All empty means nobody has rated it yet. */
export function Fit({ value, reason }: { value: number; reason?: string | null }) {
  const label = value ? `${value} of 5` : "not rated yet";
  return (
    <span className="track" role="img" aria-label={`Fit: ${label}`} title={value ? `${label}${reason ? `: ${reason}` : ""}` : "0: not rated yet"}>
      {[1, 2, 3, 4, 5].map((n) => <span key={n} className="cell" data-fill={n <= value ? "live" : "none"} />)}
    </span>
  );
}
