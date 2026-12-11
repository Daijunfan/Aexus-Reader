/** Wait for a committed UI result, including when a hidden WebView suppresses animation frames. */
export async function waitForLiveValue<T>(read: () => T | null | undefined, signal?: AbortSignal): Promise<T> {
  const deadline = performance.now() + 4400;
  while (!signal?.aborted) {
    const value = read();
    if (value != null) return value;
    if (performance.now() >= deadline) break;
    await new Promise<void>(resolve => window.setTimeout(resolve, 20));
  }
  throw new Error("The active workspace did not confirm the requested state in time");
}
