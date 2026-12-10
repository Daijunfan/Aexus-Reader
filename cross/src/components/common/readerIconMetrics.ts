/** AexusTokens.IconMetrics.resolveLineWidth: strokes are measured in logical points. */
export function readerIconLineWidth(size: number, requested = 1.5): number {
  const isDefault = Math.abs(requested - 1.5) < .04 || Math.abs(requested - 1.62) < .04 || Math.abs(requested - 1.55) < .04;
  if (size <= 10.5) {
    const micro = Math.max(1.15, size * .125);
    return isDefault ? micro : Math.min(requested, micro + .15);
  }
  if (size <= 13) return isDefault ? 1.38 : Math.min(Math.max(requested, 1.28), 1.5);
  if (size <= 22) {
    if (isDefault || size >= 15 && requested < 1.42) return 1.5;
    return Math.min(Math.max(requested, 1.4), 2);
  }
  const target = Math.min(2.5, 1.55 + (size - 22) * .032);
  return isDefault ? target : Math.max(requested, target * .92);
}
