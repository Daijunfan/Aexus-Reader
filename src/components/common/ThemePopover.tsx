import React from "react";
import { useAexusStore } from "../../store/useAexusStore";
import { THEME_OPTIONS } from "../../types/aexus";
import { Check, Moon, ShieldCheck } from "lucide-react";

interface Props {
  onClose: () => void;
}

export const ThemePopover: React.FC<Props> = ({ onClose }) => {
  const { theme, setTheme, settings, setSetting, pdfiumAvailable, appVersion, platform } =
    useAexusStore();
  const preserveImg = (settings["reader.preserve-image-colors"] ?? "true") === "true";
  const algorithm = settings["review.algorithm"] ?? "fsrs";

  return (
    <div
      style={{
        position: "fixed",
        top: 44,
        left: 16,
        width: 276,
        background: "var(--card-elevated)",
        border: "1px solid var(--card-border)",
        borderRadius: 12,
        boxShadow: "var(--shadow-popover)",
        padding: 14,
        zIndex: 800,
      }}
      onClick={(e) => e.stopPropagation()}
    >
      <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 10 }}>
        <span style={{ fontWeight: 600, fontSize: 13 }}>护眼阅读主题</span>
        <button className="icon-btn" onClick={onClose} style={{ fontSize: 11 }}>
          完成
        </button>
      </div>

      <div style={{ display: "grid", gridTemplateColumns: "repeat(5, 1fr)", gap: 8, marginBottom: 14 }}>
        {THEME_OPTIONS.map((opt) => {
          const active = theme === opt.preset;
          return (
            <button
              key={opt.preset}
              onClick={() => setTheme(opt.preset)}
              style={{
                display: "flex",
                flexDirection: "column",
                alignItems: "center",
                gap: 5,
                padding: "4px 2px",
                borderRadius: 8,
                background: active ? "var(--selection-fill)" : "transparent",
              }}
              title={opt.label}
            >
              <span
                style={{
                  width: 30,
                  height: 30,
                  borderRadius: "50%",
                  background: opt.fill,
                  border: active ? "2px solid var(--accent)" : `1.5px solid ${opt.border}`,
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "center",
                  boxShadow: "0 1px 3px rgba(0,0,0,0.12)",
                }}
              >
                {active && (
                  <Check
                    size={14}
                    color={opt.preset === "darkBlack" ? "#FFFFFF" : "#458FF4"}
                    strokeWidth={2.5}
                  />
                )}
              </span>
              <span style={{ fontSize: 11, color: active ? "var(--accent)" : "var(--secondary-text)" }}>
                {opt.label}
              </span>
            </button>
          );
        })}
      </div>

      <div style={{ height: 1, background: "var(--divider)", margin: "10px 0" }} />

      <label
        style={{
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          padding: "6px 2px",
          cursor: "pointer",
          fontSize: 12,
        }}
      >
        <span style={{ display: "flex", alignItems: "center", gap: 6 }}>
          <Moon size={13} />
          暗黑模式下保留彩图原色
        </span>
        <input
          type="checkbox"
          checked={preserveImg}
          onChange={(e) => setSetting("reader.preserve-image-colors", e.target.checked ? "true" : "false")}
        />
      </label>

      <div
        style={{
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          padding: "8px 2px 4px",
          fontSize: 12,
        }}
      >
        <span>复习算法</span>
        <div className="segmented">
          <button
            className={algorithm === "fsrs" ? "active" : ""}
            onClick={() => setSetting("review.algorithm", "fsrs")}
          >
            FSRS v5
          </button>
          <button
            className={algorithm === "sm2" ? "active" : ""}
            onClick={() => setSetting("review.algorithm", "sm2")}
          >
            SM-2
          </button>
        </div>
      </div>

      <div style={{ height: 1, background: "var(--divider)", margin: "10px 0 8px" }} />

      <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 11, color: "var(--muted-text)" }}>
        <span style={{ display: "flex", alignItems: "center", gap: 4 }}>
          <ShieldCheck size={12} color="var(--status-success)" />
          PDFium {pdfiumAvailable ? "已就绪" : "回退模式"}
        </span>
        <span>
          v{appVersion} · {platform}
        </span>
      </div>
    </div>
  );
};
