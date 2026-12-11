import { useAexusStore } from "./useAexusStore";

export type TextPair = (zh: string, en: string) => string;

const chinese: TextPair = (zh) => zh;
const english: TextPair = (_, en) => en;

export function textFor(language?: string): TextPair {
  return /^en(?:[-_]|$)/i.test(language ?? "") ? english : chinese;
}

export function useText(): TextPair {
  return useAexusStore((state) => textFor(state.settings.language ?? state.settings["ui.language"]));
}
