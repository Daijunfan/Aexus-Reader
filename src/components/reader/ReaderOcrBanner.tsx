import { ScanText, SlidersHorizontal, X } from "lucide-react";
import { useText } from "../../store/i18n";
import "./ReaderOcrPanel.css";

export interface ReaderOcrBannerProps {
  busy?: boolean;
  onScanCurrentPage: () => void;
  onScanDocument: () => void;
  onOpenPanel: () => void;
  onDismiss: () => void;
}

export function ReaderOcrBanner({
  busy = false,
  onScanCurrentPage,
  onScanDocument,
  onOpenPanel,
  onDismiss,
}: ReaderOcrBannerProps) {
  const t = useText();
  return (
    <div
      className="ar-ocr-banner"
      data-control-id="reader.ocr.banner"
      role="status"
      aria-live="polite"
    >
      <span className="ar-ocr-banner-copy">
        <ScanText size={14} aria-hidden="true" />
        <span>
          {t(
            "当前页疑似扫描件，未检测到可选文字",
            "This page appears scanned with no selectable text",
          )}
        </span>
      </span>
      <div className="ar-ocr-banner-actions">
        <button
          type="button"
          className="ar-ocr-banner-btn ar-ocr-banner-primary"
          data-control-id="reader.ocr.banner.scanCurrentPage"
          disabled={busy}
          onClick={onScanCurrentPage}
        >
          {t("识别当前页", "Scan current page")}
        </button>
        <button
          type="button"
          className="ar-ocr-banner-btn"
          data-control-id="reader.ocr.banner.scanDocument"
          disabled={busy}
          onClick={onScanDocument}
        >
          {t("识别整本 PDF", "Scan full PDF")}
        </button>
        <button
          type="button"
          className="ar-ocr-banner-btn"
          data-control-id="reader.ocr.openPanel"
          onClick={onOpenPanel}
        >
          <SlidersHorizontal size={12} aria-hidden="true" />
          <span>{t("OCR 设置", "OCR settings")}</span>
        </button>
        <button
          type="button"
          className="ar-ocr-banner-dismiss"
          data-control-id="reader.ocr.dismissBanner"
          aria-label={t("关闭提示", "Dismiss notice")}
          title={t("关闭提示", "Dismiss notice")}
          onClick={onDismiss}
        >
          <X size={13} aria-hidden="true" />
        </button>
      </div>
    </div>
  );
}
