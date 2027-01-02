import "./NotePaper.css";
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import type { ClipboardEvent, DragEvent, PointerEvent, ReactNode } from "react";
import { Check, Eraser, ImagePlus, Pencil, Plus, Trash2, Type, X } from "lucide-react";
import { HIGHLIGHT_PALETTE, type CodablePoint, type PdfExtendedNote } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { useAexusStore } from "../../store/useAexusStore";
import { NoteResource } from "./NoteResource";
import { ReaderArticle } from "./ReaderArticle";

export type PaperNote = PdfExtendedNote;
type PaperStroke = NonNullable<PaperNote["strokes"]>[number];
type Tool = "text" | "pen" | "eraser";
type Update = (edit: (previous: PaperNote) => PaperNote) => void;
type Gesture = { id: number; tool: Tool; viewScale: number; inkScale: number; stroke: PaperStroke; removed: Set<string> };

export interface InlineNoteEditorProps {
  busy?: boolean;
  canDelete?: boolean;
  conflict?: { id: string; latest?: PaperNote } | null;
  onUpdate: Update;
  onSave: () => void;
  onClose: () => void;
  onDelete?: () => void;
  onSaveImage: (dataUrl: string) => Promise<string>;
  onError?: (error: unknown) => void;
  onResolveConflict?: (action: "loadLatest" | "saveAsNew") => void;
}

const PEN_WIDTHS = [1.5, 2.5, 4.5] as const;
const noteToolMemory = new Map<string, { tool: Tool; color: number; penWidth: number }>();
useAexusStore.subscribe((state, previous) => {
  if (state.dbPath !== previous.dbPath) noteToolMemory.clear();
});

function segmentDistance(p: CodablePoint, a: CodablePoint, b: CodablePoint) {
  const dx = b.x - a.x, dy = b.y - a.y, len = dx * dx + dy * dy;
  const t = len ? Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len)) : 0;
  return Math.hypot(p.x - a.x - dx * t, p.y - a.y - dy * t);
}

function near(a: CodablePoint, b: CodablePoint, c: CodablePoint, d: CodablePoint, radius: number) {
  const cross = (p: CodablePoint, q: CodablePoint, r: CodablePoint) => (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x);
  if (cross(a, b, c) * cross(a, b, d) < 0 && cross(c, d, a) * cross(c, d, b) < 0) return true;
  return Math.min(segmentDistance(a, c, d), segmentDistance(b, c, d), segmentDistance(c, a, b), segmentDistance(d, a, b)) <= radius;
}

function Ink({ stroke }: { stroke: PaperStroke }) {
  const color = (HIGHLIGHT_PALETTE[stroke.colorIndex] ?? HIGHLIGHT_PALETTE[0]).cardHeader;
  const first = stroke.points[0];
  if (!first) return null;
  return stroke.points.length === 1
    ? <circle cx={first.x} cy={first.y} r={stroke.width / 2} fill={color} />
    : <polyline points={stroke.points.map(p => p.x + "," + p.y).join(" ")} fill="none" stroke={color} strokeWidth={stroke.width} strokeLinecap="round" strokeLinejoin="round" />;
}

function readFileAsDataUrl(file: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => typeof reader.result === "string" ? resolve(reader.result) : reject(new Error("无法读取图片"));
    reader.onerror = () => reject(reader.error ?? new Error("无法读取图片"));
    reader.readAsDataURL(file);
  });
}

function extractImageFiles(list: DataTransferItemList | FileList | null | undefined): File[] {
  if (!list) return [];
  const files: File[] = [];
  if ("length" in list) {
    for (let i = 0; i < list.length; i++) {
      const entry = list[i];
      if (entry instanceof File) {
        if (entry.type.startsWith("image/")) files.push(entry);
      } else if (entry && "kind" in entry && entry.kind === "file" && entry.type.startsWith("image/")) {
        const f = entry.getAsFile();
        if (f) files.push(f);
      }
    }
  }
  return files;
}

export function noteHasContent(note: PaperNote): boolean {
  return Boolean(
    note.strokes?.some(s => s.points.length > 0) ||
    note.blocks.some(b => b.content.trim() || b.imagePath || b.drawingStrokes?.length),
  );
}

export function NotePaper({
  note,
  widthPt,
  editor,
  onOpen,
  disabled = false,
  allowPlacement = true,
}: {
  note: PaperNote;
  widthPt?: number;
  editor?: InlineNoteEditorProps;
  onOpen?: () => void;
  disabled?: boolean;
  allowPlacement?: boolean;
}) {
  const t = useText();
  const platform = useAexusStore(s => s.platform);
  const unitRef = useRef<HTMLDivElement>(null);
  const box = useRef<HTMLDivElement>(null);
  const canvas = useRef<HTMLDivElement>(null);
  const fileInput = useRef<HTMLInputElement>(null);
  const gesture = useRef<Gesture | null>(null);
  const resizeDrag = useRef<{ id: number; startY: number; startHeight: number; scale: number } | null>(null);
  const [size, setSize] = useState({ width: 0, height: 0 });
  const initialTool = noteToolMemory.get(note.id);
  const [tool, setTool] = useState<Tool>(initialTool?.tool ?? "text");
  const [color, setColor] = useState(initialTool?.color ?? 2);
  const [penWidth, setPenWidth] = useState<number>(initialTool?.penWidth ?? 2.5);
  useEffect(() => {
    if (!editor) return;
    noteToolMemory.set(note.id, { tool, color, penWidth });
    if (noteToolMemory.size > 64) noteToolMemory.delete(noteToolMemory.keys().next().value!);
  }, [editor, note.id, tool, color, penWidth]);
  const [preview, setPreview] = useState<PaperStroke | null>(null);
  const [hidden, setHidden] = useState<Set<string>>(new Set());
  const [uploadingImage, setUploadingImage] = useState(false);
  const [dropActive, setDropActive] = useState(false);

  const editing = Boolean(editor);
  const isDisabled = disabled || Boolean(editor?.busy);
  const strokes = note.strokes ?? [];
  const paperWidth = Math.max(1, widthPt ?? size.width);
  const viewScale = size.width > 0 ? size.width / paperWidth : 1;
  let right = 0, bottom = 0;
  for (const stroke of strokes) {
    for (const p of stroke.points) {
      right = Math.max(right, p.x + stroke.width / 2);
      bottom = Math.max(bottom, p.y + stroke.width / 2);
    }
  }
  const inkScale = right > 0 ? Math.min(1, paperWidth / right) : 1;
  const collapsed = !editing && note.displayMode === "collapsed";
  const minimum = collapsed ? 26 : Math.max(note.minimumHeight ?? 112, Math.ceil(bottom * inkScale + 12), 48);

  useLayoutEffect(() => {
    const host = box.current, paper = canvas.current;
    if (!host || !paper) return;
    const measure = () => {
      const width = host.clientWidth, height = paper.offsetHeight;
      setSize(s => (s.width === width && s.height === height ? s : { width, height }));
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(host);
    observer.observe(paper);
    return () => observer.disconnect();
  }, []);

  useEffect(() => {
    if (!editing) return;
    const root = unitRef.current;
    if (!root) return;
    root.scrollIntoView({ block: "nearest", inline: "nearest" });
    const textarea = root.querySelector<HTMLTextAreaElement>("textarea");
    if (textarea && document.activeElement !== textarea) {
      textarea.focus({ preventScroll: true });
    }
  }, [editing, note.id]);

  useEffect(() => {
    if (!editing || !editor) return;
    const onWindowKeyDown = (e: KeyboardEvent) => {
      if (e.key !== "Escape" || e.defaultPrevented || e.isComposing || e.keyCode === 229 || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey) return;
      if (document.querySelector('.ax-confirm-scrim, dialog[open], [aria-modal="true"], [role="menu"], .ax-select-menu, .ar-reader-pop')) return;
      e.preventDefault();
      e.stopPropagation();
      editor.onClose();
    };
    window.addEventListener("keydown", onWindowKeyDown);
    return () => window.removeEventListener("keydown", onWindowKeyDown);
  }, [editing, editor]);

  async function ingestImages(files: File[]) {
    if (!editor || isDisabled || !files.length) return;
    setUploadingImage(true);
    try {
      const newBlocks: PaperNote["blocks"] = [];
      for (const file of files) {
        const dataUrl = await readFileAsDataUrl(file);
        const imagePath = await editor.onSaveImage(dataUrl);
        newBlocks.push({
          id: crypto.randomUUID(),
          kind: "image",
          content: "",
          imagePath,
          drawingStrokes: [],
          createdAt: Date.now(),
        });
      }
      if (newBlocks.length) {
        editor.onUpdate(prev => {
          const kept = prev.blocks.filter((b, idx) => {
            if (b.kind === "image" || b.kind === "drawing") return true;
            return Boolean(b.content.trim()) || idx < prev.blocks.length - 1;
          });
          const merged = [...kept, ...newBlocks];
          const last = merged[merged.length - 1];
          if (!last || last.kind === "image" || last.kind === "drawing") {
            merged.push({
              id: crypto.randomUUID(),
              kind: "markdown",
              content: "",
              drawingStrokes: [],
              createdAt: Date.now(),
            });
          }
          return { ...prev, blocks: merged };
        });
      }
    } catch (error) {
      editor.onError?.(error);
    } finally {
      setUploadingImage(false);
    }
  }

  function handlePaste(event: ClipboardEvent<HTMLElement>) {
    if (!editing || isDisabled) return;
    const files = extractImageFiles(event.clipboardData?.items);
    const fallback = files.length ? files : extractImageFiles(event.clipboardData?.files);
    if (!fallback.length) return;
    event.preventDefault();
    event.stopPropagation();
    void ingestImages(fallback);
  }

  function handleDragOver(event: DragEvent<HTMLElement>) {
    if (!editing || isDisabled) return;
    const hasImage = Array.from(event.dataTransfer?.items ?? []).some(it => it.kind === "file" && it.type.startsWith("image/"));
    if (!hasImage) return;
    event.preventDefault();
    event.stopPropagation();
    event.dataTransfer.dropEffect = "copy";
    setDropActive(true);
  }

  function handleDrop(event: DragEvent<HTMLElement>) {
    if (!editing || isDisabled) return;
    setDropActive(false);
    const files = extractImageFiles(event.dataTransfer?.files);
    if (!files.length) return;
    event.preventDefault();
    event.stopPropagation();
    void ingestImages(files);
  }

  function point(e: PointerEvent<SVGSVGElement>, g: Gesture) {
    const bounds = e.currentTarget.getBoundingClientRect();
    return {
      x: Math.max(0, (e.clientX - bounds.left) / (g.viewScale * g.inkScale)),
      y: Math.max(0, (e.clientY - bounds.top) / (g.viewScale * g.inkScale)),
    };
  }

  function sample(g: Gesture, p: CodablePoint) {
    const previous = g.stroke.points.at(-1) ?? p;
    if (g.tool === "pen") {
      if (!g.stroke.points.length || p.x !== previous.x || p.y !== previous.y) g.stroke.points.push(p);
      setPreview({ ...g.stroke, points: [...g.stroke.points] });
    }
    if (g.tool === "eraser") {
      for (const s of strokes) {
        if (g.removed.has(s.id)) continue;
        const radius = Math.max(4, 7 / (g.inkScale * g.viewScale)) + s.width / 2;
        if (s.points.some((b, i) => near(previous, p, s.points[i ? i - 1 : 0], b, radius))) g.removed.add(s.id);
      }
      g.stroke.points = [p];
      setHidden(new Set(g.removed));
    }
  }

  function startInk(e: PointerEvent<SVGSVGElement>) {
    if (!editing || isDisabled || !e.isPrimary || e.button !== 0 || tool === "text") return;
    e.preventDefault();
    e.currentTarget.setPointerCapture(e.pointerId);
    const g: Gesture = {
      id: e.pointerId,
      tool,
      viewScale,
      inkScale,
      stroke: { id: crypto.randomUUID(), points: [], width: penWidth, colorIndex: color },
      removed: new Set(),
    };
    gesture.current = g;
    sample(g, point(e, g));
  }

  function cancelInk() {
    gesture.current = null;
    setPreview(null);
    setHidden(new Set());
  }

  function finishInk(e: PointerEvent<SVGSVGElement>) {
    const g = gesture.current;
    if (!g || g.id !== e.pointerId) return;
    const p = point(e, g);
    sample(g, p);
    if (g.tool === "pen") editor?.onUpdate(n => ({ ...n, strokes: [...(n.strokes ?? []), g.stroke] }));
    if (g.tool === "eraser" && g.removed.size) {
      editor?.onUpdate(n => ({ ...n, strokes: (n.strokes ?? []).filter(s => !g.removed.has(s.id)) }));
    }
    cancelInk();
  }

  function startResize(e: PointerEvent<HTMLDivElement>) {
    if (!editor || isDisabled || !e.isPrimary || e.button !== 0) return;
    e.preventDefault();
    e.stopPropagation();
    e.currentTarget.setPointerCapture(e.pointerId);
    resizeDrag.current = { id: e.pointerId, startY: e.clientY, startHeight: note.minimumHeight ?? 112, scale: Math.max(0.25, viewScale) };
  }

  function moveResize(e: PointerEvent<HTMLDivElement>) {
    const drag = resizeDrag.current;
    if (!drag || drag.id !== e.pointerId || !editor) return;
    const deltaPt = (e.clientY - drag.startY) / drag.scale;
    const nextHeight = Math.round(Math.max(64, Math.min(960, drag.startHeight + deltaPt)));
    editor.onUpdate(n => (Math.round(n.minimumHeight ?? 112) === nextHeight ? n : { ...n, minimumHeight: nextHeight }));
  }

  function endResize(e: PointerEvent<HTMLDivElement>) {
    if (resizeDrag.current?.id === e.pointerId) resizeDrag.current = null;
  }

  const toolButton = (value: Tool, label: string, icon: ReactNode) => (
    <button
      type="button"
      className="ar-note-tool-btn"
      title={label}
      aria-label={label}
      aria-pressed={tool === value}
      disabled={isDisabled}
      onClick={() => setTool(value)}
    >
      {icon}
    </button>
  );

  const placementOptions: ReadonlyArray<readonly [PaperNote["displayMode"], string, string]> = [
    ["embedded", "嵌入", "Embedded"],
    ["margin", "页边", "Margin"],
    ["collapsed", "折叠", "Collapsed"],
  ];

  const pasteHint = platform === "macos"
    ? t("输入笔记，支持 ⌘V 粘贴或拖入图片…", "Write a note, press ⌘V or drop images…")
    : t("输入笔记，支持 Ctrl+V 粘贴或拖入图片…", "Write a note, press Ctrl+V or drop images…");

  const saveDisabled = isDisabled || editor?.conflict?.id === note.id || !noteHasContent(note);

  return (
    <div
      ref={unitRef}
      className={"ar-note-paper-unit" + (editing ? " is-editing" : "") + (dropActive ? " is-drop-active" : "")}
      data-mode={note.displayMode}
      data-inline-note-editor={editing ? "true" : undefined}
      onPaste={handlePaste}
      onDragOver={handleDragOver}
      onDragLeave={e => { if (!e.currentTarget.contains(e.relatedTarget as Node | null)) setDropActive(false); }}
      onDrop={handleDrop}
      onKeyDown={e => {
        if (!editing || !editor) return;
        if (e.key === "Escape" && !e.nativeEvent.isComposing && e.keyCode !== 229) {
          e.preventDefault();
          e.stopPropagation();
          editor.onClose();
        } else if ((e.metaKey || e.ctrlKey) && e.key === "Enter" && !saveDisabled) {
          e.preventDefault();
          e.stopPropagation();
          editor.onSave();
        }
      }}
    >
      {editing && editor && (
        <div className="ar-note-inline-bar ar-note-toolbar" role="toolbar" aria-label={t("笔记空间工具栏", "Note space toolbar")}>
          <div className="ar-note-bar-group">
            {toolButton("text", t("文字", "Text"), <Type size={14} />)}
            <button
              type="button"
              className="ar-note-tool-btn"
              title={t("插入图片（也支持直接粘贴或拖拽图片）", "Insert image (or paste / drag images)")}
              aria-label={t("插入图片", "Insert image")}
              disabled={isDisabled || uploadingImage}
              onClick={() => fileInput.current?.click()}
            >
              <ImagePlus size={14} />
            </button>
            <input
              ref={fileInput}
              type="file"
              accept="image/png,image/jpeg,image/webp,image/gif"
              multiple
              hidden
              onChange={e => {
                const picked = Array.from(e.currentTarget.files ?? []);
                e.currentTarget.value = "";
                if (picked.length) void ingestImages(picked);
              }}
            />
            {toolButton("pen", t("钢笔", "Pen"), <Pencil size={14} />)}
            {toolButton("eraser", t("橡皮", "Eraser"), <Eraser size={14} />)}
            {tool === "text" && (
              <button
                type="button"
                className="ar-note-tool-btn"
                title={t("新增段落", "Add text block")}
                aria-label={t("新增段落", "Add text block")}
                disabled={isDisabled}
                onClick={() => editor.onUpdate(n => ({
                  ...n,
                  blocks: [...n.blocks, { id: crypto.randomUUID(), kind: "markdown", content: "", drawingStrokes: [], createdAt: Date.now() }],
                }))}
              >
                <Plus size={14} />
              </button>
            )}
          </div>

          {tool === "pen" && (
            <div className="ar-note-bar-group ar-note-pen-options">
              <div className="ar-note-swatches" role="group" aria-label={t("墨水颜色", "Ink color")}>
                {HIGHLIGHT_PALETTE.slice(0, 6).map(sw => (
                  <button
                    key={sw.index}
                    type="button"
                    className="ar-note-swatch"
                    aria-label={t(sw.name, "Color " + (sw.index + 1))}
                    aria-pressed={color === sw.index}
                    disabled={isDisabled}
                    style={{ backgroundColor: sw.cardHeader }}
                    onClick={() => setColor(sw.index)}
                  />
                ))}
              </div>
              <div className="ar-note-widths" role="group" aria-label={t("笔宽", "Pen width")}>
                {PEN_WIDTHS.map(w => (
                  <button
                    key={w}
                    type="button"
                    className="ar-note-width-btn"
                    aria-label={t("笔宽 ", "Stroke width ") + w}
                    aria-pressed={penWidth === w}
                    disabled={isDisabled}
                    onClick={() => setPenWidth(w)}
                  >
                    <span style={{ width: w * 2.2 + 3, height: w * 2.2 + 3 }} />
                  </button>
                ))}
              </div>
            </div>
          )}

          {allowPlacement && (
            <div className="ar-note-segment" role="group" aria-label={t("笔记位置", "Note placement")}>
              {placementOptions.map(([mode, zh, en]) => (
                <button
                  key={mode}
                  type="button"
                  aria-pressed={note.displayMode === mode}
                  disabled={isDisabled}
                  onClick={() => editor.onUpdate(n => ({ ...n, displayMode: mode }))}
                >
                  {t(zh, en)}
                </button>
              ))}
            </div>
          )}

          <div className="ar-note-bar-actions">
            {editor.canDelete && editor.onDelete && (
              <button
                type="button"
                className="ar-note-tool-btn is-danger"
                title={t("删除笔记", "Delete note")}
                aria-label={t("删除笔记", "Delete note")}
                disabled={isDisabled || editor.conflict?.id === note.id}
                onClick={editor.onDelete}
              >
                <Trash2 size={13.5} />
              </button>
            )}
            <button
              type="button"
              className="ar-note-save-btn"
              disabled={saveDisabled}
              onClick={editor.onSave}
            >
              <Check size={13} />
              {t("完成", "Done")}
            </button>
            <button
              type="button"
              className="ar-note-tool-btn"
              title={t("收起", "Close")}
              aria-label={t("收起", "Close")}
              disabled={isDisabled}
              onClick={editor.onClose}
            >
              <X size={14} />
            </button>
          </div>
        </div>
      )}

      <div
        ref={box}
        className="ar-note-paper-space"
        style={{ height: (size.height || minimum) * viewScale }}
        role={!editing && onOpen ? "button" : undefined}
        tabIndex={!editing && onOpen ? 0 : undefined}
        onClick={!editing ? onOpen : undefined}
        onKeyDown={e => {
          if (!editing && onOpen && (e.key === "Enter" || e.key === " ")) {
            e.preventDefault();
            onOpen();
          }
        }}
      >
        <div
          ref={canvas}
          className="ar-note-paper"
          data-mode={note.displayMode}
          data-collapsed={collapsed}
          style={{ width: paperWidth, minHeight: minimum, transform: "scale(" + viewScale + ")" }}
        >
          <small>
            {t("笔记空间", "Note space")} · {note.pageIndex + 1}
            {uploadingImage ? " · " + t("正在插入图片…", "Inserting image…") : ""}
          </small>
          {!collapsed && (
            <div className="ar-note-blocks">
              {note.blocks.map((b, blockIdx) => {
                if (b.kind === "image" || b.kind === "drawing") {
                  return (
                    <div key={b.id} className="ar-note-media-block">
                      <NoteResource block={b} />
                      {editing && editor && (
                        <button
                          type="button"
                          className="ar-note-media-remove"
                          title={t("移除图片", "Remove image")}
                          aria-label={t("移除图片", "Remove image")}
                          disabled={isDisabled}
                          onClick={() => editor.onUpdate(n => {
                            const next = n.blocks.filter(x => x.id !== b.id);
                            return {
                              ...n,
                              blocks: next.length ? next : [{ id: crypto.randomUUID(), kind: "markdown", content: "", drawingStrokes: [], createdAt: Date.now() }],
                            };
                          })}
                        >
                          <X size={12} />
                        </button>
                      )}
                      {b.imagePath && b.content && <p>{b.content}</p>}
                    </div>
                  );
                }
                if (editing && editor && tool === "text") {
                  return (
                    <textarea
                      key={b.id}
                      value={b.content}
                      disabled={isDisabled}
                      aria-label={t("笔记正文", "Note text")}
                      placeholder={blockIdx === 0 && !note.blocks.some(x => x.kind === "image") ? pasteHint : t("继续输入…", "Continue writing…")}
                      rows={Math.max(2, Math.min(20, b.content.split("\n").length))}
                      onPaste={handlePaste}
                      onKeyDown={e => {
                        if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === "a") {
                          e.stopPropagation();
                          e.currentTarget.select();
                          e.preventDefault();
                        }
                      }}
                      onChange={e => {
                        const content = e.target.value;
                        editor.onUpdate(n => ({ ...n, blocks: n.blocks.map(x => (x.id === b.id ? { ...x, content } : x)) }));
                      }}
                    />
                  );
                }
                if (b.kind === "markdown" || b.kind === "latex") {
                  return (
                    <ReaderArticle
                      key={b.id}
                      source={b.kind === "latex" ? "$$" + b.content + "$$" : b.content}
                      markdown
                      fontSize={13}
                      lineHeight={1.4}
                      index={0}
                      onNavigate={() => {}}
                    />
                  );
                }
                return <p key={b.id}>{b.content}</p>;
              })}
            </div>
          )}
          {!collapsed && (
            <svg
              className="ar-note-paper-ink"
              style={{ pointerEvents: editing && tool !== "text" ? "auto" : "none" }}
              onPointerDown={startInk}
              onPointerMove={e => {
                const g = gesture.current;
                if (g && g.id === e.pointerId) sample(g, point(e, g));
              }}
              onPointerUp={finishInk}
              onPointerCancel={cancelInk}
              onLostPointerCapture={cancelInk}
              aria-label={t("纸面笔迹", "Paper strokes")}
            >
              <g transform={"scale(" + inkScale + ")"}>
                {strokes.filter(s => !hidden.has(s.id)).map(s => <Ink key={s.id} stroke={s} />)}
                {preview && <Ink stroke={preview} />}
              </g>
            </svg>
          )}
        </div>
      </div>

      {editing && editor?.conflict?.id === note.id && (
        <div className="ar-note-conflict" role="status">
          <p>
            {editor.conflict.latest
              ? t("另一个窗口已修改笔记；此处保留了你的编辑。", "The note changed in another window. Your edits are preserved here.")
              : t("原笔记已在另一处删除；此处保留了你的编辑。", "The original note was deleted. Your edits are preserved here.")}
          </p>
          {editor.conflict.latest && (
            <button type="button" onClick={() => editor.onResolveConflict?.("loadLatest")}>
              {t("载入最新版本", "Load latest revision")}
            </button>
          )}
          <button type="button" onClick={() => editor.onResolveConflict?.("saveAsNew")}>
            {t("另存为新笔记", "Save as new note")}
          </button>
        </div>
      )}

      {editing && (
        <div
          className="ar-note-resize-grip"
          title={t("拖拽调整笔记空间高度", "Drag to resize note space height")}
          onPointerDown={startResize}
          onPointerMove={moveResize}
          onPointerUp={endResize}
          onPointerCancel={endResize}
        >
          <span aria-hidden="true" />
        </div>
      )}
    </div>
  );
}

export function NoteMargin({
  notes,
  widthPt,
  source,
  activeNoteId,
  editor,
  onOpen,
}: {
  notes: PaperNote[];
  widthPt: number;
  source: { readonly current: HTMLDivElement | null };
  activeNoteId?: string | null;
  editor?: InlineNoteEditorProps;
  onOpen: (note: PaperNote) => void;
}) {
  const margin = useRef<HTMLDivElement>(null);
  const [layout, setLayout] = useState<{ height: number; tops: number[] }>({ height: 0, tops: [] });
  useLayoutEffect(() => {
    const column = margin.current, body = source.current;
    if (!column || !body) return;
    const children = Array.from(column.children) as HTMLElement[];
    const measure = () => {
      const origin = body.getBoundingClientRect().top;
      const heights = children.map(c => c.getBoundingClientRect().height);
      const anchors = new Map(
        Array.from(body.querySelectorAll<HTMLElement>("[data-margin-anchor]")).map(e => [e.dataset.marginAnchor, e.getBoundingClientRect().top - origin]),
      );
      const scale = column.clientWidth / Math.max(1, widthPt), gap = 6 * scale;
      let remaining = heights.reduce((total, h) => total + h + gap, -gap), next = 0;
      const height = Math.max(body.offsetHeight, remaining);
      const tops = notes.map((n, i) => {
        const y = Math.max(next, Math.min(anchors.get(n.id) ?? 0, height - remaining));
        next = y + heights[i] + gap;
        remaining -= heights[i] + gap;
        return y;
      });
      setLayout(prev =>
        prev.height === height && prev.tops.length === tops.length && tops.every((y, i) => Math.abs(y - prev.tops[i]) < 0.1)
          ? prev
          : { height, tops },
      );
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(body);
    children.forEach(el => observer.observe(el));
    return () => observer.disconnect();
  }, [source, widthPt, notes]);
  return (
    <div ref={margin} className="ar-margin-paper-column" style={{ minHeight: layout.height }}>
      {notes.map((note, i) => (
        <div key={note.id} style={{ top: layout.tops[i] ?? 0 }}>
          <NotePaper
            note={note}
            widthPt={widthPt}
            editor={activeNoteId === note.id ? editor : undefined}
            onOpen={() => onOpen(note)}
          />
        </div>
      ))}
    </div>
  );
}
