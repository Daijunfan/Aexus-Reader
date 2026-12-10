const maximumI64 = "9223372036854775807";
const minimumI64Magnitude = "9223372036854775808";

/** Validate the lossless task-progress wire without changing its representation. */
export function isTaskProgressValue(value: unknown): value is number | string {
  if (typeof value === "number") return Number.isSafeInteger(value);
  if (typeof value !== "string" || !value.length || value.length > 20) return false;
  const negative = value[0] === "-";
  const digits = negative ? value.slice(1) : value;
  if (!digits.length || digits.length > 19 || /[^0-9]/.test(digits)) return false;
  if (digits[0] === "0") return !negative && digits.length === 1;
  const limit = negative ? minimumI64Magnitude : maximumI64;
  return digits.length < limit.length || digits <= limit;
}

/** Display and aggregation projection only; callers must preserve the original model value.
 * Invalid input has a neutral display value; wire boundaries must still reject it explicitly.
 */
export function taskProgressPercent(value: number | string): number {
  if (!isTaskProgressValue(value)) return 0;
  if (typeof value === "number") return Math.max(0, Math.min(100, value));
  if (value[0] === "-") return 0;
  if (value.length >= 3) return 100;
  // Only canonical values from 0 through 99 reach this exact conversion.
  return Number(value);
}
