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
        export * from './AexusAgentIcon';
        export * from './aiContextEquality';
        export * from './aiDisplayFormat';
        export * from './aiPageRange';
        export * from './aiQuickActions';
        export * from '../review/reviewWorkspaceHelpers';
        export * from '../../types/aiAgent';
      `,
      resolveDir: aiDir,
      loader: "tsx",
    },
    platform: "node",
    format: "cjs",
    packages: "external",
    jsx: "automatic",
    loader: { ".css": "empty" },
    bundle: true,
    write: false,
  });
  const mod = { exports: {} };
  const req = createRequire(import.meta.url);
  new Function("require", "module", outputFiles[0].text)(id => (id.endsWith(".css") ? {} : req(id)), mod);
  return mod.exports;
}

const {
  normalizeEngineKind,
  resolveActiveAiEngineId,
  isLiveContextEqual,
  formatEngineVersion,
  sanitizeToolSummary,
  sanitizeDeepLinkLabel,
  isDefaultSessionTitle,
  formatSessionTitle,
  classifyToolDomain,
  formatContextMetaParts,
  formatSessionTimestamp,
  parsePageRanges,
  isPageNumberAllowed,
  isZeroBasedPageAllowed,
  formatQuickPageRange,
  formatPolicyBadge,
  resolveQuickActions,
  getHeroDescription,
  getComposerPlaceholder,
  splitMarkdownCodeBlocks,
  DEFAULT_AI_PERMISSION_POLICY,
  createPolicyForPreset,
  inferPolicyPreset,
  buildAiReviewCardPayload,
  sanitizeUnflippedCardTitle,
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

test("AI display formatters: normalize CLI version, deduplicate tool emoji/status, strip duplicate deep-link arrows, detect default session titles", () => {
  assert.equal(formatEngineVersion("2.1.335"), "v2.1.335");
  assert.equal(formatEngineVersion("codex-cli 0.118.0"), "v0.118.0");
  assert.equal(formatEngineVersion("v1.6.3 (agy)"), "v1.6.3");
  assert.equal(formatEngineVersion("--version"), "");
  assert.equal(formatEngineVersion("codex-cli"), "");
  assert.equal(formatEngineVersion("custom"), "");
  assert.equal(formatEngineVersion(null), "");

  assert.equal(sanitizeToolSummary("🚫 已由权限策略拦截", "denied", "已由权限策略拦截", "doc.page-text"), "doc.page-text");
  assert.equal(sanitizeToolSummary("🚫 已由权限策略拦截：P.15", "denied", "已由权限策略拦截", "doc.page-text"), "P.15");
  assert.equal(sanitizeToolSummary("📖 读取第 15 页", "running", "执行中…", "doc.page-text"), "读取第 15 页");

  assert.equal(sanitizeDeepLinkLabel("跳至 P.15 →"), "跳至 P.15");
  assert.equal(sanitizeDeepLinkLabel("查看脑图 → ↗"), "查看脑图");
  assert.equal(sanitizeDeepLinkLabel("跳至 P.15"), "跳至 P.15");

  assert.equal(isDefaultSessionTitle("新对话"), true);
  assert.equal(isDefaultSessionTitle("New chat"), true);
  assert.equal(isDefaultSessionTitle("New Chat"), true);
  assert.equal(isDefaultSessionTitle("  "), true);
  assert.equal(isDefaultSessionTitle("总结第 15 页"), false);
});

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
  // Cross-doc AllowOnly must fail closed (matching Rust ai_policy.rs)
  const crossDocAllow = isPageNumberAllowed(allowPolicy, 5, "doc-2", 50);
  assert.equal(crossDocAllow.allowed, false);
  assert.equal(crossDocAllow.reason, "other_document");

  const denyPolicy = {
    ...DEFAULT_AI_PERMISSION_POLICY,
    preset: "scoped",
    pageScope: { mode: "deny", ranges: "12-18", documentId: "doc-1" },
  };
  assert.equal(isZeroBasedPageAllowed(denyPolicy, 14, "doc-1", 50).allowed, false);
  assert.equal(isZeroBasedPageAllowed(denyPolicy, 10, "doc-1", 50).allowed, true);
  assert.equal(isZeroBasedPageAllowed(denyPolicy, 14, "doc-2", 50).allowed, true);
  // Invalid range in Deny mode must fail closed (matching Rust ai_policy.rs)
  const invalidDeny = {
    ...DEFAULT_AI_PERMISSION_POLICY,
    preset: "scoped",
    pageScope: { mode: "deny", ranges: "1-", documentId: "doc-1" },
  };
  assert.equal(isPageNumberAllowed(invalidDeny, 5, "doc-1", 50).allowed, false);
  assert.equal(isPageNumberAllowed(invalidDeny, 5, "doc-1", 50).reason, "invalid_range");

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
            value: () =>
              Math.random().toString(16).slice(2, 10).padEnd(8, "0")
              + "-0000-4000-8000-"
              + Math.random().toString(16).slice(2, 14).padEnd(12, "0"),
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
        import { publishAiReaderPage } from "./useAiWorkspaceContext";
        import { aiAgentApi } from "../../api/aiAgent";
        import { desktopCommand, keyCommand, nativeAccelerator } from "../../store/desktopCommands";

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
        window.__aiApi = aiAgentApi;
        window.__publishAiReaderPage = publishAiReaderPage;
        window.__nativeAccelerator = nativeAccelerator;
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
    "src/components/ai/AiSidebarToggleButton.css",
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
  await page.locator('dialog.ax-confirm-scrim[role="alertdialog"]').waitFor({ state: "visible" });
  await page.locator('.ax-confirm-dialog button.ax-confirm-ok').click();
  await page.waitForFunction(() => window.__aiStore.getState().sessions.length === 1);
  await page.keyboard.press("Escape");
  await page.locator(".ai-session-popover").waitFor({ state: "detached" });

  // 5b. Custom CLI engine dialog via AxSelect -> CommonDialog + hover contrast on primary Save button
  await page.locator('[data-control-id="ai.engine_select"]').click();
  await page.locator(".ax-select-menu").waitFor({ state: "visible" });
  await page.locator('.ax-select-option:has-text("配置自定义 CLI")').click();
  await page.locator("dialog.ax-dialog[open]").waitFor({ state: "visible" });
  const saveBtn = page.locator('.ai-custom-form button[type="submit"]');
  await saveBtn.hover();
  const hoverColors = await saveBtn.evaluate(el => {
    const s = getComputedStyle(el);
    return { fg: s.color, bg: s.backgroundColor };
  });
  assert.ok(contrastRatio(hoverColors.fg, hoverColors.bg) >= 4.5, "Custom CLI Save button must retain >= 4.5:1 contrast on hover");
  await page.locator(".ai-custom-form input").nth(0).fill("Local MyAgent");
  await page.locator(".ai-custom-form input").nth(1).fill("/usr/local/bin/my-agent");
  await saveBtn.click();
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

  // Inject a running -> denied tool transition on a streaming assistant message to verify auto-expand + calm amber shield rendering
  await page.evaluate(() => {
    const state = window.__aiStore.getState();
    const sessionId = state.activeSessionId;
    window.dispatchEvent(new CustomEvent("aexus://ai-stream", {
      detail: {
        runId: "policy-test-run",
        sessionId,
        messageId: "policy-test-msg",
        seq: 1,
        kind: "toolStarted",
        toolId: "blocked-tool-1",
        toolName: "doc.page-text",
        toolSummary: "尝试读取第 15 页",
        command: "aexus-reader doc page-text doc-1 14",
      },
    }));
  });
  await page.locator('.ai-tool-card[data-ai-tool-status="running"]').waitFor({ state: "visible" });
  // Check running status badge contrast in light theme before transitioning to denied
  const runningContrast = await page.evaluate(() => {
    const el = document.querySelector(".ai-tool-status.is-running");
    const card = document.querySelector(".ai-tool-card");
    return { fg: getComputedStyle(el).color, bg: getComputedStyle(card).backgroundColor };
  });
  assert.ok(contrastRatio(runningContrast.fg, runningContrast.bg) >= 4.5, "Running tool status text must meet WCAG AA >= 4.5:1");

  await page.evaluate(() => {
    const state = window.__aiStore.getState();
    const sessionId = state.activeSessionId;
    window.dispatchEvent(new CustomEvent("aexus://ai-stream", {
      detail: {
        runId: "policy-test-run",
        sessionId,
        messageId: "policy-test-msg",
        seq: 2,
        kind: "toolCompleted",
        toolId: "blocked-tool-1",
        toolName: "doc.page-text",
        toolSummary: "第 15 页受权限策略拦截",
        status: "denied",
        output: "POLICY_DENIED: page 15 is outside allowed range 1-10",
      },
    }));
    window.dispatchEvent(new CustomEvent("aexus://ai-stream", {
      detail: {
        runId: "policy-test-run",
        sessionId,
        messageId: "policy-test-msg",
        seq: 3,
        kind: "turnCompleted",
      },
    }));
  });
  await page.locator('.ai-tool-card[data-ai-tool-status="denied"] .ai-tool-body').waitFor({ state: "visible" });

  // 6b. Audit regression checks: P0 fast-stream race, double-submit guard, deleted-session stream drop, model debounce isolation
  const auditChecks = await page.evaluate(async () => {
    const store = window.__aiStore;
    const api = window.__aiApi;
    const origSend = api.sendMessage.bind(api);
    let sendCalls = 0;

    // P0 fast-stream race + P1 double-submit guard
    const sid = store.getState().activeSessionId;
    api.sendMessage = req => {
      sendCalls += 1;
      const runId = "fast-run-1";
      const asstId = "fast-asst-1";
      const now = new Date().toISOString();
      // Emit full stream BEFORE sendMessage promise resolves!
      window.dispatchEvent(new CustomEvent("aexus://ai-stream", {
        detail: { runId, sessionId: req.sessionId, messageId: asstId, seq: 1, kind: "turnStarted" },
      }));
      window.dispatchEvent(new CustomEvent("aexus://ai-stream", {
        detail: { runId, sessionId: req.sessionId, messageId: asstId, seq: 2, kind: "textDelta", text: "Fast streamed reply" },
      }));
      window.dispatchEvent(new CustomEvent("aexus://ai-stream", {
        detail: { runId, sessionId: req.sessionId, messageId: asstId, seq: 3, kind: "turnCompleted" },
      }));
      return new Promise(resolve => {
        setTimeout(() => {
          resolve({
            runId,
            sessionId: req.sessionId,
            userMessage: { id: "fast-u-1", sessionId: req.sessionId, role: "user", content: req.prompt, reasoning: null, status: "completed", error: null, contextSnapshot: null, toolCalls: [], deepLinks: [], createdAt: now },
            assistantMessage: { id: asstId, sessionId: req.sessionId, role: "assistant", content: "", reasoning: null, status: "streaming", error: null, contextSnapshot: null, toolCalls: [], deepLinks: [], createdAt: now },
          });
        }, 30);
      });
    };

    const p1 = store.getState().sendMessage("Fast race test");
    const p2 = store.getState().sendMessage("Duplicate submit should be blocked");
    await Promise.all([p1, p2]);
    api.sendMessage = origSend;

    const afterFast = store.getState();
    const fastMsg = (afterFast.messagesBySession[sid] ?? []).find(m => m.id === "fast-asst-1");
    const fastRunningLocked = Boolean(afterFast.runningSessionIds[sid]);
    const lastSeqEvicted = !("fast-run-1" in afterFast.lastSeqByRun);

    // P1 deleted-session stream drop
    const ghostId = "deleted-ghost-session";
    window.dispatchEvent(new CustomEvent("aexus://ai-stream", {
      detail: { runId: "ghost-run", sessionId: ghostId, messageId: "ghost-msg", seq: 1, kind: "turnStarted" },
    }));
    const ghostResurrected = Boolean(store.getState().messagesBySession[ghostId] || store.getState().runningSessionIds[ghostId]);

    // P1 engine switch clears model
    await store.getState().updateActiveEngine("claude", "sonnet");
    const modelBeforeSwitch = store.getState().sessions.find(s => s.id === sid)?.model;
    await store.getState().updateActiveEngine("codex", null);
    const modelAfterSwitch = store.getState().sessions.find(s => s.id === sid)?.model;

    return {
      sendCalls,
      fastContent: fastMsg?.content ?? "",
      fastStatus: fastMsg?.status ?? "",
      fastRunningLocked,
      lastSeqEvicted,
      ghostResurrected,
      modelBeforeSwitch,
      modelAfterSwitch,
    };
  });
  assert.equal(auditChecks.sendCalls, 1, "Double submit must invoke sendMessage only once");
  assert.equal(auditChecks.fastContent, "Fast streamed reply", "Fast stream text must not be clobbered by late sendMessage resolution");
  assert.equal(auditChecks.fastStatus, "completed", "Fast stream completed status must be preserved");
  assert.equal(auditChecks.fastRunningLocked, false, "runningSessionIds must not lock after fast turnCompleted");
  assert.equal(auditChecks.lastSeqEvicted, true, "lastSeqByRun must evict finished runId");
  assert.equal(auditChecks.ghostResurrected, false, "Stream events for deleted/unknown sessions must be dropped");
  assert.equal(auditChecks.modelBeforeSwitch, "sonnet");
  assert.equal(auditChecks.modelAfterSwitch, null, "Switching engine must clear incompatible model");

  // 6c. Model debounce isolation: typing model on session A then switching to session B must NOT overwrite session B
  const modelInput = page.locator('[data-control-id="ai.model_input"]');
  await modelInput.fill("gpt-5.4-preview");
  await page.locator('[data-control-id="ai.new_session"]').click();
  await page.waitForTimeout(360);
  const debounceIsolation = await page.evaluate(() => {
    const s = window.__aiStore.getState();
    const active = s.sessions.find(x => x.id === s.activeSessionId);
    return { activeModel: active?.model ?? null };
  });
  assert.equal(debounceIsolation.activeModel, null, "Debounced model edit from prior session must not leak into new session");
  // Switch back to the original session that has the deep-link chip for 5-theme checks
  await page.evaluate(async () => {
    const s = window.__aiStore.getState();
    const withMessages = s.sessions.find(x => (s.messagesBySession[x.id] ?? []).length > 0);
    if (withMessages) await s.selectSession(withMessages.id);
  });
  await page.locator(".ai-msg-prose").first().waitFor({ state: "visible" });

  // 6d. Selection provenance isolation, immediate model flush before send, message.error rendering, invalid range debounce guard & headlessHost Cmd+J
  const judgeChecks = await page.evaluate(async () => {
    const store = window.__aiStore;
    const appStore = window.__aexusStore;
    const sid = store.getState().activeSessionId;

    // Headless Cmd+J must not defer to nonexistent macOS native menu
    appStore.setState({ headlessHost: true, platform: "macos" });
    const headlessCmdJNative = window.__nativeAccelerator("view.toggle_ai_sidebar");
    appStore.setState({ headlessHost: false });

    // Cross-page selection clearing via publishAiReaderPage
    store.getState().setLiveContext({
      documentId: "doc-1",
      pageIndex: 6,
      selectionText: "SECRET P7",
      selectionDocumentId: "doc-1",
      selectionPageIndex: 6,
    });
    window.__publishAiReaderPage("doc-1", 0, 120);
    const afterPageChangeSel = store.getState().liveContext.selectionText;

    // Blocked-page selection pill must stay hidden even if pageIndex is allowed
    await store.getState().updateActivePolicy({
      preset: "scoped",
      pageScope: { mode: "allowOnly", ranges: "1-3", documentId: "doc-1" },
      capabilities: { read: true, excerpt: true, outline: true, mindmap: true, studyset: true },
    });
    store.getState().setLiveContext({
      documentId: "doc-1",
      pageIndex: 0,
      selectionText: "BLOCKED P7 TEXT",
      selectionDocumentId: "doc-1",
      selectionPageIndex: 6,
    });
    await new Promise(r => setTimeout(r, 30));
    const blockedSelPillCount = document.querySelectorAll('[data-ai-selection-pill="true"]').length;

    // Restore full policy & check updateSession clears stale store.error
    store.setState({ error: "Stale error banner" });
    await store.getState().updateActivePolicy({
      preset: "full",
      pageScope: { mode: "all", ranges: "", documentId: null },
      capabilities: { read: true, excerpt: true, outline: true, mindmap: true, studyset: true },
    });
    const errorAfterSuccess = store.getState().error;

    // message.error must render even if status is completed
    const errMsgId = "err-completed-msg";
    store.setState(s => ({
      messagesBySession: {
        ...s.messagesBySession,
        [sid]: [
          ...(s.messagesBySession[sid] ?? []),
          {
            id: errMsgId,
            sessionId: sid,
            role: "assistant",
            content: "",
            reasoning: null,
            status: "completed",
            error: "Structured exit-0 error",
            contextSnapshot: null,
            toolCalls: [],
            deepLinks: [],
            createdAt: new Date().toISOString(),
          },
        ],
      },
    }));
    await new Promise(r => setTimeout(r, 30));
    const renderedErr = Array.from(document.querySelectorAll(".ai-msg-error")).some(el =>
      el.textContent?.includes("Structured exit-0 error"),
    );

    return {
      headlessCmdJNative,
      afterPageChangeSel,
      blockedSelPillCount,
      errorAfterSuccess,
      renderedErr,
    };
  });
  assert.equal(judgeChecks.headlessCmdJNative, false, "headlessHost must let DOM keydown handle Cmd+J");
  assert.equal(judgeChecks.afterPageChangeSel, null, "publishAiReaderPage must clear selectionText when changing pages");
  assert.equal(judgeChecks.blockedSelPillCount, 0, "Blocked-page selectionText must never render as sendable pill on allowed page");
  assert.equal(judgeChecks.errorAfterSuccess, null, "Successful updateSession must clear stale error banner");
  assert.equal(judgeChecks.renderedErr, true, "Assistant message.error must always render even when status !== error");

  // Immediate model flush before send: type model and immediately press send without waiting 280ms
  await page.evaluate(() => {
    const orig = window.__aiApi.updateSession.bind(window.__aiApi);
    window.__flushedModels = [];
    window.__aiApi.updateSession = async (id, patch) => {
      if (patch.model !== undefined) window.__flushedModels.push(patch.model);
      return orig(id, patch);
    };
    window.__restoreUpdateSession = () => { window.__aiApi.updateSession = orig; };
  });
  await page.locator('[data-control-id="ai.model_input"]').fill("claude-opus-4-6");
  await page.locator('[data-control-id="ai.composer_input"]').fill("Test flush model");
  await page.locator('[data-control-id="ai.send_message"]').click();
  await page.waitForTimeout(60);
  const flushResult = await page.evaluate(() => {
    const seen = [...window.__flushedModels];
    window.__restoreUpdateSession();
    return seen;
  });
  assert.ok(flushResult.includes("claude-opus-4-6"), `Pending model draft must flush immediately before send (saw ${JSON.stringify(flushResult)})`);
  await page.waitForTimeout(220);

  // 6e. Mid-send session switch pins message strictly to original session A, and failed model save aborts send
  const sessionRaceResult = await page.evaluate(async () => {
    const store = window.__aiStore;
    const origUpdate = window.__aiApi.updateSession.bind(window.__aiApi);
    const origSend = window.__aiApi.sendMessage.bind(window.__aiApi);
    const sessionA = await store.getState().createSession({ title: "Race Session A" });
    const sessionB = await store.getState().createSession({ title: "Race Session B" });
    await store.getState().selectSession(sessionA.id);
    window.__raceTargets = [];
    window.__raceSendCalls = 0;
    let releaseUpdate;
    window.__aiApi.updateSession = async (id, patch) => {
      await new Promise(resolve => { releaseUpdate = resolve; });
      return origUpdate(id, patch);
    };
    window.__aiApi.sendMessage = async (req) => {
      window.__raceSendCalls += 1;
      window.__raceTargets.push(req.sessionId);
      return origSend(req);
    };
    window.__releaseRaceUpdate = () => releaseUpdate?.();
    window.__restoreRaceApi = () => {
      window.__aiApi.updateSession = origUpdate;
      window.__aiApi.sendMessage = origSend;
    };
    return { aId: sessionA.id, bId: sessionB.id };
  });
  await page.locator('[data-control-id="ai.model_input"]').fill("sonnet-race");
  await page.locator('[data-control-id="ai.composer_input"]').fill("Must land in Session A");
  await page.locator('[data-control-id="ai.send_message"]').click();
  await page.waitForTimeout(30);
  // Switch active session to B while updateSession(A) is still pending!
  await page.evaluate(async bId => {
    await window.__aiStore.getState().selectSession(bId);
    window.__releaseRaceUpdate();
  }, sessionRaceResult.bId);
  await page.waitForTimeout(120);
  const raceCheck = await page.evaluate(() => ({
    targets: [...window.__raceTargets],
    calls: window.__raceSendCalls,
  }));
  assert.deepEqual(raceCheck.targets, [sessionRaceResult.aId], "Mid-send session switch must still deliver message strictly to Session A");

  // Failed model save must abort send without calling ai_send_message and surface error banner
  await page.evaluate(async aId => {
    window.__raceSendCalls = 0;
    window.__raceTargets = [];
    await window.__aiStore.getState().selectSession(aId);
    window.__aiApi.updateSession = async () => {
      throw new Error("Simulated model persistence failure");
    };
  }, sessionRaceResult.aId);
  await page.locator('[data-control-id="ai.model_input"]').fill("broken-model");
  await page.locator('[data-control-id="ai.composer_input"]').fill("Must abort on failed model save");
  await page.locator('[data-control-id="ai.send_message"]').click();
  await page.waitForTimeout(60);
  const abortCheck = await page.evaluate(() => {
    const res = {
      calls: window.__raceSendCalls,
      error: window.__aiStore.getState().error,
      bannerVisible: Boolean(document.querySelector(".ai-error-banner")),
    };
    window.__restoreRaceApi();
    window.__aiStore.getState().clearError();
    return res;
  });
  assert.equal(abortCheck.calls, 0, "Failed model save must abort sendMessage");
  assert.match(abortCheck.error ?? "", /Simulated model persistence failure/);
  assert.equal(abortCheck.bannerVisible, true, "Failed model save must show error banner");

  // 6f. Round 3 Concurrency L1 invariants:
  // (a) Overlapping model edit (nn -> nny [blocked] -> nn -> Send) must dispatch nn, never nny
  const overlapSetup = await page.evaluate(async () => {
    const store = window.__aiStore;
    const origUpdate = window.__aiApi.updateSession.bind(window.__aiApi);
    const origSend = window.__aiApi.sendMessage.bind(window.__aiApi);
    const sess = await store.getState().createSession({ title: "Overlap Model Session", model: "nn" });
    await store.getState().selectSession(sess.id);
    window.__overlapLog = [];
    window.__overlapSent = [];
    let releaseNny;
    window.__aiApi.updateSession = async (id, patch) => {
      window.__overlapLog.push({ op: "start", model: patch.model });
      if (patch.model === "nny") {
        await new Promise(resolve => { releaseNny = resolve; });
      }
      const res = await origUpdate(id, patch);
      window.__overlapLog.push({ op: "end", model: res.model });
      return res;
    };
    window.__aiApi.sendMessage = async req => {
      const storedModel = store.getState().sessions.find(s => s.id === req.sessionId)?.model ?? null;
      window.__overlapSent.push({ sessionId: req.sessionId, reqModel: req.model, storedModel });
      return origSend(req);
    };
    window.__releaseNny = () => releaseNny?.();
    window.__restoreOverlap = () => {
      window.__aiApi.updateSession = origUpdate;
      window.__aiApi.sendMessage = origSend;
    };
    return sess.id;
  });
  await page.locator('[data-control-id="ai.model_input"]').fill("nny");
  await page.waitForTimeout(320); // debounce fires blocked nny updateSession
  await page.locator('[data-control-id="ai.model_input"]').fill("nn");
  await page.locator('[data-control-id="ai.composer_input"]').fill("Use restored nn");
  await page.locator('[data-control-id="ai.send_message"]').click();
  await page.waitForTimeout(40);
  await page.evaluate(() => window.__releaseNny());
  await page.waitForTimeout(120);
  const overlapResult = await page.evaluate(() => {
    const out = { sent: [...window.__overlapSent], log: [...window.__overlapLog] };
    window.__restoreOverlap();
    return out;
  });
  assert.equal(overlapResult.sent.length, 1);
  assert.equal(overlapResult.sent[0].sessionId, overlapSetup);
  assert.equal(overlapResult.sent[0].reqModel, "nn", "Overlapping model edit must send restored nn");
  assert.equal(overlapResult.sent[0].storedModel, "nn", "Stored session model must be nn before dispatch, never stale nny");

  // (b) Blocked Session A submit + independent Session B submit + per-session draft isolation
  // (c) Toggling attachContext after clicking Send must NOT mutate already-submitted snapshot
  const multiSessSetup = await page.evaluate(async () => {
    const store = window.__aiStore;
    const origUpdate = window.__aiApi.updateSession.bind(window.__aiApi);
    const origSend = window.__aiApi.sendMessage.bind(window.__aiApi);
    const sA = await store.getState().createSession({ title: "Conc Session A" });
    const sB = await store.getState().createSession({ title: "Conc Session B" });
    await store.getState().selectSession(sA.id);
    store.getState().setAttachContext(false);
    window.__concRequests = [];
    let releaseA;
    window.__aiApi.updateSession = async (id, patch) => {
      if (id === sA.id && patch.model === "slow-model-a") {
        await new Promise(resolve => { releaseA = resolve; });
      }
      return origUpdate(id, patch);
    };
    window.__aiApi.sendMessage = async req => {
      window.__concRequests.push({
        sessionId: req.sessionId,
        prompt: req.prompt,
        attachContext: req.attachContext,
        contextIsNull: req.context === null,
      });
      return origSend(req);
    };
    window.__releaseConcA = () => releaseA?.();
    window.__restoreConc = () => {
      window.__aiApi.updateSession = origUpdate;
      window.__aiApi.sendMessage = origSend;
      store.getState().setAttachContext(true);
    };
    return { aId: sA.id, bId: sB.id };
  });
  await page.locator('[data-control-id="ai.model_input"]').fill("slow-model-a");
  await page.locator('[data-control-id="ai.composer_input"]').fill("Message for A without ctx");
  await page.locator('[data-control-id="ai.send_message"]').click();
  await page.waitForTimeout(30);
  // Toggle attachContext ON right after clicking Send for A, then switch to B and type + send in B!
  await page.evaluate(async bId => {
    window.__aiStore.getState().setAttachContext(true);
    await window.__aiStore.getState().selectSession(bId);
  }, multiSessSetup.bId);
  await page.locator('[data-control-id="ai.composer_input"]').fill("Message sent in B while A blocked");
  // Submit Session B BEFORE releasing Session A -> B must complete independently while A is still blocked!
  await page.locator('[data-control-id="ai.send_message"]').click();
  await page.waitForTimeout(100);
  const bSentWhileABlocked = await page.evaluate(bId => ({
    bCount: window.__concRequests.filter(r => r.sessionId === bId).length,
    aCount: window.__concRequests.filter(r => r.sessionId !== bId).length,
  }), multiSessSetup.bId);
  assert.equal(bSentWhileABlocked.bCount, 1, "Session B must submit independently while Session A is still blocked");
  assert.equal(bSentWhileABlocked.aCount, 0, "Session A must still be blocked when B completes");
  await page.locator('[data-control-id="ai.composer_input"]').fill("Draft kept in B");
  // Release A while B has an unsaved draft -> B's draft must NOT be cleared!
  await page.evaluate(() => window.__releaseConcA());
  await page.waitForTimeout(100);
  const draftInBAfterA = await page.locator('[data-control-id="ai.composer_input"]').inputValue();
  assert.equal(draftInBAfterA, "Draft kept in B", "Session A send completion must never wipe Session B draft");
  // (d) Terminal assistant message ignores stray late textDelta
  const concResult = await page.evaluate(() => {
    const store = window.__aiStore;
    const reqs = [...window.__concRequests];
    window.__restoreConc();
    const sid = store.getState().activeSessionId;
    const termId = "terminal-msg-guard";
    store.setState(s => ({
      messagesBySession: {
        ...s.messagesBySession,
        [sid]: [
          ...(s.messagesBySession[sid] ?? []),
          {
            id: termId,
            sessionId: sid,
            role: "assistant",
            content: "Final text",
            reasoning: null,
            status: "completed",
            error: null,
            contextSnapshot: null,
            toolCalls: [],
            deepLinks: [],
            createdAt: new Date().toISOString(),
          },
        ],
      },
    }));
    store.getState().applyStreamEvent({
      runId: "late-run",
      sessionId: sid,
      messageId: termId,
      seq: 99,
      kind: "textDelta",
      text: " STRAY LATE DELTA",
    });
    const afterLate = store.getState().messagesBySession[sid]?.find(m => m.id === termId)?.content ?? "";
    return { reqs, afterLate };
  });
  const reqA = concResult.reqs.find(r => r.sessionId === multiSessSetup.aId);
  const reqB = concResult.reqs.find(r => r.sessionId === multiSessSetup.bId);
  assert.ok(reqA && reqB, `Both Session A and Session B must send independently (got ${JSON.stringify(concResult.reqs)})`);
  assert.equal(reqA.attachContext, false, "Session A must preserve attachContext=false captured at click time");
  assert.equal(reqA.contextIsNull, true, "Session A must preserve context=null captured at click time");
  assert.equal(reqB.prompt, "Message sent in B while A blocked");
  assert.equal(reqB.attachContext, true, "Session B must use its own attachContext=true snapshot");
  assert.equal(concResult.afterLate, "Final text", "Terminal assistant message must ignore stray late textDelta");

  // (e) Real UI Stop button click during __pending__ cancels queued send cleanly,
  //     and immediate resend keeps Stop button alive even when cancelled #1 cleans up!
  const stopUiSetup = await page.evaluate(async () => {
    const store = window.__aiStore;
    const origUpdate = window.__aiApi.updateSession.bind(window.__aiApi);
    const origSend = window.__aiApi.sendMessage.bind(window.__aiApi);
    const sStop = await store.getState().createSession({ title: "Pending Stop UI Test", model: "init-m" });
    await store.getState().selectSession(sStop.id);
    window.__stopUiSent = [];
    const resolvers = [];
    window.__aiApi.updateSession = async (id, patch) => {
      if (id === sStop.id && (patch.model === "blocked-stop" || patch.model === "blocked-resend")) {
        await new Promise(r => resolvers.push(r));
      }
      return origUpdate(id, patch);
    };
    window.__aiApi.sendMessage = async req => {
      if (req.sessionId === sStop.id) window.__stopUiSent.push(req);
      return origSend(req);
    };
    window.__releaseStopStep = () => resolvers.shift()?.();
    window.__restoreStopUi = () => {
      window.__aiApi.updateSession = origUpdate;
      window.__aiApi.sendMessage = origSend;
    };
    return sStop.id;
  });
  await page.locator('[data-control-id="ai.model_input"]').fill("blocked-stop");
  await page.locator('[data-control-id="ai.composer_input"]').fill("MUST-NOT-SEND-UI");
  await page.locator('[data-control-id="ai.send_message"]').click();
  await page.locator('[data-control-id="ai.stop_run"]').waitFor({ state: "visible" });
  // Click the ACTUAL DOM Stop button while send #1 is blocked in __pending__
  await page.locator('[data-control-id="ai.stop_run"]').click();
  await page.locator('[data-control-id="ai.send_message"]').waitFor({ state: "visible" });
  // Immediately resend #2 while #1's blocked update is still unwinding -> Stop must stay visible for #2!
  await page.locator('[data-control-id="ai.model_input"]').fill("blocked-resend");
  await page.locator('[data-control-id="ai.composer_input"]').fill("RESEND-AFTER-STOP");
  await page.locator('[data-control-id="ai.send_message"]').click();
  await page.locator('[data-control-id="ai.stop_run"]').waitFor({ state: "visible" });
  // Unblock #1 -> #1 cleans up WITHOUT clearing #2's Stop button and WITHOUT sending MUST-NOT-SEND-UI!
  await page.evaluate(() => window.__releaseStopStep());
  await page.waitForTimeout(40);
  assert.equal(await page.locator('[data-control-id="ai.stop_run"]').isVisible(), true, "Cancelled #1 cleanup must NOT clear Stop button owned by resend #2");
  // Unblock #2 -> #2 sends cleanly!
  await page.evaluate(() => window.__releaseStopStep());
  await page.waitForTimeout(100);
  const stopUiResult = await page.evaluate(() => {
    const sent = [...window.__stopUiSent];
    window.__restoreStopUi();
    return sent;
  });
  assert.deepEqual(stopUiResult.map(r => r.prompt), ["RESEND-AFTER-STOP"], "Real UI Stop must abort #1 and allow #2 to send cleanly");

  // (f) Post-send model edit ("later") is queued AFTER earlier send ("nn") and NEVER overwritten back to "nn",
  //     AND closing sidebar before the 280ms debounce flushes "later" cleanly!
  const fifoResult = await page.evaluate(async () => {
    const store = window.__aiStore;
    const origUpdate = window.__aiApi.updateSession.bind(window.__aiApi);
    const origSend = window.__aiApi.sendMessage.bind(window.__aiApi);
    const sFifo = await store.getState().createSession({ title: "FIFO Order Test", model: "nn" });
    const sentFifo = [];
    let releaseFifo;
    window.__aiApi.updateSession = async (id, patch) => {
      if (id === sFifo.id && patch.model === "nny") {
        await new Promise(r => { releaseFifo = r; });
      }
      return origUpdate(id, patch);
    };
    window.__aiApi.sendMessage = async req => {
      if (req.sessionId === sFifo.id) sentFifo.push(req);
      return origSend(req);
    };
    try {
      await store.getState().selectSession(sFifo.id);
      const nnyP = store.getState().saveSessionModel(sFifo.id, "nny");
      const sendNnP = store.getState().sendMessage("USE-NN", {
        sessionId: sFifo.id,
        model: "nn",
        hasModelOverride: true,
      });
      const laterP = store.getState().saveSessionModel(sFifo.id, "later");
      await new Promise(r => setTimeout(r, 15));
      releaseFifo?.();
      await Promise.all([nnyP, sendNnP, laterP]);
      const finalFifoModel = store.getState().sessions.find(s => s.id === sFifo.id)?.model ?? null;
      return { sid: sFifo.id, sentFifoModels: sentFifo.map(r => r.model), finalFifoModel };
    } finally {
      window.__aiApi.updateSession = origUpdate;
      window.__aiApi.sendMessage = origSend;
    }
  });
  assert.deepEqual(fifoResult.sentFifoModels, ["nn"], "FIFO send must dispatch restored nn");
  assert.equal(fifoResult.finalFifoModel, "later", "Post-send model edit 'later' must NOT be overwritten by earlier send 'nn'");

  // Verify quick sidebar close (< 280ms debounce) flushes pending model edit instead of dropping it
  await page.locator('[data-control-id="ai.model_input"]').fill("flushed-on-close");
  await page.waitForTimeout(30);
  await page.locator('[data-control-id="ai.close_sidebar"]').click();
  await page.waitForTimeout(60);
  await page.locator('[data-control-id="ai.toggle_sidebar"]').click();
  await page.locator(".ai-sidebar").waitFor({ state: "visible" });
  const flushedModel = await page.evaluate(sid => window.__aiStore.getState().sessions.find(s => s.id === sid)?.model ?? null, fifoResult.sid);
  assert.equal(flushedModel, "flushed-on-close", "Closing sidebar before 280ms debounce must flush pending model edit");

  // (g) P2-A: Stale turnCancelled from older run-1 must NOT clear runningSessionIds owned by active run-2
  // (h) P2-C: Cancelled send whose model update subsequently fails must NOT restore stale draft "cancelme"
  const runOwnershipResult = await page.evaluate(async () => {
    const store = window.__aiStore;
    const origUpdate = window.__aiApi.updateSession.bind(window.__aiApi);
    const origSend = window.__aiApi.sendMessage.bind(window.__aiApi);
    const origCancel = window.__aiApi.cancelRun.bind(window.__aiApi);
    const origGetMessages = window.__aiApi.getMessages.bind(window.__aiApi);
    const s = await store.getState().createSession({ title: "Run Ownership Test", model: "m0" });
    await store.getState().selectSession(s.id);
    const isStopVisible = () => {
      const btn = document.querySelector('[data-control-id="ai.stop_run"]');
      if (!btn) return false;
      const rect = btn.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0 && !btn.hasAttribute("disabled");
    };

    // P1 + P2-A: Drive REAL sendMessage() in BOTH IPC resolution orders (turnStarted BEFORE and AFTER sendMessage resolves)
    // while cancelled run #1 emits late turnStarted + turnCancelled -> Stop button MUST remain visible & clickable for run #2!
    let resolveRun1, resolveRun2;
    const cancelledIds = [];
    window.__aiApi.sendMessage = async req => {
      const now = new Date().toISOString();
      const userMsg = {
        id: `u-${req.clientRunId}`, sessionId: req.sessionId, role: "user", content: req.prompt,
        reasoning: null, status: "completed", error: null, contextSnapshot: null, toolCalls: [], deepLinks: [], createdAt: now,
      };
      const asstMsg = {
        id: `a-${req.clientRunId}`, sessionId: req.sessionId, role: "assistant", content: "",
        reasoning: null, status: "streaming", error: null, contextSnapshot: null, toolCalls: [], deepLinks: [], createdAt: now,
      };
      if (req.prompt === "blocked-1") {
        return await new Promise(res => { resolveRun1 = () => res({ runId: req.clientRunId, sessionId: req.sessionId, sessionTitle: "Run Ownership Test", sessionModel: "m0", userMessage: userMsg, assistantMessage: asstMsg }); });
      }
      if (req.prompt === "resend-2") {
        return await new Promise(res => { resolveRun2 = () => res({ runId: req.clientRunId, sessionId: req.sessionId, sessionTitle: "Run Ownership Test", sessionModel: "m0", userMessage: userMsg, assistantMessage: asstMsg }); });
      }
      return origSend(req);
    };
    window.__aiApi.cancelRun = async (sid, rid) => {
      cancelledIds.push(rid);
      return true;
    };

    let orderAStopAfterResolve = false;
    let orderAStopAfterDelta = false;
    let orderAExactRunMatch = false;
    let orderBStopAfterResolve = false;
    let orderBStopAfterLateStart = false;
    let orderBCancelledId = null;
    try {
      // Order A: Cancel #1 while IPC blocked -> send #2 -> #1 emits late turnStarted & turnCancelled -> #2 emits turnStarted BEFORE resolve -> #2 resolves -> Stop MUST stay visible!
      const p1 = store.getState().sendMessage("blocked-1", { sessionId: s.id, attachContext: false });
      await new Promise(r => setTimeout(r, 15));
      const r1Id = store.getState().runningSessionIds[s.id];
      await store.getState().cancelRun(s.id);
      const p2 = store.getState().sendMessage("resend-2", { sessionId: s.id, attachContext: false });
      await new Promise(r => setTimeout(r, 15));
      const r2Id = store.getState().runningSessionIds[s.id];

      // Late events from cancelled r1 MUST NOT steal or clear r2
      store.getState().applyStreamEvent({ runId: r1Id, sessionId: s.id, messageId: `a-${r1Id}`, seq: 1, kind: "turnStarted" });
      store.getState().applyStreamEvent({ runId: r1Id, sessionId: s.id, messageId: `a-${r1Id}`, seq: 2, kind: "turnCancelled" });
      resolveRun1?.();
      await p1;
      for (let i = 0; i < 40 && !resolveRun2; i++) await new Promise(r => setTimeout(r, 5));
      if (!resolveRun2) throw new Error("Order A: resend-2 never dispatched to sendMessage");
      // r2's turnStarted arrives BEFORE r2's sendMessage IPC resolves (exact P1 trigger!)
      store.getState().applyStreamEvent({ runId: r2Id, sessionId: s.id, messageId: `a-${r2Id}`, seq: 1, kind: "turnStarted" });
      resolveRun2();
      await p2;
      await new Promise(r => setTimeout(r, 10));
      orderAExactRunMatch = store.getState().runningSessionIds[s.id] === r2Id;
      orderAStopAfterResolve = isStopVisible();
      store.getState().applyStreamEvent({ runId: r2Id, sessionId: s.id, messageId: `a-${r2Id}`, seq: 2, kind: "textDelta", text: "Running" });
      await new Promise(r => setTimeout(r, 10));
      orderAStopAfterDelta = isStopVisible();
      await store.getState().cancelRun(s.id);
      store.getState().applyStreamEvent({ runId: r2Id, sessionId: s.id, messageId: `a-${r2Id}`, seq: 3, kind: "turnCancelled" });

      // Order B: send #3 resolves BEFORE turnStarted arrives, then late turnStarted arrives -> Stop MUST stay visible throughout!
      resolveRun2 = null;
      const p3 = store.getState().sendMessage("resend-2", { sessionId: s.id, attachContext: false });
      for (let i = 0; i < 40 && !resolveRun2; i++) await new Promise(r => setTimeout(r, 5));
      if (!resolveRun2) throw new Error("Order B: resend-2 never dispatched to sendMessage");
      const r3Id = store.getState().runningSessionIds[s.id];
      resolveRun2();
      await p3;
      await new Promise(r => setTimeout(r, 10));
      orderBStopAfterResolve = isStopVisible();
      store.getState().applyStreamEvent({ runId: r3Id, sessionId: s.id, messageId: `a-${r3Id}`, seq: 1, kind: "turnStarted" });
      await new Promise(r => setTimeout(r, 10));
      orderBStopAfterLateStart = isStopVisible() && store.getState().runningSessionIds[s.id] === r3Id;
      cancelledIds.length = 0;
      await store.getState().cancelRun(s.id);
      orderBCancelledId = cancelledIds[0] === r3Id ? "matched" : `${cancelledIds[0]}!=${r3Id}`;
      store.getState().applyStreamEvent({ runId: r3Id, sessionId: s.id, messageId: `a-${r3Id}`, seq: 2, kind: "turnCancelled" });
    } finally {
      window.__aiApi.sendMessage = origSend;
      window.__aiApi.cancelRun = origCancel;
    }

    // P3: Mock cancelRun ignores stale runId with zero emitted events AND direct replacement settles prior streaming msg in state + events
    const mockEvents = [];
    const onStream = ev => mockEvents.push(ev.detail);
    window.addEventListener("aexus://ai-stream", onStream);
    const sentMock1 = await origSend({ sessionId: s.id, prompt: "mock live 1", attachContext: false, clientRunId: "mock-r-live-1" });
    const staleMockCancel = await origCancel(s.id, "mock-r-stale");
    const eventsAfterStale = mockEvents.filter(e => e.kind === "turnCancelled").length;
    const sentMock2 = await origSend({ sessionId: s.id, prompt: "mock live 2", attachContext: false, clientRunId: "mock-r-live-2" });
    const mockMsgsAfterReplace = await origGetMessages(s.id);
    const oldMockMsgStatus = mockMsgsAfterReplace.find(m => m.id === sentMock1.assistantMessage.id)?.status ?? null;
    const newMockMsgStatus = mockMsgsAfterReplace.find(m => m.id === sentMock2.assistantMessage.id)?.status ?? null;
    const oldCancelEvents = mockEvents.filter(e => e.runId === "mock-r-live-1" && e.messageId === sentMock1.assistantMessage.id && e.kind === "turnCancelled").length;
    const realMockCancel = await origCancel(s.id, sentMock2.runId);
    const newMockCancelled = mockEvents.some(e => e.runId === "mock-r-live-2" && e.kind === "turnCancelled");
    window.removeEventListener("aexus://ai-stream", onStream);

    // P2-C: Send "cancelme" with failing delayed model save -> cancel -> resend "resend" -> fail #1 -> draft empty, error null, no red banner, resend completes!
    let rejectFirst = null;
    let rejectInstalled = false;
    window.__aiApi.updateSession = async (id, patch) => {
      if (id === s.id && patch.model === "fail-m1") {
        rejectInstalled = true;
        return await new Promise((_, rej) => { rejectFirst = () => rej(new Error("r8-model-rejected")); });
      }
      return origUpdate(id, patch);
    };
    try {
      const p1 = store.getState().sendMessage("cancelme", {
        sessionId: s.id,
        model: "fail-m1",
        hasModelOverride: true,
      });
      await new Promise(r => setTimeout(r, 15));
      await store.getState().cancelRun(s.id);
      const p2 = store.getState().sendMessage("resend-clean", {
        sessionId: s.id,
        model: "m0",
        hasModelOverride: true,
      });
      rejectFirst?.();
      await Promise.all([p1, p2]);
      await new Promise(r => setTimeout(r, 260));
      const finalDraft = store.getState().draftBySession[s.id] ?? "";
      const finalError = store.getState().error;
      const hasErrorBanner = Boolean(document.querySelector(".ai-error-banner"));
      const msgs = store.getState().messagesBySession[s.id] ?? [];
      const lastCompleted = msgs.some(m => m.role === "assistant" && m.status === "completed" && m.content.includes("resend-clean"));
      return {
        orderAStopAfterResolve,
        orderAStopAfterDelta,
        orderAExactRunMatch,
        orderBStopAfterResolve,
        orderBStopAfterLateStart,
        orderBCancelledId,
        echoedRunId: sentMock1.runId,
        staleMockCancel,
        eventsAfterStale,
        oldMockMsgStatus,
        newMockMsgStatus,
        oldCancelEvents,
        realMockCancel,
        newMockCancelled,
        rejectInstalled,
        finalDraft,
        finalError,
        hasErrorBanner,
        lastCompleted,
      };
    } finally {
      window.__aiApi.updateSession = origUpdate;
      window.__aiApi.sendMessage = origSend;
      window.__aiApi.cancelRun = origCancel;
    }
  });
  assert.equal(runOwnershipResult.orderAExactRunMatch, true, "Order A: runningSessionIds must equal exact r2Id after sendMessage resolve");
  assert.equal(runOwnershipResult.orderAStopAfterResolve, true, "Order A: Stop button must remain visible & clickable after sendMessage resolves");
  assert.equal(runOwnershipResult.orderAStopAfterDelta, true, "Order A: Stop button must remain visible & clickable after textDelta");
  assert.equal(runOwnershipResult.orderBStopAfterResolve, true, "Order B: Stop button must remain visible when sendMessage resolves before turnStarted");
  assert.equal(runOwnershipResult.orderBStopAfterLateStart, true, "Order B: Stop button & exact r3Id must remain intact after late turnStarted");
  assert.equal(runOwnershipResult.orderBCancelledId, "matched", "Order B: clicking Stop must cancel exact run #3 clientRunId");
  assert.equal(runOwnershipResult.echoedRunId, "mock-r-live-1", "Mock sendMessage must honor clientRunId");
  assert.equal(runOwnershipResult.staleMockCancel, false, "Mock cancelRun with stale runId must return false");
  assert.equal(runOwnershipResult.eventsAfterStale, 0, "Stale mock cancelRun must emit zero turnCancelled events");
  assert.equal(runOwnershipResult.oldMockMsgStatus, "cancelled", "Direct mock run replacement must persist prior assistant message status=cancelled");
  assert.equal(runOwnershipResult.newMockMsgStatus, "streaming", "Direct mock run replacement must keep new assistant message status=streaming");
  assert.equal(runOwnershipResult.oldCancelEvents, 1, "Direct mock run replacement must emit exactly one turnCancelled for old runId+messageId");
  assert.equal(runOwnershipResult.realMockCancel, true, "Mock cancelRun with matching runId must cancel active run");
  assert.equal(runOwnershipResult.newMockCancelled, true, "Matching mock cancelRun must emit turnCancelled for that runId");
  assert.equal(runOwnershipResult.rejectInstalled, true, "Simulated model-save rejection hook must actually run");
  assert.equal(runOwnershipResult.finalDraft, "", "Cancelled send whose model save fails must NEVER restore stale 'cancelme' draft");
  assert.equal(runOwnershipResult.finalError, null, "Cancelled send whose model save fails must NEVER pollute global error state");
  assert.equal(runOwnershipResult.hasErrorBanner, false, "Cancelled send whose model save fails must NEVER leave a red error banner in DOM");
  assert.equal(runOwnershipResult.lastCompleted, true, "Resent message after cancelled failing save must complete cleanly");

  // Restore session with deep-links for 5-theme checks
  await page.evaluate(async () => {
    const s = window.__aiStore.getState();
    const withDeepLink = s.sessions.find(x => (s.messagesBySession[x.id] ?? []).some(m => m.deepLinks.length > 0));
    if (withDeepLink) await s.selectSession(withDeepLink.id);
  });
  await page.locator(".ai-msg-prose").first().waitFor({ state: "visible" });

  // 7. Resize sash (>= 8px hit target) + double-click reset + manage custom CLI button + narrow viewport floating overlay
  const sashBox = await page.locator(".ai-sash").boundingBox();
  assert.ok(sashBox && sashBox.width >= 8, `expected .ai-sash hit width >= 8px, got ${sashBox?.width}`);
  const engineTriggerText = (await page.locator('[data-control-id="ai.engine_select"]').textContent())?.trim() ?? "";
  assert.ok(engineTriggerText.length > 0, "ai.engine_select trigger must never render blank");
  assert.equal(await page.locator('[data-control-id="ai.manage_custom_cli"]').isVisible(), true, "Dedicated manage custom CLI button must be visible");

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
      const deepLink = document.querySelector(".ai-deeplink-chip");
      const sStyle = getComputedStyle(sidebar);
      const hStyle = getComputedStyle(header);
      const bStyle = getComputedStyle(sendBtn);
      const pStyle = getComputedStyle(prose);
      const dStyle = deepLink ? getComputedStyle(deepLink) : null;
      const chipText = deepLink?.textContent?.trim() ?? "";
      return {
        sidebarBg: sStyle.backgroundColor,
        backdropFilter: sStyle.backdropFilter,
        headerColor: hStyle.color,
        headerBg: hStyle.backgroundColor,
        sendFg: bStyle.color,
        sendBg: bStyle.backgroundColor,
        proseFg: pStyle.color,
        deepLinkFg: dStyle?.color ?? null,
        deepLinkBg: dStyle?.backgroundColor ?? null,
        chipText,
        overflow: sidebar.scrollWidth - sidebar.clientWidth,
      };
    });
    assert.equal(parseRgba(metrics.sidebarBg)[3], 1, `${theme}: sidebar background must be 100% opaque`);
    assert.ok(!metrics.backdropFilter || metrics.backdropFilter === "none", `${theme}: zero backdrop-filter`);
    assert.ok(metrics.overflow <= 1, `${theme}: sidebar should have no horizontal overflow (${metrics.overflow}px)`);
    assert.ok(contrastRatio(metrics.proseFg, metrics.sidebarBg) >= 4.5, `${theme}: assistant prose contrast >= 4.5:1`);
    assert.ok(contrastRatio(metrics.sendFg, metrics.sendBg) >= 4.5, `${theme}: send button contrast >= 4.5:1`);
    if (metrics.deepLinkFg) {
      assert.ok(!/[→↗]/.test(metrics.chipText), `${theme}: deep-link label must not duplicate arrow glyphs (${metrics.chipText})`);
      const [fr, fg, fb] = parseRgba(metrics.deepLinkFg);
      const [br, bg, bb, ba] = parseRgba(metrics.deepLinkBg);
      const [sr, sg, sb] = parseRgba(metrics.sidebarBg);
      const blended = `rgb(${Math.round(br * ba + sr * (1 - ba))}, ${Math.round(bg * ba + sg * (1 - ba))}, ${Math.round(bb * ba + sb * (1 - ba))})`;
      assert.ok(contrastRatio(`rgb(${fr}, ${fg}, ${fb})`, blended) >= 4.5, `${theme}: deep-link chip text contrast over composited chip bg >= 4.5:1`);
    }
  }
});

test("AI Round 1 unit contracts: workspace quick actions, readOnly policy clearing, tool domain classification, context metadata & fenced code blocks", () => {
  const tZh = zh => zh;

  // 1. readOnly preset clears stale pageScope restrictions (UX-AI-P1-2)
  const scoped = {
    preset: "scoped",
    pageScope: { mode: "allowOnly", ranges: "1-5", documentId: "doc-1" },
    capabilities: { read: true, excerpt: true, outline: true, mindmap: true, studyset: true },
  };
  const readOnly = createPolicyForPreset("readOnly", scoped);
  assert.equal(readOnly.preset, "readOnly");
  assert.equal(readOnly.pageScope.mode, "all");
  assert.equal(readOnly.pageScope.ranges, "");
  assert.equal(readOnly.pageScope.documentId, null);
  assert.equal(inferPolicyPreset(readOnly), "readOnly");

  // 2. Workspace & section specific quick actions (AI-FE-P0-3 / UX-AI-P0-2)
  const libDocsActions = resolveQuickActions(
    { workspace: "library", librarySection: "documents", folderId: "f1", folderName: "论文" },
    DEFAULT_AI_PERMISSION_POLICY,
  );
  assert.deepEqual(
    libDocsActions.map(a => a.id),
    ["organize-folder", "batch-tag-classify", "search-library", "create-studyset", "inspect-trash"],
  );
  assert.ok(libDocsActions.every(a => a.enabled));

  const libTrashActions = resolveQuickActions(
    { workspace: "library", librarySection: "trash" },
    DEFAULT_AI_PERMISSION_POLICY,
  );
  assert.deepEqual(libTrashActions.map(a => a.id), ["inspect-trash", "restore-trash", "clean-trash"]);

  const reviewNoCard = resolveQuickActions({ workspace: "review", activeCard: null }, DEFAULT_AI_PERMISSION_POLICY);
  assert.equal(reviewNoCard.find(a => a.id === "explain-card")?.enabled, false);
  assert.equal(reviewNoCard.find(a => a.id === "analyze-weak-cards")?.enabled, true);
  assert.equal(reviewNoCard.find(a => a.id === "search-library")?.enabled, true);

  const reviewWithCard = resolveQuickActions(
    {
      workspace: "review",
      reviewDeckName: "操作系统牌组",
      activeCard: {
        cardId: "c1",
        deckName: "操作系统牌组",
        frontTitle: "页表",
        frontPrompt: "页表的作用是什么？",
        backContent: "地址映射",
        clozeMarkup: "",
        flipped: false,
        sourceNodeId: null,
        documentId: "doc-1",
        pageIndex: 4,
      },
    },
    DEFAULT_AI_PERMISSION_POLICY,
  );
  assert.equal(reviewWithCard.find(a => a.id === "explain-card")?.enabled, true);

  const studyActions = resolveQuickActions(
    {
      workspace: "study",
      studySetId: "s1",
      documentId: "doc-1",
      pageIndex: 0,
      selectedNodeIds: ["n1", "n2"],
      selectedNodeTitles: ["节点 A", "节点 B"],
    },
    DEFAULT_AI_PERMISSION_POLICY,
  );
  assert.equal(studyActions.length, 5);
  assert.ok(studyActions.some(a => a.id === "generate-flashcards" && a.enabled));

  // Dynamic hero descriptions & placeholders
  assert.match(getHeroDescription({ workspace: "library", librarySection: "documents" }, tZh), /文件夹|标签|回收站/);
  assert.match(getHeroDescription({ workspace: "library", librarySection: "trash" }, tZh), /回收站/);
  assert.match(getHeroDescription({ workspace: "review" }, tZh), /复习卡/);
  assert.match(getComposerPlaceholder({ workspace: "library", librarySection: "documents" }, tZh), /文件夹|归类/);
  assert.match(getComposerPlaceholder({ workspace: "review" }, tZh), /复习卡/);

  // 3. Tool domain classification (BLITZ-LIB-P1-3)
  assert.deepEqual(
    classifyToolDomain({ name: "trash.list", command: "aexus-reader trash list", summary: "列出回收站", status: "success" }, tZh),
    { icon: "🗑", badge: "回收站" },
  );
  assert.deepEqual(
    classifyToolDomain({ name: "folder.create", command: "aexus-reader folder create", summary: "新建文件夹", status: "success" }, tZh),
    { icon: "📁", badge: "文库" },
  );
  assert.deepEqual(
    classifyToolDomain({ name: "doc.rename", command: "aexus-reader doc rename doc-1", summary: "重命名文档", status: "success" }, tZh),
    { icon: "📁", badge: "文档管理" },
  );
  assert.deepEqual(
    classifyToolDomain({ name: "doc.tag", command: "aexus-reader doc tag doc-1 AI", summary: "打标签", status: "success" }, tZh),
    { icon: "📁", badge: "文档管理" },
  );
  assert.deepEqual(
    classifyToolDomain({ name: "doc.page-text", command: "aexus-reader doc page-text doc-1 0", summary: "读取第 1 页", status: "success" }, tZh),
    { icon: "📖", badge: "读取" },
  );

  // 4. Context metadata & session timestamp formatting
  const libMeta = formatContextMetaParts(
    {
      workspace: "library",
      librarySection: "documents",
      folderName: "CS 论文",
      activeTag: "ML",
      selectedItems: [
        { id: "d1", kind: "document", title: "Attention" },
        { id: "d2", kind: "document", title: "BERT" },
      ],
    },
    tZh,
  );
  assert.deepEqual(libMeta, ["文库 · 文档", "CS 论文", "#ML", "已选 2 项"]);

  const reviewMeta = formatContextMetaParts(
    {
      workspace: "review",
      reviewDeckName: "OS 复习",
      activeCard: {
        cardId: "c1",
        deckName: "OS 复习",
        frontTitle: "虚拟内存页表",
        frontPrompt: "解释页表",
        backContent: "",
        clozeMarkup: "",
        flipped: false,
        sourceNodeId: null,
        documentId: null,
        pageIndex: null,
      },
    },
    tZh,
  );
  assert.deepEqual(reviewMeta, ["复习 · OS 复习", "卡片：虚拟内存页表"]);
  assert.equal(formatSessionTimestamp("2027-01-02T09:00:00.000Z", tZh, Date.parse("2027-01-02T09:00:20.000Z")), "刚刚");
  assert.equal(formatSessionTimestamp("2027-01-02T09:00:00.000Z", tZh, Date.parse("2027-01-02T09:12:00.000Z")), "12 分钟前");

  // 5. Fenced code block splitter (UX-AI-P2-2)
  const parts = splitMarkdownCodeBlocks("前言说明\n```ts\nconst x = 1;\n```\n结尾\n```python\nprint(1)");
  assert.equal(parts.length, 4);
  assert.equal(parts[0].kind, "prose");
  assert.deepEqual(parts[1], { kind: "code", lang: "ts", code: "const x = 1;" });
  assert.equal(parts[2].kind, "prose");
  assert.deepEqual(parts[3], { kind: "code", lang: "python", code: "print(1)" });
});

test("AI Round 1 Blitz E2E in real Chromium: branded toggle pill, zero-rerender observer, deep-link retries, drag-rail, unhealthy engine, retry, code-copy & sync events", browserOptions, async t => {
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
        import React from "react";
        import { createRoot } from "react-dom/client";
        import { AiAgentSidebar } from "./AiAgentSidebar";
        import { AiSidebarToggleButton } from "./AiSidebarToggleButton";
        import {
          AiWorkspaceContextObserver,
          publishAiLibraryContext,
          publishAiReviewCard,
          publishAiStudySelection,
        } from "./useAiWorkspaceContext";
        import { AppConfirmHost } from "../common/AppConfirmHost";
        import { useAexusStore } from "../../store/useAexusStore";
        import { useAiAgentStore } from "../../store/useAiAgentStore";
        import { navigateAiDeepLink } from "../../store/aiAgentStreamReducer";
        import { useAiSyncListener } from "../../store/useAiSyncListener";

        useAexusStore.setState({
          ready: true,
          platform: "macos",
          theme: "lightWhite",
          settings: { language: "zh-CN", theme: "lightWhite" },
          route: { kind: "library", section: "documents" },
          folders: [{ id: "f1", name: "深度学习", parentID: null, createdAt: 1, updatedAt: 1 }],
          activeFolderId: "f1",
          activeTag: "LLM",
          documents: [
            {
              id: "doc-1", title: "Transformer 论文", filePath: "/tmp/t.pdf", format: "pdf",
              pageCount: 20, currentPage: 1, readingProgress: 0.1, fileSize: 1024,
              tags: ["LLM"], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1,
            },
            {
              id: "doc-2", title: "分布式系统", filePath: "/tmp/ds.pdf", format: "pdf",
              pageCount: 40, currentPage: 0, readingProgress: 0, fileSize: 1024,
              tags: [], bookmarks: [], smartCropEnabled: false, isPinned: false, isTrashed: false, createdAt: 1, updatedAt: 1,
            },
          ],
          studySets: [
            {
              id: "study-1", title: "系统架构学习集", documentIDs: ["doc-1"], isTrashed: false,
              isPinned: false, tags: [], createdAt: 1, updatedAt: 1,
            },
          ],
        });

        let parentRenders = 0;
        function ParentShell() {
          parentRenders += 1;
          window.__parentRenders = parentRenders;
          const open = useAiAgentStore(s => s.open);
          useAiSyncListener(true);
          return (
            <div className="aexus-shell">
              <AiWorkspaceContextObserver enabled={true} />
              <div className="aexus-workspace-host" style={{ padding: 16 }}>
                <div style={{ display: "flex", gap: 8, alignItems: "center" }}>
                  <AiSidebarToggleButton />
                  <AiSidebarToggleButton compact={true} className="compact-probe" />
                </div>
                <div className="rv-stage" style={{ marginTop: 12 }}>
                  <p id="review-card-text">复习卡中的关键知识点文本</p>
                </div>
              </div>
              {open && <AiAgentSidebar />}
              <AppConfirmHost />
            </div>
          );
        }

        window.__aiStore = useAiAgentStore;
        window.__aexusStore = useAexusStore;
        window.__publishLib = publishAiLibraryContext;
        window.__publishReviewCard = publishAiReviewCard;
        window.__publishStudySel = publishAiStudySelection;
        window.__navigateDeepLink = navigateAiDeepLink;
        createRoot(document.getElementById("root")!).render(<ParentShell />);
      `,
    },
  });

  const cssFiles = [
    "contracts/themes.generated.css",
    "src/styles/tokens.css",
    "src/components/common/common.css",
    "src/components/common/AxSelect.css",
    "src/components/common/AppConfirmHost.css",
    "src/components/ai/AiSidebarToggleButton.css",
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

  // 1. Branded pill toggle button is unmistakable (text label + wide pill + compact variant + >= 4.5:1 contrast)
  const pillInfo = await page.evaluate(() => {
    const fullBtn = document.querySelector('[data-control-id="ai.toggle_sidebar"]:not(.compact-probe)');
    const compactBtn = document.querySelector('.compact-probe');
    const style = getComputedStyle(fullBtn);
    return {
      text: fullBtn.textContent?.trim(),
      compactText: compactBtn.textContent?.trim(),
      width: fullBtn.getBoundingClientRect().width,
      compactWidth: compactBtn.getBoundingClientRect().width,
      fg: style.color,
      bg: style.backgroundColor,
      borderWidth: style.borderTopWidth,
    };
  });
  assert.equal(pillInfo.text, "AI 助手");
  assert.equal(pillInfo.compactText, "AI");
  assert.ok(pillInfo.width > 56, `Branded pill button must be clearly wider than an icon square (got ${pillInfo.width}px)`);
  assert.ok(pillInfo.compactWidth < pillInfo.width, "Compact pill must be narrower than full pill");
  assert.equal(pillInfo.borderWidth, "1px");

  // 2. Zero root re-render storm when documents / studySets mutate (wb-perf-bloat P0-1)
  const rerenderCheck = await page.evaluate(() => {
    const before = window.__parentRenders;
    const prevDocs = window.__aexusStore.getState().documents;
    window.__aexusStore.setState({ documents: [...prevDocs] });
    const prevStudies = window.__aexusStore.getState().studySets;
    window.__aexusStore.setState({ studySets: [...prevStudies] });
    return { before, after: window.__parentRenders, ctx: window.__aiStore.getState().liveContext };
  });
  assert.equal(rerenderCheck.after, rerenderCheck.before, "AiWorkspaceContextObserver must NOT trigger parent React re-renders on documents/studySets mutations");
  assert.equal(rerenderCheck.ctx.workspace, "library");
  assert.equal(rerenderCheck.ctx.folderName, "深度学习");
  assert.equal(rerenderCheck.ctx.activeTag, "LLM");

  // 3. Open sidebar: macOS drag-rail (32px), sash top=32px, floating z-index=860, Library context pills + 5 Library starters
  await page.locator('[data-control-id="ai.toggle_sidebar"]').first().click();
  await page.locator(".ai-sidebar").waitFor({ state: "visible" });
  const layoutMetrics = await page.evaluate(() => {
    const rail = document.querySelector(".ai-drag-rail");
    const sash = document.querySelector(".ai-sash");
    const sidebar = document.querySelector(".ai-sidebar");
    const starters = Array.from(document.querySelectorAll(".ai-starter-card")).map(el => el.getAttribute("data-ai-starter-action"));
    return {
      railHeight: rail?.getBoundingClientRect().height ?? 0,
      railDragAttr: rail?.hasAttribute("data-tauri-drag-region") ?? false,
      sashTop: Number.parseFloat(getComputedStyle(sash).top),
      sidebarZ: getComputedStyle(sidebar).zIndex,
      starters,
    };
  });
  assert.equal(layoutMetrics.railHeight, 32, "macOS AI sidebar must have a 32px top drag rail");
  assert.equal(layoutMetrics.railDragAttr, true, "macOS drag rail must set data-tauri-drag-region");
  assert.equal(layoutMetrics.sashTop, 32, "Resize sash must start below the 32px macOS drag rail");
  assert.deepEqual(layoutMetrics.starters, ["organize-folder", "batch-tag-classify", "search-library", "create-studyset", "inspect-trash"]);

  await page.setViewportSize({ width: 820, height: 760 });
  await page.waitForFunction(() => document.querySelector(".ai-sidebar")?.getAttribute("data-floating") === "true");
  const floatingZ = await page.evaluate(() => Number(getComputedStyle(document.querySelector(".ai-sidebar")).zIndex));
  assert.ok(floatingZ >= 860, `Floating AI sidebar z-index must exceed .mm-zen (820), got ${floatingZ}`);
  await page.setViewportSize({ width: 1280, height: 820 });
  await page.waitForFunction(() => document.querySelector(".ai-sidebar")?.getAttribute("data-floating") === "false");

  // 4. Library context pills + Trash switching + Review context & scopeKind="study" + StudySet 5 actions
  await page.evaluate(() => {
    window.__publishLib({
      section: "documents",
      folderId: "f1",
      folderName: "深度学习",
      activeTag: "LLM",
      selectedItems: [
        { id: "doc-1", kind: "document", title: "Transformer 论文" },
        { id: "doc-2", kind: "document", title: "分布式系统" },
      ],
    });
  });
  await page.locator('[data-ai-library-folder="true"]').waitFor({ state: "visible" });
  assert.match((await page.locator(".ai-context-strip").textContent()) ?? "", /已选 2 项/);

  // Review context without card vs with card + session scopeKind="study"
  await page.evaluate(async () => {
    window.__aexusStore.setState({ route: { kind: "review", studySetId: "study-1", initialDeckName: "系统架构牌组" } });
  });
  assert.equal(await page.locator('[data-ai-quick-action="explain-card"]').isDisabled(), true, "Explain card must be disabled when activeCard is null");
  const reviewSessionScope = await page.evaluate(async () => {
    window.__publishReviewCard(
      {
        cardId: "card-1",
        deckName: "系统架构牌组",
        frontTitle: "一致性哈希",
        frontPrompt: "一致性哈希如何减少迁移？",
        backContent: "虚拟节点环形分布",
        clozeMarkup: "",
        flipped: false,
        sourceNodeId: "node-1",
        documentId: "doc-1",
        pageIndex: 2,
      },
      { studySetId: "study-1", reviewDeckName: "系统架构牌组" },
    );
    const created = await window.__aiStore.getState().createSession();
    return { scopeKind: created?.scopeKind, scopeId: created?.scopeId };
  });
  assert.deepEqual(reviewSessionScope, { scopeKind: "study", scopeId: "study-1" }, "Review session with studySetId must bind scopeKind='study'");
  assert.equal(await page.locator('[data-ai-quick-action="explain-card"]').isDisabled(), false, "Explain card must enable when activeCard is present");
  await page.locator('[data-ai-review-card="true"]').waitFor({ state: "visible" });

  // StudySet: all 5 quick actions rendered (including generate-flashcards) + multi-select nodes
  await page.evaluate(() => {
    window.__publishStudySel("study-1", ["n1", "n2"], ["节点一", "节点二"], "doc-1");
  });
  const studyChips = await page.locator(".ai-quick-chip").count();
  assert.equal(studyChips, 5, "StudySet must render all 5 quick actions without slicing");
  assert.match((await page.locator(".ai-context-strip").textContent()) ?? "", /已选 2 个节点/);

  // 5. Permission popover: no developer jargon, bound doc rebind button, hide current-page chip when no document
  await page.evaluate(async () => {
    await window.__aiStore.getState().updateActivePolicy({
      preset: "scoped",
      pageScope: { mode: "allowOnly", ranges: "1-5", documentId: "doc-2" },
      capabilities: { read: true, excerpt: true, outline: true, mindmap: true, studyset: true },
    });
  });
  await page.locator('[data-control-id="ai.permission_shield"]').click();
  await page.locator(".ai-perm-popover").waitFor({ state: "visible" });
  const permText = (await page.locator(".ai-perm-popover").textContent()) ?? "";
  assert.ok(!/1-based|Rust 宿主机代理/.test(permText), "Permission popover must not contain developer jargon");
  assert.match(permText, /分布式系统/, "Bound document title must be displayed");
  await page.locator('[data-ai-rebind-doc="true"]').click();
  const reboundDocId = await page.evaluate(() => {
    const s = window.__aiStore.getState();
    return s.sessions.find(x => x.id === s.activeSessionId)?.permission.pageScope.documentId;
  });
  assert.equal(reboundDocId, "doc-1", "Clicking 切换为当前文档 must rebind pageScope.documentId");
  // Switching to readOnly must clear pageScope
  await page.locator('.ai-perm-popover [role="radio"][data-value="readOnly"]').click();
  const afterReadOnly = await page.evaluate(() => {
    const s = window.__aiStore.getState();
    return s.sessions.find(x => x.id === s.activeSessionId)?.permission;
  });
  assert.equal(afterReadOnly.pageScope.mode, "all", "Switching to 只读导师 must clear stale pageScope restrictions");
  await page.locator('.ai-perm-popover [role="radio"][data-value="full"]').click();
  await page.keyboard.press("Escape");

  // 6. Model presets picker & unhealthy engine disables send + shows inline warning + Re-scan CLIs
  await page.locator('[data-control-id="ai.model_presets"]').click();
  await page.locator('.ai-model-menu-item:has-text("opus")').click();
  assert.equal(await page.locator('[data-control-id="ai.model_input"]').inputValue(), "opus");

  await page.locator('[data-control-id="ai.engine_select"]').click();
  await page.locator('.ax-select-option:has-text("DeepSeek Harness")').click();
  await page.locator('[data-ai-engine-unhealthy="broken"]').waitFor({ state: "visible" });
  await page.locator('[data-control-id="ai.composer_input"]').fill("Should stay disabled");
  assert.equal(await page.locator('[data-control-id="ai.send_message"]').isDisabled(), true, "Broken engine must disable send button");
  assert.equal(await page.locator('[data-control-id="ai.rescan_clis"]').isVisible(), true, "Inline unhealthy warning must expose Re-scan CLIs");

  // Switch back to healthy Claude engine
  await page.locator('[data-control-id="ai.engine_select"]').click();
  await page.locator('.ax-select-option:has-text("Claude Code")').click();
  assert.equal(await page.locator('[data-control-id="ai.send_message"]').isDisabled(), false);

  // 7. Fenced code block language badge & copy button + Retry button on error/cancelled assistant message
  await page.evaluate(() => {
    const s = window.__aiStore.getState();
    const sid = s.activeSessionId;
    window.__aiStore.setState(state => ({
      messagesBySession: {
        ...state.messagesBySession,
        [sid]: [
          {
            id: "u-code-1", sessionId: sid, role: "user", content: "给我一段示例代码",
            reasoning: null, status: "completed", error: null,
            contextSnapshot: { workspace: "library", librarySection: "documents", folderName: "深度学习" },
            toolCalls: [], deepLinks: [], createdAt: new Date().toISOString(),
          },
          {
            id: "a-code-1", sessionId: sid, role: "assistant",
            content: "说明：\n```rust\nfn main() { println!(\"hi\"); }\n```",
            reasoning: null, status: "error", error: "Mock timeout",
            contextSnapshot: null, toolCalls: [], deepLinks: [], createdAt: new Date().toISOString(),
          },
        ],
      },
    }));
  });
  await page.locator(".ai-code-block").waitFor({ state: "visible" });
  assert.equal(await page.locator(".ai-code-lang").textContent(), "rust");
  assert.equal(await page.locator(".ai-code-copy-btn").isVisible(), true);
  assert.equal(await page.locator('[data-ai-retry-msg="a-code-1"]').isVisible(), true, "Error assistant message must render Retry button");
  assert.match((await page.locator(".ai-msg-ctx-meta").first().textContent()) ?? "", /深度学习/);

  // 8. Custom CLI dialog: edit existing engine + slug collision guard + Re-scan CLIs button
  await page.locator('[data-control-id="ai.manage_custom_cli"]').click();
  await page.locator("dialog.ax-dialog[open]").waitFor({ state: "visible" });
  assert.equal(await page.locator('[data-control-id="ai.dialog_rescan_clis"]').isVisible(), true);
  await page.locator(".ai-custom-form input").nth(0).fill("Alpha CLI");
  await page.locator(".ai-custom-form input").nth(1).fill("/usr/local/bin/alpha");
  await page.locator('.ai-custom-form button[type="submit"]').click();
  await page.locator("dialog.ax-dialog[open]").waitFor({ state: "detached" });

  // Reopen: attempting duplicate slug must warn instead of silently overwriting, while clicking Edit updates cleanly
  await page.locator('[data-control-id="ai.manage_custom_cli"]').click();
  await page.locator("dialog.ax-dialog[open]").waitFor({ state: "visible" });
  await page.locator(".ai-custom-form input").nth(0).fill("Alpha CLI");
  await page.locator(".ai-custom-form input").nth(1).fill("/usr/local/bin/other");
  await page.locator('.ai-custom-form button[type="submit"]').click();
  await page.locator(".ai-custom-error").waitFor({ state: "visible" });
  await page.locator('.ai-custom-existing-row button[aria-label="编辑 Alpha CLI"]').click();
  await page.locator(".ai-custom-form input").nth(1).fill("/usr/local/bin/alpha-v2");
  await page.locator('.ai-custom-form button[type="submit"]').click();
  await page.locator("dialog.ax-dialog[open]").waitFor({ state: "detached" });
  const updatedPath = await page.evaluate(() => window.__aiStore.getState().engines.find(e => e.id === "custom-alpha-cli")?.binaryPath);
  assert.equal(updatedPath, "/usr/local/bin/alpha-v2");

  // 9. Deep-link retries (`mind.select`) + same-document re-click (`reader.page`) + sync events (`review` & `settings`)
  const deepLinkAndSync = await page.evaluate(async () => {
    // mind.select retries until mounted
    window.__aexusStore.setState({ route: { kind: "study", studySetId: "study-1" } });
    let mindAttempts = 0;
    await window.__navigateDeepLink(
      { kind: "mindmap", label: "查看节点", studySetId: "study-1", nodeId: "n-target" },
      {
        delaysMs: [5, 5, 5],
        dispatch: async req => {
          mindAttempts += 1;
          if (mindAttempts < 3) throw new Error("No mounted workspace handles 'mind.select' in this context");
          return { ok: true, nodeID: req.nodeID };
        },
      },
    );
    for (let i = 0; i < 150 && mindAttempts < 3; i++) await new Promise(r => setTimeout(r, 10));

    // Same-document page deep-link re-click dispatches reader.page every time
    window.__aexusStore.setState({ route: { kind: "document", documentId: "doc-1", initialPage: 1 } });
    const pageCommands = [];
    const dispatchPage = async req => {
      pageCommands.push({ cmd: req.command, doc: req.documentID, val: req.args.value });
      return { ok: true };
    };
    await window.__navigateDeepLink(
      { kind: "document", label: "P.2", documentId: "doc-1", pageIndex: 1 },
      { delaysMs: [5], dispatch: dispatchPage },
    );
    await window.__navigateDeepLink(
      { kind: "document", label: "P.2", documentId: "doc-1", pageIndex: 1 },
      { delaysMs: [5], dispatch: dispatchPage },
    );

    // Sync listener: review domain dispatches aexus-review-membership-changed, settings domain calls reloadWorkspace
    let reviewEventSeen = false;
    let settingsReloadCalled = false;
    const origReload = window.__aexusStore.getState().reloadWorkspace;
    window.__aexusStore.setState({
      reloadWorkspace: async () => { settingsReloadCalled = true; },
    });
    const onReviewChanged = () => { reviewEventSeen = true; };
    window.addEventListener("aexus-review-membership-changed", onReviewChanged);
    window.dispatchEvent(new CustomEvent("aexus://data-changed", { detail: { domains: ["review", "settings"], studySetId: "study-1" } }));
    await new Promise(r => setTimeout(r, 180));
    window.removeEventListener("aexus-review-membership-changed", onReviewChanged);
    window.__aexusStore.setState({ reloadWorkspace: origReload });

    return { mindAttempts, pageCommands, reviewEventSeen, settingsReloadCalled };
  });
  assert.equal(deepLinkAndSync.mindAttempts, 3, "mind.select deep-link must retry until MindMapCanvas mounts");
  assert.equal(deepLinkAndSync.pageCommands.length, 2, "Repeated same-document page deep-link clicks must dispatch reader.page every time");
  assert.equal(deepLinkAndSync.pageCommands[1].cmd, "reader.page");
  assert.equal(deepLinkAndSync.pageCommands[1].val, "1");
  assert.equal(deepLinkAndSync.reviewEventSeen, true, "review data-changed must dispatch aexus-review-membership-changed");
  assert.equal(deepLinkAndSync.settingsReloadCalled, true, "settings data-changed must call reloadWorkspace()");
});

test("AI Round 3 pure contracts: engine normalization, cold-start resolution, review library actions, title localization & liveContext equality", () => {
  const tZh = zh => zh;
  const tEn = (_zh, en) => en;

  assert.equal(normalizeEngineKind("custom-my-agent"), "custom");
  assert.equal(normalizeEngineKind("custom:local-bot"), "custom");
  assert.equal(normalizeEngineKind("custom-claude-wrapper"), "custom");
  assert.equal(normalizeEngineKind("my-bot", "custom"), "custom");
  assert.equal(normalizeEngineKind("claude"), "claude");
  assert.equal(normalizeEngineKind("codex"), "codex");
  assert.equal(normalizeEngineKind("default"), "default");

  assert.equal(resolveActiveAiEngineId([], null, [], null), "default");
  assert.equal(resolveActiveAiEngineId([], null, [], "codex"), "codex");
  assert.equal(resolveActiveAiEngineId([], null, [
    { id: "claude", status: "ready" },
    { id: "codex", status: "ready" },
  ], "codex"), "codex");
  assert.equal(resolveActiveAiEngineId([{ id: "s1", engineId: "pi" }], "s1", [], "codex"), "pi");

  assert.equal(formatSessionTitle("新对话", tEn), "New chat");
  assert.equal(formatSessionTitle("New chat", tZh), "新对话");
  assert.equal(formatSessionTitle("", tEn), "New chat");
  assert.equal(formatSessionTitle("Custom Title", tEn), "Custom Title");

  const libReviewIds = resolveQuickActions({ workspace: "library", librarySection: "review" }, DEFAULT_AI_PERMISSION_POLICY).map(a => a.id);
  assert.equal(libReviewIds.includes("organize-folder"), false);
  assert.equal(libReviewIds.includes("batch-tag-classify"), false);
  assert.equal(libReviewIds.includes("inspect-review-decks"), true);
  assert.equal(libReviewIds.includes("generate-deck-flashcards"), true);
  assert.match(getHeroDescription({ workspace: "library", librarySection: "review" }, tZh), /复习卡片组|牌组/);
  assert.match(getHeroDescription({ workspace: "library", librarySection: "review" }, tEn), /review flashcard decks/i);
  assert.match(getComposerPlaceholder({ workspace: "library", librarySection: "review" }, tZh), /复习/);
  assert.match(getComposerPlaceholder({ workspace: "library", librarySection: "review" }, tEn), /review decks/i);

  for (const section of ["versions", "backup"]) {
    const ids = resolveQuickActions({ workspace: "library", librarySection: section }, DEFAULT_AI_PERMISSION_POLICY).map(a => a.id);
    assert.equal(ids.includes("organize-folder"), false, `${section} must exclude organize-folder`);
    assert.equal(ids.includes("batch-tag-classify"), false, `${section} must exclude batch-tag-classify`);
  }

  const ctxA = {
    workspace: "review",
    selectedItems: [{ id: "d1", kind: "document", title: "Paper" }],
    selectedNodeIds: ["n1"],
    selectedNodeTitles: ["Node 1"],
    activeCard: {
      cardId: "c1", deckName: "Deck A", frontTitle: "Q", frontPrompt: "P",
      backContent: "A", clozeMarkup: "", flipped: false, sourceNodeId: "n1",
      documentId: "d1", pageIndex: 2,
    },
  };
  const ctxB = {
    ...ctxA,
    selectedItems: [{ id: "d1", kind: "document", title: "Paper" }],
    selectedNodeIds: ["n1"],
    selectedNodeTitles: ["Node 1"],
    activeCard: { ...ctxA.activeCard },
  };
  assert.equal(isLiveContextEqual(ctxA, ctxB), true);
  assert.equal(isLiveContextEqual(ctxA, { ...ctxB, pageIndex: 3 }), false);
});

test("AI Round 3 E2E in real Chromium: 8x5 icon contrast >=3.5:1, 300px/380px zero truncation, Zen floating, fullscreen drag-rail, Windows drag spacer, model menu keyboard+IME, review context, custom CLI backfill, sync listener & backup restore", browserOptions, async t => {
  const { outputFiles } = buildSync({
    stdin: {
      contents: `
        import React from "react";
        import { createRoot } from "react-dom/client";
        import { AiAgentSidebar } from "./AiAgentSidebar";
        import { AiSidebarToggleButton } from "./AiSidebarToggleButton";
        import { AexusAgentIcon } from "./AexusAgentIcon";
        import { AiWorkspaceContextObserver, publishAiReviewCard } from "./useAiWorkspaceContext";
        import { useAiSyncListener } from "../../store/useAiSyncListener";
        import { useAiAgentStore } from "../../store/useAiAgentStore";
        import { aiAgentApi } from "../../api/aiAgent";
        import { useAexusStore } from "../../store/useAexusStore";
        import { useLiveCommands } from "../../store/liveCommands";
        import { deliverRouteAction } from "../../store/workspaceNavigation";

        const ALL_ENGINES = ["claude", "codex", "agy", "deepseekharness", "pi", "cline", "kilocode", "custom-local"];
        const liveCommandLog = [];
        window.__liveCommandLog = liveCommandLog;

        function Harness() {
          const open = useAiAgentStore(s => s.open);
          useAiSyncListener(true);
          useLiveCommands(req => {
            if (req.command === "reader.reload-data" || req.command === "study.reload-layout") {
              liveCommandLog.push({
                command: req.command,
                documentID: req.documentID ?? null,
                studySetID: req.studySetID ?? null,
                args: req.args,
              });
              return { ok: true };
            }
            return undefined;
          });
          return (
            <div className="aexus-shell">
              <AiWorkspaceContextObserver enabled={true} />
              <div className="aexus-workspace-host">
                <div className="study-shell" data-study-set-id="study-1">
                  <div className="study-primary">
                    <div className="ar-reader" data-reader-document-id="doc-primary" />
                  </div>
                  <section className="study-reference" data-reference-document-id="doc-ref">
                    <div className="ar-reader" data-reader-document-id="doc-ref" />
                  </section>
                </div>
                <div id="toggle-host">
                  <AiSidebarToggleButton />
                  <AiSidebarToggleButton compact />
                </div>
                <div id="icon-matrix">
                  {ALL_ENGINES.map(id => (
                    <span key={id} data-matrix-engine={id}>
                      <AexusAgentIcon engineId={id} size={18} />
                      <AexusAgentIcon engineId={id} size={15} />
                    </span>
                  ))}
                </div>
              </div>
              {open && <AiAgentSidebar />}
            </div>
          );
        }

        useAexusStore.setState({
          ready: true,
          platform: "macos",
          settings: { language: "zh-CN" },
          documents: [
            { id: "doc-primary", title: "Primary Paper", format: "pdf", pageCount: 120, currentPage: 4, isTrashed: false },
            { id: "doc-ref", title: "Reference Notes", format: "pdf", pageCount: 30, currentPage: 1, isTrashed: false },
            { id: "doc-short", title: "Short Doc", format: "pdf", pageCount: 5, currentPage: 0, isTrashed: false },
          ],
          studySets: [
            { id: "study-1", title: "Deep Reading Set", documentIDs: ["doc-primary", "doc-ref"], isTrashed: false },
          ],
          route: { kind: "document", documentId: "doc-primary", initialPage: 4 },
        });

        window.__aiStore = useAiAgentStore;
        window.__aiApi = aiAgentApi;
        window.__aexusStore = useAexusStore;
        window.__publishAiReviewCard = publishAiReviewCard;
        window.__deliverRouteAction = deliverRouteAction;

        createRoot(document.getElementById("root")).render(<Harness />);
      `,
      resolveDir: aiDir,
      loader: "tsx",
    },
    bundle: true,
    format: "iife",
    platform: "browser",
    jsx: "automatic",
    loader: { ".css": "empty" },
    define: { "process.env.NODE_ENV": '"development"' },
    write: false,
  });

  const cssFiles = [
    "contracts/themes.generated.css",
    "src/styles/tokens.css",
    "src/components/common/common.css",
    "src/components/common/AxSelect.css",
    "src/components/ai/AiSidebarToggleButton.css",
    "src/components/ai/AiAgentSidebar.css",
    "src/components/ai/AiPermissionPopover.css",
    "src/components/ai/AiMessageFeed.css",
    "src/components/ai/AiComposer.css",
  ];
  const combinedCss = cssFiles.map(rel => readFileSync(join(root, rel), "utf8")).join("\n");

  const browser = await chromium.launch({ executablePath, headless: true, args: ["--mute-audio"] });
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1280, height: 820 } });

  await page.setContent(`<!doctype html>
    <html data-theme="lightWhite" data-headless-host="true">
      <head><style>${combinedCss}</style></head>
      <body><div id="root"></div></body>
    </html>`);
  await page.addScriptTag({ content: outputFiles[0].text });
  await page.locator("#icon-matrix").waitFor({ state: "visible" });

  // 1. Cold-start toggle button uses neutral "default" before engines load + SVG mask/bookmark/compact check
  const coldStartKind = await page.locator('#toggle-host [data-control-id="ai.toggle_sidebar"] svg').first().getAttribute("data-agent-engine-kind");
  assert.equal(coldStartKind, "default");

  const svgAudit = await page.evaluate(() => {
    const svg = document.querySelector("#icon-matrix [data-matrix-engine='custom-local'] svg");
    const mask = svg?.querySelector("mask");
    const paths = Array.from(svg?.querySelectorAll("g[mask] path") ?? []).map(p => p.getAttribute("d") || "");
    const plate = svg?.querySelector("circle.aexus-agent-badge-plate");
    const compactClaudeLines = document.querySelectorAll("#icon-matrix [data-matrix-engine='claude'] svg[width='15'] .aexus-agent-badge-emblem line").length;
    const compactCodexLines = document.querySelectorAll("#icon-matrix [data-matrix-engine='codex'] svg[width='15'] .aexus-agent-badge-emblem line").length;
    return {
      kind: svg?.getAttribute("data-agent-engine-kind"),
      maskId: mask?.getAttribute("id") || "",
      hasBookmarkLeft: paths.some(d => d.includes("M9.6") && d.includes("11.8")),
      hasPlate: Boolean(plate),
      compactClaudeLines,
      compactCodexLines,
    };
  });
  assert.equal(svgAudit.kind, "custom");
  assert.equal(svgAudit.maskId.includes(":"), false);
  assert.equal(svgAudit.hasBookmarkLeft, true);
  assert.equal(svgAudit.hasPlate, true);
  assert.equal(svgAudit.compactClaudeLines, 3);
  assert.equal(svgAudit.compactCodexLines, 0);

  // 2. 8/8 engine emblem contrast >= 3.5:1 across ALL 5 themes
  const themes = ["lightWhite", "warmParchment", "eyeCareGreen", "darkBlack", "softGray"];
  const enginesList = ["claude", "codex", "agy", "deepseekharness", "pi", "cline", "kilocode", "custom-local"];
  for (const theme of themes) {
    await page.evaluate(th => { document.documentElement.dataset.theme = th; }, theme);
    const ratios = await page.evaluate(engs => engs.map(id => {
      const svg = document.querySelector(`#icon-matrix [data-matrix-engine="${id}"] svg`);
      const plate = svg.querySelector("circle.aexus-agent-badge-plate");
      const emblem = svg.querySelector(".aexus-agent-badge-emblem > *");
      const plateFill = getComputedStyle(plate).fill;
      const cs = getComputedStyle(emblem);
      const fg = cs.stroke && cs.stroke !== "none" ? cs.stroke : cs.fill;
      return { id, fg, plateFill };
    }), enginesList);
    for (const row of ratios) {
      const cr = contrastRatio(row.fg, row.plateFill);
      assert.ok(cr >= 3.5, `Theme ${theme} engine ${row.id} contrast ${cr.toFixed(2)} must be >= 3.5:1`);
    }
  }
  await page.evaluate(() => { document.documentElement.dataset.theme = "lightWhite"; });

  await page.locator('#toggle-host [data-control-id="ai.toggle_sidebar"]').first().click();
  await page.locator(".ai-sidebar").waitFor({ state: "visible" });
  await page.waitForFunction(() => window.__aiStore.getState().initialized === true);

  // 3. MindMap Zen floating
  assert.equal(await page.locator(".ai-sidebar").getAttribute("data-floating"), "false");
  await page.evaluate(() => {
    document.documentElement.dataset.mindmapZen = "true";
    window.dispatchEvent(new CustomEvent("aexus:mindmap-zen", { detail: true }));
  });
  await page.waitForFunction(() => document.querySelector(".ai-sidebar")?.getAttribute("data-floating") === "true");
  const zenZ = await page.evaluate(() => Number(getComputedStyle(document.querySelector(".ai-sidebar")).zIndex));
  assert.ok(zenZ > 820);
  await page.evaluate(() => {
    delete document.documentElement.dataset.mindmapZen;
    window.dispatchEvent(new CustomEvent("aexus:mindmap-zen", { detail: false }));
  });
  await page.waitForFunction(() => document.querySelector(".ai-sidebar")?.getAttribute("data-floating") === "false");

  // 4. Fullscreen collapses .ai-drag-rail; Windows drag spacer + isMacPlatform("darwin")
  assert.equal(await page.evaluate(() => document.querySelector(".ai-drag-rail")?.getBoundingClientRect().height ?? 0), 32);
  await page.evaluate(() => { document.documentElement.dataset.windowFullscreen = "true"; });
  assert.equal(await page.evaluate(() => document.querySelector(".ai-drag-rail")?.getBoundingClientRect().height ?? 0), 0);
  await page.evaluate(() => { delete document.documentElement.dataset.windowFullscreen; });

  await page.evaluate(() => window.__aexusStore.setState({ platform: "windows" }));
  const winHeaderAudit = await page.evaluate(() => {
    const spacer = document.querySelector(".ai-header-drag-spacer");
    const pill = document.querySelector(".ai-session-pill");
    const toggleBtn = document.querySelector('#toggle-host [data-control-id="ai.toggle_sidebar"]');
    return {
      spacerHasAttr: spacer?.hasAttribute("data-tauri-drag-region"),
      spacerWidth: spacer?.getBoundingClientRect().width ?? 0,
      pillFlexGrow: getComputedStyle(pill).flexGrow,
      toggleTitle: toggleBtn?.getAttribute("title") ?? "",
    };
  });
  assert.equal(winHeaderAudit.spacerHasAttr, true);
  assert.ok(winHeaderAudit.spacerWidth >= 8);
  assert.equal(winHeaderAudit.pillFlexGrow, "0");
  assert.match(winHeaderAudit.toggleTitle, /Ctrl\+J/);

  await page.evaluate(() => window.__aexusStore.setState({ platform: "darwin" }));
  assert.match((await page.locator('#toggle-host [data-control-id="ai.toggle_sidebar"]').first().getAttribute("title")) ?? "", /⌘J/);

  // 5. Permission popover at 300px zero truncation + cross-doc boundDoc page count validation
  await page.evaluate(() => window.__aiStore.getState().setWidth(300, false));
  await page.locator('[data-control-id="ai.permission_shield"]').click();
  await page.locator(".ai-perm-popover").waitFor({ state: "visible" });
  const permAudit300 = await page.evaluate(() => Array.from(document.querySelectorAll(".ai-perm-popover .ax-segmented-btn")).map(btn => ({
    text: btn.textContent?.trim(),
    scrollWidth: btn.scrollWidth,
    clientWidth: btn.clientWidth,
  })));
  assert.equal(permAudit300.length, 7);
  for (const b of permAudit300) {
    assert.ok(b.scrollWidth <= b.clientWidth + 1, `Button "${b.text}" truncated at 300px`);
  }

  await page.evaluate(() => {
    const sid = window.__aiStore.getState().activeSessionId;
    const sessions = window.__aiStore.getState().sessions.map(s => s.id !== sid ? s : {
      ...s,
      permission: {
        preset: "scoped",
        pageScope: { mode: "allowOnly", ranges: "1-50", documentId: "doc-primary" },
        capabilities: { read: true, excerpt: true, outline: true, mindmap: true, studyset: true },
      },
    });
    window.__aiStore.setState({ sessions });
    window.__aexusStore.setState({ route: { kind: "document", documentId: "doc-short", initialPage: 0 } });
  });
  await page.waitForTimeout(180);
  const crossDocValidation = await page.evaluate(() => ({
    invalidClass: document.querySelector(".ai-perm-range-input")?.classList.contains("is-invalid") ?? false,
    text: document.querySelector(".ai-perm-validation")?.textContent ?? "",
  }));
  assert.equal(crossDocValidation.invalidClass, false);
  assert.match(crossDocValidation.text, /120/);
  await page.keyboard.press("Escape");
  await page.locator(".ai-perm-popover").waitFor({ state: "detached" });

  // 6. English title localization + 380px Model (gpt-5.4) zero clip + no inline style
  await page.evaluate(() => {
    window.__aiStore.getState().setWidth(380, false);
    window.__aexusStore.setState({ settings: { language: "en" } });
    const sid = window.__aiStore.getState().activeSessionId;
    window.__aiStore.setState({
      sessions: window.__aiStore.getState().sessions.map(s => (
        s.id === sid ? { ...s, title: "新对话", engineId: "codex", model: null } : s
      )),
    });
  });
  assert.equal(await page.locator(".ai-session-pill-label").textContent(), "New chat");
  const composer380Audit = await page.evaluate(() => {
    const input = document.querySelector(".ai-model-input");
    const cs = getComputedStyle(input);
    const canvas = document.createElement("canvas");
    const ctx = canvas.getContext("2d");
    ctx.font = `${cs.fontWeight} ${cs.fontSize} ${cs.fontFamily}`;
    const placeholderW = ctx.measureText(input.placeholder).width;
    const innerW = input.getBoundingClientRect().width
      - parseFloat(cs.borderLeftWidth) - parseFloat(cs.borderRightWidth)
      - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight);
    return {
      placeholder: input.placeholder,
      placeholderW,
      innerW,
      hasInlineStyle: document.querySelector(".ai-composer-engine-mark")?.hasAttribute("style") ?? false,
    };
  });
  assert.equal(composer380Audit.placeholder, "Model (gpt-5.4)");
  assert.ok(composer380Audit.innerW >= composer380Audit.placeholderW);
  assert.equal(composer380Audit.hasInlineStyle, false);

  // 7. Model menu IME guard + keyboard nav + focus return to .ai-model-picker-btn
  await page.locator('[data-control-id="ai.model_presets"]').click();
  await page.locator(".ai-model-menu").waitFor({ state: "visible" });
  await page.evaluate(() => {
    window.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", keyCode: 229, bubbles: true, cancelable: true }));
  });
  assert.equal(await page.locator(".ai-model-menu").isVisible(), true);
  await page.keyboard.press("End");
  await page.keyboard.press("Enter");
  await page.locator(".ai-model-menu").waitFor({ state: "detached" });
  assert.equal(await page.evaluate(() => document.querySelector(".ai-model-input")?.value), "o3");
  assert.equal(await page.evaluate(() => document.activeElement?.getAttribute("data-control-id")), "ai.model_presets");

  // 8. Custom CLI dialog backfills args/promptArgMode/env from engine.customProfile
  await page.evaluate(() => {
    const engines = [
      ...window.__aiStore.getState().engines,
      {
        id: "custom-restarted", name: "Restarted CLI", kind: "custom",
        binaryPath: "/opt/bin/restarted", status: "ready", version: "custom",
        healthError: null, supportsResume: false, supportsStreaming: true, isCustom: true, defaultModels: [],
        customProfile: {
          id: "custom-restarted", name: "Restarted CLI", command: "/opt/bin/restarted",
          args: ["--fast", "--json"], promptArgMode: "stdin", env: { API_KEY: "secret-123", MODE: "strict" },
        },
      },
    ];
    window.__aiStore.setState({ engines, customProfilesById: {} });
  });
  await page.locator('[data-control-id="ai.manage_custom_cli"]').click();
  await page.locator("dialog.ax-dialog[open]").waitFor({ state: "visible" });
  await page.locator('.ai-custom-existing-row button[aria-label="Edit Restarted CLI"]').click();
  const backfilled = await page.evaluate(() => {
    const inputs = document.querySelectorAll(".ai-custom-form input");
    return {
      name: inputs[0]?.value,
      command: inputs[1]?.value,
      args: inputs[2]?.value,
      envVal: document.querySelector('[data-control-id="ai.custom_env_input"]')?.value,
      stdinChecked: document.querySelector('.ai-custom-form .ax-segmented-btn[aria-checked="true"]')?.textContent,
    };
  });
  assert.equal(backfilled.args, "--fast --json");
  assert.match(backfilled.envVal ?? "", /API_KEY=secret-123/);
  assert.match(backfilled.stdinChecked ?? "", /stdin/i);
  await page.keyboard.press("Escape");
  await page.locator("dialog.ax-dialog[open]").waitFor({ state: "detached" });

  // 9. SessionPopover global group + EN title localization
  await page.evaluate(() => {
    const now = new Date().toISOString();
    const base = window.__aiStore.getState().sessions[0];
    window.__aiStore.setState({
      sessions: [
        { ...base, id: "s-doc", title: "Doc Chat", scopeKind: "document", scopeId: "doc-short", updatedAt: now },
        { ...base, id: "s-global", title: "新对话", scopeKind: "global", scopeId: null, updatedAt: now },
        { ...base, id: "s-other", title: "Other Doc", scopeKind: "document", scopeId: "doc-primary", updatedAt: now },
      ],
      activeSessionId: "s-doc",
    });
  });
  await page.locator('[data-control-id="ai.session_switcher"]').click();
  await page.locator(".ai-session-popover").waitFor({ state: "visible" });
  const sessionGroups = await page.evaluate(() => ({
    context: document.querySelectorAll('[data-ai-session-group="context"] .ai-session-row').length,
    global: document.querySelectorAll('[data-ai-session-group="global"] .ai-session-row').length,
    globalTitle: document.querySelector('[data-ai-session-group="global"] .ai-session-title')?.textContent,
    other: document.querySelectorAll('[data-ai-session-group="other"] .ai-session-row').length,
  }));
  assert.equal(sessionGroups.context, 1);
  assert.equal(sessionGroups.global, 1);
  assert.equal(sessionGroups.globalTitle, "New chat");
  assert.equal(sessionGroups.other, 1);
  await page.keyboard.press("Escape");
  await page.locator(".ai-session-popover").waitFor({ state: "detached" });

  // 10. Review workspace syncWorkspaceContextFromStore preserves activeCard, reviewDeckName & document metadata on refresh
  const reviewSync = await page.evaluate(() => {
    window.__aexusStore.setState({ route: { kind: "review", studySetId: null, initialDeckName: "Initial Deck" } });
    window.__publishAiReviewCard(
      {
        cardId: "card-99", deckName: "Switched Deck", frontTitle: "Eigenvalues",
        frontPrompt: "Define eigenvalue", backContent: "Av = λv", clozeMarkup: "",
        flipped: false, sourceNodeId: "n1", documentId: "doc-primary", pageIndex: 7,
      },
      { studySetId: "study-1", reviewDeckName: "Switched Deck" },
    );
    window.__aexusStore.setState({
      documents: [...window.__aexusStore.getState().documents],
      studySets: [...window.__aexusStore.getState().studySets],
    });
    return window.__aiStore.getState().liveContext;
  });
  assert.equal(reviewSync.activeCard?.cardId, "card-99");
  assert.equal(reviewSync.reviewDeckName, "Switched Deck");
  assert.equal(reviewSync.documentTitle, "Primary Paper");
  assert.equal(reviewSync.documentFormat, "pdf");
  assert.equal(reviewSync.pageCount, 120);

  // 11. useAiSyncListener: study.reload-layout, referenceID comparison reload, doc smart-crop/ocr reader reload
  const syncResults = await page.evaluate(async () => {
    window.__liveCommandLog.length = 0;
    const studyRoute = { kind: "study", studySetId: "study-1" };
    window.__aexusStore.setState({ route: studyRoute });
    window.__deliverRouteAction(studyRoute);
    window.__aiStore.getState().setLiveContext({ workspace: "study", studySetId: "study-1", documentId: "doc-primary" });

    window.dispatchEvent(new CustomEvent("aexus://data-changed", { detail: { domains: ["library", "mindmap"], studySetId: "study-1" } }));
    window.dispatchEvent(new CustomEvent("aexus://data-changed", { detail: { domains: ["layout"], studySetId: "study-1" } }));
    window.dispatchEvent(new CustomEvent("aexus://data-changed", { detail: { domains: ["excerpts"], documentId: "doc-ref", studySetId: "study-1" } }));
    window.dispatchEvent(new CustomEvent("aexus://data-changed", { detail: { domains: ["library"], documentId: "doc-primary" } }));
    await new Promise(r => setTimeout(r, 80));

    const docRoute = { kind: "document", documentId: "doc-primary", initialPage: 0 };
    window.__aexusStore.setState({ route: docRoute });
    window.__deliverRouteAction(docRoute);
    window.dispatchEvent(new CustomEvent("aexus://data-changed", { detail: { domains: ["library"], documentId: "doc-primary" } }));
    await new Promise(r => setTimeout(r, 80));
    return window.__liveCommandLog.slice();
  });
  assert.ok(syncResults.filter(c => c.command === "study.reload-layout" && c.args?.studySetID === "study-1").length >= 2);
  assert.ok(syncResults.some(c => c.command === "reader.reload-data" && c.documentID === "doc-ref" && c.studySetID === "study-1"));
  assert.ok(syncResults.some(c => c.command === "reader.reload-data" && c.documentID === "doc-primary" && c.studySetID === "study-1"));
  assert.ok(syncResults.some(c => c.command === "reader.reload-data" && c.documentID === "doc-primary" && c.studySetID === null));

  // 12. replaceLiveContext / setLiveContext shallow equality short-circuits redundant notifications
  const perfAudit = await page.evaluate(() => {
    const store = window.__aiStore;
    let count = 0;
    const unsub = store.subscribe((state, prev) => { if (state.liveContext !== prev.liveContext) count += 1; });
    const snap = store.getState().liveContext;
    store.getState().replaceLiveContext({ ...snap, selectedNodeIds: [...(snap.selectedNodeIds ?? [])], selectedNodeTitles: [...(snap.selectedNodeTitles ?? [])] });
    store.getState().setLiveContext({ documentId: snap.documentId, pageIndex: snap.pageIndex });
    unsub();
    return count;
  });
  assert.equal(perfAudit, 0);

  // 13. Pressed AiSidebarToggleButton keeps color locked to var(--accent-text) in all 5 themes
  for (const theme of themes) {
    await page.evaluate(th => { document.documentElement.dataset.theme = th; }, theme);
    const pressed = await page.evaluate(() => {
      const btn = document.querySelector('#toggle-host [data-control-id="ai.toggle_sidebar"]');
      const probe = document.createElement("span");
      probe.style.color = "var(--accent-text)";
      document.body.appendChild(probe);
      const expected = getComputedStyle(probe).color;
      probe.remove();
      return { pressed: btn?.getAttribute("aria-pressed"), actual: getComputedStyle(btn).color, expected };
    });
    assert.equal(pressed.pressed, "true");
    assert.equal(pressed.actual, pressed.expected, `Pressed toggle color must match var(--accent-text) in ${theme}`);
  }
  await page.evaluate(() => { document.documentElement.dataset.theme = "lightWhite"; });

  // 14. aexus:library-restored triggers resetAfterLibraryRestore
  const restoreAudit = await page.evaluate(async () => {
    const store = window.__aiStore;
    store.setState({ runningSessionIds: { "s-doc": "run-in-flight" }, draftBySession: { "s-doc": "unsaved draft" } });
    window.dispatchEvent(new CustomEvent("aexus:library-restored"));
    await new Promise(r => setTimeout(r, 100));
    const after = store.getState();
    return {
      runningCount: Object.keys(after.runningSessionIds).length,
      draftKeys: Object.keys(after.draftBySession).length,
      sessionCount: after.sessions.length,
    };
  });
  assert.equal(restoreAudit.runningCount, 0);
  assert.equal(restoreAudit.draftKeys, 0);
  assert.ok(restoreAudit.sessionCount >= 1);

  // 15. P1-02: Unflipped cloze review card never leaks auto-generated stripped title or raw cloze markup in AiComposer pill
  const clozePillCheck = await page.evaluate(async () => {
    window.__aexusStore.setState({ route: { kind: "review", studySetId: null, initialDeckName: "地理" } });
    window.__publishAiReviewCard(
      {
        cardId: "cloze-leak-1",
        deckName: "地理",
        frontTitle: "中国的首都是北京",
        frontPrompt: "中国的首都是{{c1::北京}}",
        backContent: "北京",
        clozeMarkup: "中国的首都是{{c1::北京}}",
        flipped: false,
        sourceNodeId: null,
        documentId: null,
        pageIndex: null,
      },
      { studySetId: null, reviewDeckName: "地理" },
    );
    await new Promise(r => setTimeout(r, 40));
    const pill = document.querySelector('[data-ai-review-card="true"]');
    const unflippedText = pill?.textContent ?? "";
    const unflippedTitle = pill?.getAttribute("title") ?? "";

    window.__publishAiReviewCard(
      {
        cardId: "cloze-leak-1",
        deckName: "地理",
        frontTitle: "中国的首都是北京",
        frontPrompt: "中国的首都是{{c1::北京}}",
        backContent: "北京",
        clozeMarkup: "中国的首都是{{c1::北京}}",
        flipped: true,
        sourceNodeId: null,
        documentId: null,
        pageIndex: null,
      },
      { studySetId: null, reviewDeckName: "地理" },
    );
    await new Promise(r => setTimeout(r, 40));
    const flippedText = document.querySelector('[data-ai-review-card="true"]')?.textContent ?? "";
    return { unflippedText, unflippedTitle, flippedText };
  });
  assert.ok(!clozePillCheck.unflippedText.includes("北京"), `Unflipped cloze card pill must not leak answer: ${clozePillCheck.unflippedText}`);
  assert.ok(!clozePillCheck.unflippedTitle.includes("北京"), `Unflipped cloze card title tooltip must not leak answer: ${clozePillCheck.unflippedTitle}`);
  assert.match(clozePillCheck.unflippedText, /中国的首都是\[…\]/);
  assert.match(clozePillCheck.flippedText, /中国的首都是北京/);

  // 16. P1-04: Merge backup restore preserves unsaved prompt draft, model draft, active session, and running tasks without calling cancelRun
  await page.locator('[data-control-id="ai.model_input"]').fill("claude-merge-draft");
  const mergeAudit = await page.evaluate(async () => {
    const store = window.__aiStore;
    const api = window.__aiApi;
    const origCancel = api.cancelRun.bind(api);
    const origList = api.listSessions.bind(api);
    const origMsgs = api.getMessages.bind(api);
    let cancelCalls = 0;
    const active = store.getState().sessions[0];
    const mergedNew = {
      ...active,
      id: "s-merged-imported",
      title: "Merged Backup Chat",
      updatedAt: new Date().toISOString(),
    };
    store.setState({
      activeSessionId: active.id,
      draftBySession: { [active.id]: "unsaved merge prompt draft" },
      runningSessionIds: { [active.id]: "run-live-merge" },
    });
    api.cancelRun = async (...args) => {
      cancelCalls += 1;
      return origCancel(...args);
    };
    api.listSessions = async () => [active, mergedNew];
    api.getMessages = async () => [];

    window.dispatchEvent(new CustomEvent("aexus:library-restored", { detail: { mode: "merge" } }));
    await new Promise(r => setTimeout(r, 80));

    api.cancelRun = origCancel;
    api.listSessions = origList;
    api.getMessages = origMsgs;

    const after = store.getState();
    const modelInputVal = document.querySelector('[data-control-id="ai.model_input"]')?.value ?? "";
    return {
      cancelCalls,
      activeSessionId: after.activeSessionId,
      expectedActiveId: active.id,
      draft: after.draftBySession[active.id],
      runningRunId: after.runningSessionIds[active.id],
      sessionIds: after.sessions.map(s => s.id),
      modelInputVal,
    };
  });
  assert.equal(mergeAudit.cancelCalls, 0, "Merge restore must never call cancelRun");
  assert.equal(mergeAudit.activeSessionId, mergeAudit.expectedActiveId, "Merge restore must preserve activeSessionId");
  assert.equal(mergeAudit.draft, "unsaved merge prompt draft", "Merge restore must preserve unsaved draftBySession");
  assert.equal(mergeAudit.runningRunId, "run-live-merge", "Merge restore must preserve runningSessionIds");
  assert.equal(mergeAudit.modelInputVal, "claude-merge-draft", "Merge restore must preserve modelDraftBySession");
  assert.ok(mergeAudit.sessionIds.includes("s-merged-imported"), "Merge restore must load newly merged sessions");

  // 17. P2-01: Stale in-flight initialize() resolving after resetAfterLibraryRestore() must NOT overwrite restored sessions
  const staleInitAudit = await page.evaluate(async () => {
    const store = window.__aiStore;
    const api = window.__aiApi;
    const origList = api.listSessions.bind(api);
    const origEngines = api.listEngines.bind(api);
    const origMsgs = api.getMessages.bind(api);
    const base = store.getState().sessions[0];
    const staleSession = { ...base, id: "s-stale-pre-restore", title: "Stale Pre-Restore" };
    const restoredSession = { ...base, id: "s-restored-fresh", title: "Restored Fresh" };

    let resolveStaleList;
    let listCall = 0;
    api.listSessions = () => {
      listCall += 1;
      if (listCall === 1) {
        return new Promise(resolve => { resolveStaleList = () => resolve([staleSession]); });
      }
      return Promise.resolve([restoredSession]);
    };
    api.listEngines = async () => store.getState().engines;
    api.getMessages = async () => [];

    store.setState({ initialized: false, sessions: [], activeSessionId: null, runningSessionIds: {} });
    const staleInitPromise = store.getState().initialize();
    await new Promise(r => setTimeout(r, 20));

    // Trigger library restore while initialize() is still in flight
    await store.getState().resetAfterLibraryRestore("replace");
    const afterRestoreIds = store.getState().sessions.map(s => s.id);

    // Now release the stale initialize() response
    resolveStaleList?.();
    await staleInitPromise;
    await new Promise(r => setTimeout(r, 20));

    api.listSessions = origList;
    api.listEngines = origEngines;
    api.getMessages = origMsgs;

    return {
      afterRestoreIds,
      afterStaleResolveIds: store.getState().sessions.map(s => s.id),
      activeSessionId: store.getState().activeSessionId,
    };
  });
  assert.deepEqual(staleInitAudit.afterRestoreIds, ["s-restored-fresh"]);
  assert.deepEqual(staleInitAudit.afterStaleResolveIds, ["s-restored-fresh"], "Delayed initialize() must never clobber restored sessions");
  assert.equal(staleInitAudit.activeSessionId, "s-restored-fresh");

  // 18. P2-R01: During Merge restore, if user switches from session A to session B while getMessages(A) is in-flight,
  //     completing the merge refresh must preserve session B instead of snapping back to A.
  const mergeSwitchAudit = await page.evaluate(async () => {
    const store = window.__aiStore;
    const api = window.__aiApi;
    const origList = api.listSessions.bind(api);
    const origMsgs = api.getMessages.bind(api);
    const origCreate = api.createSession.bind(api);
    const base = store.getState().sessions[0];
    const sessA = { ...base, id: "s-merge-a", title: "Session A" };
    const sessB = { ...base, id: "s-merge-b", title: "Session B" };

    let releaseAMsgs;
    api.listSessions = async () => [sessA, sessB];
    api.getMessages = id => {
      if (id === sessA.id) {
        return new Promise(resolve => { releaseAMsgs = () => resolve([]); });
      }
      return Promise.resolve([]);
    };

    store.setState({ sessions: [sessA, sessB], activeSessionId: sessA.id });
    const mergePromise = store.getState().resetAfterLibraryRestore("merge");
    for (let i = 0; i < 40 && !releaseAMsgs; i++) await new Promise(r => setTimeout(r, 5));
    await store.getState().selectSession(sessB.id);
    releaseAMsgs?.();
    await mergePromise;
    const afterSwitchActive = store.getState().activeSessionId;

    let createdCount = 0;
    api.createSession = async req => {
      createdCount += 1;
      return { ...base, id: `s-merge-created-${createdCount}`, title: req?.title ?? "New" };
    };

    releaseAMsgs = null;
    store.setState({ sessions: [sessA], activeSessionId: sessA.id });
    const mergeDuringMsgs = store.getState().resetAfterLibraryRestore("merge");
    for (let i = 0; i < 40 && !releaseAMsgs; i++) await new Promise(r => setTimeout(r, 5));
    const createdDuringMsgs = await store.getState().createSession({ title: "Created During Msgs" });
    releaseAMsgs?.();
    await mergeDuringMsgs;
    const afterCreateDuringMsgsActive = store.getState().activeSessionId;
    const afterCreateDuringMsgsIds = store.getState().sessions.map(s => s.id);

    let releaseList;
    api.listSessions = () => new Promise(resolve => { releaseList = () => resolve([sessA, sessB]); });
    api.getMessages = async () => [];
    store.setState({ sessions: [sessA], activeSessionId: sessA.id });
    const mergeDuringList = store.getState().resetAfterLibraryRestore("merge");
    for (let i = 0; i < 40 && !releaseList; i++) await new Promise(r => setTimeout(r, 5));
    const createdDuringList = await store.getState().createSession({ title: "Created During List" });
    releaseList?.();
    await mergeDuringList;
    const afterCreateDuringListActive = store.getState().activeSessionId;
    const afterCreateDuringListIds = store.getState().sessions.map(s => s.id);

    api.listSessions = origList;
    api.getMessages = origMsgs;
    api.createSession = origCreate;
    return {
      afterSwitchActive,
      createdDuringMsgsId: createdDuringMsgs.id,
      afterCreateDuringMsgsActive,
      afterCreateDuringMsgsIds,
      createdDuringListId: createdDuringList.id,
      afterCreateDuringListActive,
      afterCreateDuringListIds,
    };
  });
  assert.equal(mergeSwitchAudit.afterSwitchActive, "s-merge-b");
  assert.equal(mergeSwitchAudit.afterCreateDuringMsgsActive, mergeSwitchAudit.createdDuringMsgsId);
  assert.ok(mergeSwitchAudit.afterCreateDuringMsgsIds.includes(mergeSwitchAudit.createdDuringMsgsId));
  assert.equal(mergeSwitchAudit.afterCreateDuringListActive, mergeSwitchAudit.createdDuringListId);
  assert.ok(mergeSwitchAudit.afterCreateDuringListIds.includes(mergeSwitchAudit.createdDuringListId));
});

test("P1-02 buildAiReviewCardPayload & sanitizeUnflippedCardTitle never leak unflipped cloze answers", () => {
  const baseCard = {
    id: "card-cloze-1",
    studySetID: "study-1",
    deckName: "地理",
    questionMode: "cloze",
    frontTitle: "中国的首都是北京",
    frontPrompt: "中国的首都是{{c1::北京}}",
    backContent: "北京",
    clozeMarkup: "中国的首都是{{c1::北京}}",
    sourceNodeID: null,
    documentID: null,
    pageIndex: null,
    createdAt: 0,
    updatedAt: 0,
    dueAt: 0,
    stability: 1,
    difficulty: 5,
    reps: 0,
    lapses: 0,
    state: "new",
    lastReviewedAt: null,
    isStarred: false,
    tags: [],
    colorIndex: 0,
  };

  const unflipped = buildAiReviewCardPayload(baseCard, "dueStage", false, []);
  assert.ok(unflipped);
  assert.equal(unflipped.flipped, false);
  assert.ok(!unflipped.frontTitle.includes("北京"), `frontTitle must not leak unflipped answer: ${unflipped.frontTitle}`);
  assert.equal(unflipped.frontTitle, "中国的首都是[…]");

  const flipped = buildAiReviewCardPayload(baseCard, "dueStage", true, []);
  assert.ok(flipped);
  assert.equal(flipped.flipped, true);
  assert.equal(flipped.frontTitle, "中国的首都是北京");

  // Direct markup in frontTitle is masked
  assert.equal(
    sanitizeUnflippedCardTitle("概念 ==核心答案== 与 {{c1::标签答案}}", "", ""),
    "概念 […] 与 […]",
  );
  // Truncated auto-title and single-char CJK answer are suppressed
  assert.equal(
    sanitizeUnflippedCardTitle("中国的首都是北京…", "中国的首都是{{c1::北京城市副中心}}", "中国的首都是{{c1::北京城市副中心}}"),
    "中国的首都是[…]",
  );
  assert.equal(
    sanitizeUnflippedCardTitle("热力学核心概念是熵", "热力学核心概念是{{c1::熵}}", "热力学核心概念是{{c1::熵}}"),
    "热力学核心概念是[…]",
  );
  // Pure cloze answer title with pure-blank body suppresses to empty string
  assert.equal(sanitizeUnflippedCardTitle("北京", "{{c1::北京}}", "{{c1::北京}}"), "");
  // P1-R01: Markdown/LaTeX-formatted cloze answers must still suppress plain-text frontTitle leaks
  assert.equal(
    sanitizeUnflippedCardTitle("中国的首都是北京", "中国的首都是[…]", "中国的首都是{{c1::**北京**}}"),
    "中国的首都是[…]",
  );
  assert.equal(
    sanitizeUnflippedCardTitle("中国的首都是北京", "中国的首都是{{c1::**北京**}}", "中国的首都是{{c1::**北京**}}"),
    "中国的首都是[…]",
  );
  assert.equal(
    sanitizeUnflippedCardTitle("核心公式是 E=mc^2", "核心公式是 {{c1::$E=mc^2$}}", "核心公式是 {{c1::$E=mc^2$}}"),
    "核心公式是 […]",
  );
  assert.equal(
    sanitizeUnflippedCardTitle("核心公式是 E=mc^2", "核心公式是 […]", "核心公式是 {{c1::\\(E=mc^2\\)}}"),
    "核心公式是 […]",
  );
  assert.equal(
    sanitizeUnflippedCardTitle("矩阵公式 A=QR", "矩阵公式 […]", "矩阵公式 {{c1::\\[A=QR\\]}}"),
    "矩阵公式 […]",
  );
  assert.equal(
    sanitizeUnflippedCardTitle("使用 `SQLite` 存储", "使用 {{c1::`SQLite`}} 存储", "使用 {{c1::`SQLite`}} 存储"),
    "使用 […] 存储",
  );
  assert.equal(
    sanitizeUnflippedCardTitle("地理：北京", "中国的首都是[…]", "", "中国的首都是{{c1::北京}}"),
    "中国的首都是[…]",
  );
  // Safe custom title that does not leak answer is preserved
  assert.equal(sanitizeUnflippedCardTitle("地理常识", "中国的首都是{{c1::北京}}", "中国的首都是{{c1::北京}}"), "地理常识");
  // Safe non-cloze card title is preserved
  assert.equal(sanitizeUnflippedCardTitle("Eigenvalues", "Define eigenvalue", ""), "Eigenvalues");
});
