const DAY_MS = 86_400_000;
const WEEKS = 53;
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

/** Applications per day over the past year. `today` is a date in the user's own time zone. */
export function ActivityGrid({ data, today }: { data: { date: string; count: number }[]; today: string }) {
  const counts = new Map(data.map((d) => [d.date, d.count]));
  const max = Math.max(0, ...counts.values());
  const last = Date.parse(today);
  const start = last - (new Date(last).getUTCDay() + (WEEKS - 1) * 7) * DAY_MS;
  const month = (week: number) => new Date(start + week * 7 * DAY_MS).getUTCMonth();
  const weeks = Array.from({ length: WEEKS }, (_, week) => week);

  return (
    <figure className="activity">
      <table aria-label="Applications per day">
        <thead>
          <tr>
            {weeks.map((w) => (
              <td key={w}>{(w === 0 || month(w) !== month(w - 1)) && w < WEEKS - 2 ? MONTHS[month(w)] : ""}</td>
            ))}
          </tr>
        </thead>
        <tbody>
          {Array.from({ length: 7 }, (_, d) => (
            <tr key={d}>
              {weeks.map((w) => {
                const time = start + (w * 7 + d) * DAY_MS;
                if (time > last) return <td key={w} />;
                const date = new Date(time).toISOString().slice(0, 10);
                const count = counts.get(date) ?? 0;
                return (
                  <td key={w}>
                    <span
                      className="activity-cell"
                      data-level={count ? Math.ceil((count / max) * 4) : 0}
                      title={`${count} ${count === 1 ? "application" : "applications"} on ${date}`}
                    />
                  </td>
                );
              })}
            </tr>
          ))}
        </tbody>
      </table>
      <div className="activity-legend" aria-hidden="true">
        Less
        {[0, 1, 2, 3, 4].map((level) => (
          <span key={level} className="activity-cell" data-level={level} />
        ))}
        More
      </div>
    </figure>
  );
}
