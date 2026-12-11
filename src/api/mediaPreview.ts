import { invoke } from "@tauri-apps/api/core";

const pending = new Map<string, Promise<string>>();

async function loadPreview(path: string): Promise<string> {
  const payload = await invoke<ArrayBuffer | number[]>("read_media_bytes", { path });
  const bytes = new Uint8Array(payload instanceof ArrayBuffer ? payload : Uint8Array.from(payload).buffer);
  const length = bytes.at(-1) ?? 0;
  const end = bytes.length - length - 1;
  if (!length || end < 0) throw new Error("Missing media preview type");
  const type = new TextDecoder().decode(bytes.subarray(end, -1));
  if (!/^(image|video|audio)\/[a-z0-9.+-]+$/.test(type)) throw new Error("Invalid media preview type");
  // Some consumers persist or export the data URL. Encode asynchronously here
  // instead of sending the full encoded string inside a second JSON envelope.
  const blob = new Blob([bytes.subarray(0, end)], { type });
  return new Promise<string>((resolve, reject) => {
    const reader = new FileReader();
    reader.onerror = () => reject(reader.error ?? new Error("Media preview failed"));
    reader.onabort = () => reject(new DOMException("Media preview cancelled", "AbortError"));
    reader.onload = () => typeof reader.result === "string"
      ? resolve(reader.result) : reject(new Error("Invalid media preview"));
    reader.readAsDataURL(blob);
  });
}

export function readMediaBase64(path: string): Promise<string> {
  const active = pending.get(path);
  if (active) return active;
  const request = loadPreview(path);
  pending.set(path, request);
  const clear = () => { pending.delete(path); };
  void request.then(clear, clear);
  return request;
}
