import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import test from "node:test";
import { buildSync } from "esbuild";
import { chromium } from "playwright-core";

const root = dirname(import.meta.dirname);
const aiDir = join(root, "src/components/ai");

const executablePath = process.env.CHROME_PATH || (process.platform === "darwin"
  ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  : chromium.executablePath());

const browserOptions = {
  skip: !existsSync(executablePath) && "Set CHROME_PATH to run headless Chromium tests",
};

function loadPureAiModules() {
  const { outputFiles } = buildSync({
    stdin: {
      contents: `
        export * from './aiPageRange';
        export * from './aiQuickActions';
        export * from '../../types/aiAgent';
      `,
      resolveDir: aiDir,
      loader: "tsx",
    },
    platform: "node",
    format: "cjs",
    packages: "external",
    jsx: "automatic",
    bundle: true,
    write: false,
  });
  const mod = { exports: {} };
  new Function("require", "module", outputFiles[0].text)(createRequire(import.meta.url), mod);
  return mod.exports;
}

const {
  parsePageRanges,
  isPageNumberAllowed,
  isZeroBasedPageAllowed,
  formatQuickPageRange,
  formatPolicyBadge,
  resolveQuickActions,
  DEFAULT_AI_PERMISSION_POLICY,
  createPolicyForPreset,
  inferPolicyPreset,
} = loadPureAiModules();

function parseRgba(color) {
  const rgbMatch = color.match(/rgba?\((\d+(?:\.\d+)?),\s*(\d+(?:\.\d+)?),\s*(\d+(?:\.\d+)?)(?:,\s*(\d+(?:\.\d+)?))?\)/);
  if (rgbMatch) {
    return [Number(rgbMatch[1]), Number(rgbMatch[2]), Number(rgbMatch[3]), rgbMatch[4] === undefined ? 1 : Number(rgbMatch[4])];
  }
  const srgbMatch = color.match(/color\(srgb\s+(\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)(?:\s*\/\s*(\d+(?:\.\d+)?))?\)/);
  assert.ok(srgbMatch, `expected rgb/rgba/color(srgb), got ${color}`);
  return [
    Number(srgbMatch[1]) * 255,
    Number(srgbMatch[2]) * 255,
    Number(srgbMatch[3]) * 255,
    srgbMatch[4] === undefined ? 1 : Number(srgbMatch[4]),
  ];
}

function relativeLuminance([r, g, b]) {
  const ch = v => {
    const s = v / 255;
    return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
  };
  return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b);
}

function contrastRatio(fg, bg) {
  const l1 = relativeLuminance(parseRgba(fg));
  const l2 = relativeLuminance(parseRgba(bg));
  return (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05);
}

test("AI page range parser: normalizes intervals, rejects invalid ranges, and enforces allowOnly / deny policies", () => {
  const merged = parsePageRanges("1-5, 4-8， 9, 25", 100);
  assert.equal(merged.valid, true);
  assert.equal(merged.normalized, "1-9, 25");
  assert.equal(merged.pageCount, 10);

  assert.equal(parsePageRanges("0-5", 100).valid, false);
  assert.equal(parsePageRanges("20-10", 100).valid, false);
  assert.equal(parsePageRanges("1-150", 100).valid, false);
  assert.equal(parsePageRanges("abc", 100).valid, false);

  const allowPolicy = {
    ...DEFAULT_AI_PERMISSION_POLICY,
    preset: "scoped",
    pageScope: { mode: "allowOnly", ranges: "1-10, 20", documentId: "doc-1" },
  };
  assert.equal(isPageNumberAllowed(allowPolicy, 5, "doc-1", 50).allowed, true);
  assert.equal(isZeroBasedPageAllowed(allowPolicy, 14, "doc-1", 50).allowed, false);
  assert.equal(isZeroBasedPageAllowed(allowPolicy, 14, "doc-1", 50).pageNumber, 15);
  assert.equal(isZeroBasedPageAllowed(allowPolicy, 19, "doc-1", 50).allowed, true);

  const denyPolicy = {
    ...DEFAULT_AI_PERMISSION_POLICY,
    preset: "scoped",
    pageScope: { mode: "deny", ranges: "12-18", documentId: "doc-1" },
  };
  assert.equal(isZeroBasedPageAllowed(denyPolicy, 14, "doc-1", 50).allowed, false);
  assert.equal(isZeroBasedPageAllowed(denyPolicy, 10, "doc-1", 50).allowed, true);

  assert.equal(formatQuickPageRange("current", 15, 120), "15");
  assert.equal(formatQuickPageRange("around5", 3, 120), "1-8");
  assert.equal(formatQuickPageRange("first20", 1, 12), "1-12");

  const readOnly = createPolicyForPreset("readOnly");
  assert.equal(inferPolicyPreset(readOnly), "readOnly");
  assert.equal(formatPolicyBadge(DEFAULT_AI_PERMISSION_POLICY, zh => zh).tone, "full");
  assert.equal(formatPolicyBadge(readOnly, zh => zh).tone, "readonly");
  assert.equal(formatPolicyBadge(allowPolicy, zh => zh).tone, "scoped");
});

test("AI quick actions: disable actions blocked by capability policy or page scope", () => {
  const docCtx = {
    workspace: "document",
    documentId: "doc-1",
    documentTitle: "Deep Reading",
    documentFormat: "pdf",
    pageIndex: 14,
    pageCount: 100,
  };
  const fullActions = resolveQuickActions(docCtx, DEFAULT_AI_PERMISSION_POLICY);
  assert.ok(fullActions.every(a => a.enabled));

  const readOnly = createPolicyForPreset("readOnly");
  const roActions = resolveQuickActions(docCtx, readOnly);
  assert.ok(roActions.every(a => !a.enabled));

  const scopedBlocked = {
    ...DEFAULT_AI_PERMISSION_POLICY,
    preset: "scoped",
    pageScope: { mode: "allowOnly", ranges: "1-10", documentId: "doc-1" },
  };
  const blockedActions = resolveQuickActions(docCtx, scopedBlocked);
  const excerptAction = blockedActions.find(a => a.id === "excerpt-current");
  assert.equal(excerptAction?.enabled, false);
  assert.match(excerptAction?.disabledReasonZh ?? "", /15/);
});

test("AI Agent Sidebar E2E in real Chromium: Cmd+J focus restore, context strip, page-block badge, permissions, engines, sessions, streaming tool cards & 5 themes", browserOptions, async t => {
  const browser = await chromium.launch({
    executablePath,
    headless: true,
    args: ["--mute-audio", "--disable-background-networking"],
  });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1280, height: 820 } });

  const bundle = buildSync({
    bundle: true,
    write: false,
    format: "iife",
    jsx: "automatic",
    loader: { ".css": "empty" },
    external: ["node:worker_threads"],
    define: { "process.env.NODE_ENV": '"production"' },
    stdin: {
      resolveDir: aiDir,
      loader: "tsx",
      contents: `
        if (typeof Crypto !== "undefined" && !Crypto.prototype.randomUUID) {
          Object.defineProperty(Crypto.prototype, "randomUUID", {
            configurable: true,
            value: () => "00000000-0000-4000-8000-" + Math.random().toString(16).slice(2, 14).padEnd(12, "0"),
          });
        }
        import React, { useEffect } from "react";
        import { createRoot } from "react-dom/client";
        import { AiAgentSidebar } from "./AiAgentSidebar";
        import { AiSidebarToggleButton } from "./AiSidebarToggleButton";
        import { AppConfirmHost } from "../common/AppConfirmHost";
        import { useAexusStore } from "../../store/useAexusStore";
        import { useAiAgentStore } from "../../store/useAiAgentStore";
        import { useAiSyncListener } from "../../store/useAiSyncListener";
        import { desktopCommand, keyCommand } from "../../store/desktopCommands";

        useAexusStore.setState({
          ready: true,
          platform: "macos",
          theme: "lightWhite",
          settings: { language: "zh-CN", theme: "lightWhite" },
          route: { kind: "document", documentId: "doc-1", initialPage: 14 },
          documents: [{
            id: "doc-1",
            title: "操作系统导论",
            filePath: "/tmp/os.pdf",
            format: "pdf",
            pageCount: 120,
            currentPage: 14,
            readingProgress: 0.12,
            fileSize: 1024,
            tags: [],
            bookmarks: [],
            smartCropEnabled: false,
            isPinned: false,
            isTrashed: false,
            createdAt: 1,
            updatedAt: 1,
          }],
        });

        useAiAgentStore.getState().replaceLiveContext({
          workspace: "document",
          documentId: "doc-1",
          documentTitle: "操作系统导论",
          documentFormat: "pdf",
          pageIndex: 14,
          pageCount: 120,
          selectionText: "虚拟内存通过页表实现地址映射",
          activeExcerptId: null,
          activeExcerptText: null,
          studySetId: null,
          studySetTitle: null,
          selectedNodeIds: [],
          selectedNodeTitles: [],
        });

        function Harness() {
          const open = useAiAgentStore(s => s.open);
          useAiSyncListener(true);
          useEffect(() => {
            const onKey = (event: KeyboardEvent) => {
              const id = keyCommand(event);
              if (!id) return;
              event.preventDefault();
              void desktopCommand(id);
            };
            window.addEventListener("keydown", onKey);
            return () => window.removeEventListener("keydown", onKey);
          }, []);
          return (
            <div className="aexus-shell">
              <div className="aexus-workspace-host" style={{ padding: 16 }}>
                <div style={{ display: "flex", gap: 8, alignItems: "center" }}>
                  <button type="button" id="workspace-focus-target" className="pill-btn subtle">工作区焦点按钮</button>
                  <AiSidebarToggleButton className="doc-icon" />
                </div>
                <div className="ar-reader" style={{ marginTop: 16 }}>
                  <p id="reader-text">进程调度与虚拟内存核心机制</p>
                </div>
              </div>
              {open && <AiAgentSidebar />}
              <AppConfirmHost />
            </div>
          );
        }

        window.__aiStore = useAiAgentStore;
        window.__aexusStore = useAexusStore;
        createRoot(document.getElementById("root")!).render(<Harness />);
      `,
    },
  });

  const cssFiles = [
    "contracts/themes.generated.css",
    "src/styles/tokens.css",
    "src/components/common/common.css",
    "src/components/common/AxSelect.css",
    "src/components/common/AppConfirmHost.css",
    "src/components/ai/AiAgentSidebar.css",
    "src/components/ai/AiPermissionPopover.css",
    "src/components/ai/AiMessageFeed.css",
    "src/components/ai/AiComposer.css",
  ];
  const combinedCss = cssFiles.map(file => readFileSync(join(root, file), "utf8")).join("\n");

  await page.setContent(`<!doctype html>
    <html data-theme="lightWhite">
      <head><style>${combinedCss}</style></head>
      <body><div id="root"></div></body>
    </html>`);
  await page.addScriptTag({ content: bundle.outputFiles[0].text });

  // 1. Cmd+J opens sidebar, focuses composer, and Cmd+J while composer is focused closes & restores prior focus (DEV-59)
  await page.locator("#workspace-focus-target").focus();
  await page.keyboard.press("Meta+j");
  await page.locator(".ai-sidebar").waitFor({ state: "visible" });
  await page.waitForFunction(() => document.activeElement?.getAttribute("data-control-id") === "ai.composer_input");

  await page.keyboard.press("Meta+j");
  await page.locator(".ai-sidebar").waitFor({ state: "detached" });
  const restoredId = await page.evaluate(() => document.activeElement?.id);
  assert.equal(restoredId, "workspace-focus-target", "Closing via Cmd+J must restore prior focus synchronously");

  // Reopen via toolbar toggle button
  await page.locator('[data-control-id="ai.toggle_sidebar"]').click();
  await page.locator(".ai-sidebar").waitFor({ state: "visible" });
  await page.waitForFunction(() => document.querySelectorAll(".ai-starter-card").length > 0);

  // 2. Context strip shows doc title, 1-based P.15/120, and sticky selection pill
  const ctxText = await page.locator(".ai-context-strip").textContent();
  assert.match(ctxText ?? "", /操作系统导论/);
  assert.match(ctxText ?? "", /P\.15\/120/);
  await page.locator('[data-ai-selection-pill="true"]').waitFor({ state: "visible" });

  // 3. Permission preset switching -> scoped pages 1-10 triggers amber P.15 blocked badge
  await page.locator('[data-control-id="ai.permission_shield"]').click();
  await page.locator(".ai-perm-popover").waitFor({ state: "visible" });
  await page.locator('.ai-perm-popover [role="radio"][data-value="scoped"]').click();
  const rangeInput = page.locator(".ai-perm-range-input");
  await rangeInput.fill("1-10");
  await page.locator('[data-ai-page-blocked="true"]').waitFor({ state: "visible" });
  const blockedText = await page.locator('[data-ai-page-blocked="true"]').textContent();
  assert.match(blockedText ?? "", /P\.15/);
  assert.equal(await page.locator('[data-ai-quick-action="excerpt-current"]').isDisabled(), true);

  // Inline validation rejects reversed range
  await rangeInput.fill("20-10");
  await page.locator(".ai-perm-validation.is-error").waitFor({ state: "visible" });

  // IME composition Escape must NOT close permission popover
  await page.evaluate(() => {
    const input = document.querySelector(".ai-perm-range-input");
    input?.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true }));
    window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", isComposing: true, bubbles: true, cancelable: true }));
  });
  assert.equal(await page.locator(".ai-perm-popover").isVisible(), true);

  // Switch back to full permission & close popover via post-composition Escape
  await page.evaluate(() => {
    const input = document.querySelector(".ai-perm-range-input");
    input?.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true }));
  });
  await page.locator('.ai-perm-popover [role="radio"][data-value="full"]').click();
  await page.locator('[data-ai-page-blocked="true"]').waitFor({ state: "detached" });
  await page.waitForTimeout(140);
  await page.keyboard.press("Escape");
  await page.locator(".ai-perm-popover").waitFor({ state: "detached" });

  // 4. Engine switching via AxSelect (zero native <select>)
  assert.equal(await page.locator(".ai-sidebar select").count(), 0, "Zero native <select> allowed");
  await page.locator('[data-control-id="ai.engine_select"]').click();
  await page.locator(".ax-select-menu").waitFor({ state: "visible" });
  await page.locator('.ax-select-option:has-text("Codex CLI")').click();
  assert.match((await page.locator('[data-control-id="ai.engine_select"]').textContent()) ?? "", /Codex CLI/);

  // 5. Session creation, rename, switching & deletion via AppConfirmHost
  await page.locator('[data-control-id="ai.session_switcher"]').click();
  await page.locator(".ai-session-popover").waitFor({ state: "visible" });
  await page.locator(".ai-popover-new-btn").click();
  await page.locator(".ai-session-popover").waitFor({ state: "detached" });
  assert.equal(await page.evaluate(() => window.__aiStore.getState().sessions.length), 2);

  // Rename active session inline, then delete via AppConfirmHost (zero window.confirm)
  await page.locator('[data-control-id="ai.session_switcher"]').click();
  await page.locator(".ai-session-popover").waitFor({ state: "visible" });
  await page.locator('.ai-session-row.is-active button[aria-label="重命名"]').click();
  const renameInput = page.locator(".ai-session-rename-input");
  await renameInput.fill("操作系统精读会话");
  await renameInput.press("Enter");
  await page.waitForFunction(() => document.querySelector(".ai-session-pill-label")?.textContent === "操作系统精读会话");
  await page.locator('.ai-session-row.is-active button[aria-label="删除"]').click();
  await page.locator('.ax-confirm-dialog[role="alertdialog"]').waitFor({ state: "visible" });
  await page.locator('.ax-confirm-dialog button.ax-confirm-ok').click();
  await page.waitForFunction(() => window.__aiStore.getState().sessions.length === 1);
  await page.keyboard.press("Escape");
  await page.locator(".ai-session-popover").waitFor({ state: "detached" });

  // 5b. Custom CLI engine dialog via AxSelect -> CommonDialog
  await page.locator('[data-control-id="ai.engine_select"]').click();
  await page.locator(".ax-select-menu").waitFor({ state: "visible" });
  await page.locator('.ax-select-option:has-text("配置自定义 CLI")').click();
  await page.locator("dialog.ax-dialog[open]").waitFor({ state: "visible" });
  await page.locator(".ai-custom-form input").nth(0).fill("Local MyAgent");
  await page.locator(".ai-custom-form input").nth(1).fill("/usr/local/bin/my-agent");
  await page.locator('.ai-custom-form button[type="submit"]').click();
  await page.locator("dialog.ax-dialog[open]").waitFor({ state: "detached" });
  assert.match((await page.locator('[data-control-id="ai.engine_select"]').textContent()) ?? "", /Local MyAgent/);

  // 6. Send message & verify streaming reasoning, tool call card, Markdown + deep-link chip, plus policy-denied tool card
  const composer = page.locator('[data-control-id="ai.composer_input"]');
  await composer.fill("总结当前页核心概念");
  await composer.press("Enter");
  await page.locator('.ai-msg-assistant[data-ai-status="completed"]').waitFor({ state: "visible" });
  assert.equal(await page.locator(".ai-reasoning").count(), 1);
  assert.equal(await page.locator('.ai-tool-card[data-ai-tool-status="success"]').count(), 1);
  assert.equal(await page.locator(".ai-deeplink-chip").count(), 1);

  // Inject a policy-denied tool call event to verify calm amber shield rendering
  await page.evaluate(() => {
    const state = window.__aiStore.getState();
    const sessionId = state.activeSessionId;
    const msg = state.messagesBySession[sessionId].at(-1);
    window.dispatchEvent(new CustomEvent("aexus://ai-stream", {
      detail: {
        runId: "policy-test-run",
        sessionId,
        messageId: msg.id,
        seq: 1,
        kind: "toolCompleted",
        toolId: "blocked-tool-1",
        toolName: "doc.page-text",
        toolSummary: "第 15 页受权限策略拦截",
        status: "denied",
        output: "POLICY_DENIED: page 15 is outside allowed range 1-10",
      },
    }));
  });
  await page.locator('.ai-tool-card[data-ai-tool-status="denied"]').waitFor({ state: "visible" });

  // 7. Resize sash + double-click reset + narrow viewport floating overlay
  const initialBox = await page.locator(".ai-sidebar").boundingBox();
  assert.ok(initialBox && Math.abs(initialBox.width - 380) <= 2, `expected 380px default width, got ${initialBox?.width}`);
  await page.evaluate(() => window.__aiStore.getState().setWidth(460, false));
  const resizedBox = await page.locator(".ai-sidebar").boundingBox();
  assert.ok(resizedBox && Math.abs(resizedBox.width - 460) <= 2);
  await page.locator(".ai-sash").dblclick();
  const resetBox = await page.locator(".ai-sidebar").boundingBox();
  assert.ok(resetBox && Math.abs(resetBox.width - 380) <= 2);

  await page.setViewportSize({ width: 820, height: 760 });
  await page.waitForFunction(() => document.querySelector(".ai-sidebar")?.getAttribute("data-floating") === "true");
  await page.setViewportSize({ width: 1280, height: 820 });
  await page.waitForFunction(() => document.querySelector(".ai-sidebar")?.getAttribute("data-floating") === "false");

  // 8. 5-Theme visual sanity: opaque surfaces, zero backdrop-filter, >= 4.5:1 contrast, zero horizontal overflow
  const themes = ["lightWhite", "darkBlack", "softGray", "warmParchment", "eyeCareGreen"];
  for (const theme of themes) {
    await page.evaluate(next => {
      document.documentElement.dataset.theme = next;
    }, theme);
    const metrics = await page.evaluate(() => {
      const sidebar = document.querySelector(".ai-sidebar");
      const header = document.querySelector(".ai-header");
      const sendBtn = document.querySelector('[data-control-id="ai.send_message"]');
      const prose = document.querySelector(".ai-msg-prose");
      const sStyle = getComputedStyle(sidebar);
      const hStyle = getComputedStyle(header);
      const bStyle = getComputedStyle(sendBtn);
      const pStyle = getComputedStyle(prose);
      return {
        sidebarBg: sStyle.backgroundColor,
        backdropFilter: sStyle.backdropFilter,
        headerColor: hStyle.color,
        headerBg: hStyle.backgroundColor,
        sendFg: bStyle.color,
        sendBg: bStyle.backgroundColor,
        proseFg: pStyle.color,
        overflow: sidebar.scrollWidth - sidebar.clientWidth,
      };
    });
    assert.equal(parseRgba(metrics.sidebarBg)[3], 1, `${theme}: sidebar background must be 100% opaque`);
    assert.ok(!metrics.backdropFilter || metrics.backdropFilter === "none", `${theme}: zero backdrop-filter`);
    assert.ok(metrics.overflow <= 1, `${theme}: sidebar should have no horizontal overflow (${metrics.overflow}px)`);
    assert.ok(contrastRatio(metrics.proseFg, metrics.sidebarBg) >= 4.5, `${theme}: assistant prose contrast >= 4.5:1`);
    assert.ok(contrastRatio(metrics.sendFg, metrics.sendBg) >= 4.5, `${theme}: send button contrast >= 4.5:1`);
  }
});
