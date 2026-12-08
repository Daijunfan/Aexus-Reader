import React from "react";
import { Check, Command } from "lucide-react";
import { useAexusStore } from "../../store/useAexusStore";
import { THEME_OPTIONS, type ThemePreset } from "../../types/aexus";

interface Props {
  onClose: () => void;
  anchor?: "left" | "right";
}

export const ThemePopover: React.FC<Props> = ({ onClose, anchor = "left" }) => {
  const { theme, setTheme, settings, setSetting, setShowShortcuts } = useAexusStore();
  const preserveColor = settings["reader.preserve-color-in-dark"] !== "false";
  const algo = settings["review.algorithm"] || "fsrs";

  return (
    <div
      style={{
        position: "fixed",
        top: 66,
        ...(anchor === "right" ? { right: 20 } : { left: 16 }),
        width: 256,
        background: "var(--card-elevated)",
        border: "0.5px solid var(--card-border)",
        borderRadius: 10,
        boxShadow: "var(--shadow-popover)",
        padding: 12,
        zIndex: 800,
      }}
      onClick={(e) => e.stopPropagation()}
    >
      <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 8 }}>
        <span style={{ fontSize: 12.5, fontWeight: 600, color: "var(--primary-text)" }}>界面主题与设置</span>
        <button onClick={onClose} style={{ fontSize: 12, color: "var(--accent)", fontWeight: 500 }}>
          完成
        </button>
      </div>

      {/* 5 Vertical Theme Rows with 20x14 Rounded Swatches + Checkmark (matches LibrarySettingsPopoverView) */}
      <div style={{ display: "flex", flexDirection: "column", gap: 2, marginBottom: 10 }}>
        {THEME_OPTIONS.map((opt) => {
          const active = theme === opt.preset;
          return (
            <button
              key={opt.preset}
              onClick={() => setTheme(opt.preset as ThemePreset)}
              style={{
                height: 30,
                padding: "0 8px",
                borderRadius: 6,
                background: active ? "var(--selection-fill)" : "transparent",
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                fontSize: 12.5,
                color: active ? "var(--accent)" : "var(--primary-text)",
                fontWeight: active ? 500 : 400,
              }}
            >
              <span style={{ display: "flex", alignItems: "center", gap: 9 }}>
                <span
                  style={{
                    width: 20,
                    height: 14,
                    borderRadius: 3,
                    background: opt.fill,
                    border: "0.5px solid rgba(128,128,128,0.4)",
                  }}
                />
                <span>{opt.label}</span>
              </span>
              {active && <Check size={13} color="var(--accent)" />}
            </button>
          );
        })}
      </div>

      <div style={{ height: 0.5, background: "var(--divider)", margin: "8px 0" }} />

      {/* Custom Circle Toggle matching native LibrarySettingsPopoverView */}
      <button
        onClick={() => setSetting("reader.preserve-color-in-dark", preserveColor ? "false" : "true")}
        style={{
          width: "100%",
          padding: "5px 4px",
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          fontSize: 12,
          color: "var(--primary-text)",
          marginBottom: 8,
        }}
      >
        <span>暗黑模式下保留彩图原色</span>
        <span
          style={{
            width: 16,
            height: 16,
            borderRadius: "50%",
            border: preserveColor ? "none" : "1px solid var(--divider)",
            background: preserveColor ? "var(--accent)" : "transparent",
            display: "inline-flex",
            alignItems: "center",
            justifyContent: "center",
          }}
        >
          {preserveColor && <Check size={10} color="#FFFFFF" strokeWidth={2.5} />}
        </span>
      </button>

      <div style={{ marginBottom: 10 }}>
        <div style={{ fontSize: 11.5, color: "var(--secondary-text)", marginBottom: 5 }}>间隔复习调度算法</div>
        <div className="segmented" style={{ width: "100%", display: "grid", gridTemplateColumns: "1fr 1fr" }}>
          <button
            className={algo === "fsrs" ? "active" : ""}
            onClick={() => setSetting("review.algorithm", "fsrs")}
          >
            FSRS v5
          </button>
          <button
            className={algo === "sm2" ? "active" : ""}
            onClick={() => setSetting("review.algorithm", "sm2")}
          >
            SM-2
          </button>
        </div>
      </div>

      <div style={{ height: 0.5, background: "var(--divider)", margin: "8px 0" }} />

      <button
        onClick={() => {
          onClose();
          setShowShortcuts(true);
        }}
        style={{
          width: "100%",
          height: 28,
          padding: "0 6px",
          borderRadius: 6,
          display: "flex",
          alignItems: "center",
          justifyContent: "space-between",
          fontSize: 12,
          color: "var(--secondary-text)",
        }}
        onMouseEnter={(e) => (e.currentTarget.style.background = "var(--hover-fill)")}
        onMouseLeave={(e) => (e.currentTarget.style.background = "transparent")}
      >
        <span style={{ display: "flex", alignItems: "center", gap: 6 }}>
          <Command size={13} /> 快捷键列表
        </span>
        <span style={{ fontSize: 11, color: "var(--muted-text)" }}>⌘/</span>
      </button>
    </div>
  );
};
