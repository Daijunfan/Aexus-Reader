import { openAppConfirm } from "../components/common/AppConfirmHost";

export interface ConfirmOptions {
  title: string;
  message: string;
  okLabel: string;
  cancelLabel: string;
  kind?: "warning" | "info" | "error";
}

/** Confirm a destructive or discard action via the unified in-app confirmation modal. */
export function confirmAction(options: ConfirmOptions): Promise<boolean> {
  return openAppConfirm(options);
}
