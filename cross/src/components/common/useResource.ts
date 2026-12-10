import { useEffect, useState } from "react";

// A changed request must never expose the previous document's pixels or intervals.
export function useResource<T>(load: (() => Promise<T>) | null) {
  const [result, setResult] = useState<{ load: typeof load; data?: T; error?: string } | null>(null);
  useEffect(() => {
    if (!load) return;
    let active = true;
    load().then(data => { if (active) setResult({ load, data }); })
      .catch(error => { if (active) setResult({ load, error: String(error) }); });
    return () => { active = false; };
  }, [load]);
  return result?.load === load ? result : null;
}
