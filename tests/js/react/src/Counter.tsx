import { useId, useState } from "react";
import "./counter.css";
export type CounterProps = { label: string; start?: number; kind?: "plain" | "loud"; tags?: string[]; onChange?: (n: number) => void };
export function Counter({ label, start = 0, kind = "plain", tags = [], onChange }: CounterProps) {
  const id = useId();
  const [n, set] = useState(start);
  return (
    <div className={`counter ${kind}`}>
      <span id={id}>{label}</span>
      <button aria-describedby={id} onClick={() => { set(n + 1); onChange?.(n + 1); }}>Count {n}</button>
      {tags.map((tag) => <i key={tag}>{tag}</i>)}
    </div>
  );
}
