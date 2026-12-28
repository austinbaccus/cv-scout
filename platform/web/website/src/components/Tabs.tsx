export function Tabs<T extends string>({ tabs, current, onPick, label }: {
  tabs: { id: T; label: string }[];
  current: T;
  onPick: (id: T) => void;
  label: string;
}) {
  return (
    <div className="tabs" role="group" aria-label={label}>
      {tabs.map((tab) => (
        <button
          key={tab.id}
          type="button"
          aria-pressed={tab.id === current}
          className={`${tab.id === current ? "btn-primary" : "btn-secondary"} btn-small`}
          onClick={() => onPick(tab.id)}
        >
          {tab.label}
        </button>
      ))}
    </div>
  );
}
