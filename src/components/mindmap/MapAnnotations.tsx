import { useEffect, useMemo, useRef, useState } from "react";
import type { ReactNode } from "react";
import { ArrowLeftRight, Braces, GitMerge, Plus, Search, SquareDashed, Trash2, X } from "lucide-react";
import type { Boundary, Relationship, Sheet, Summary } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { useDialogImeGuard } from "../common/useDialogImeGuard";
import { confirmAction } from "../../api/confirmAction";
import { AxSelect, type AxSelectOption } from "../common/AxSelect";
import { entries, fixedBoundaryRect } from "./workbookEditing";
import "./MapAnnotations.css";

type Group = "boundaries" | "summaries" | "relationships";
type Rel = Relationship & { lineShape?: string | null };
interface Props {
  sheet: Sheet;
  selectedIds: string[];
  initialGroup?: Group;
  initialItemId?: string | null;
  onEdit(mutate: (sheet: Sheet) => void): void;
  onClose(): void;
}
type Choice = readonly [string, string, string];

const patterns: Choice[] = [["solid","实线","Solid"],["dashed","虚线","Dashed"],["dotted","点线","Dotted"]];
const arrows: Choice[] = [["none","无","None"],["arrow","箭头","Arrow"],["dot","圆点","Dot"],["diamond","菱形","Diamond"]];
const shapes: Choice[] = [["rounded","圆角","Rounded"],["rectangle","矩形","Rectangle"],["wave","波浪","Wave"],["scallop","扇贝","Scallop"],["tension","张力","Tension"]];
const rectKey = "aexus.margin.frameRect";
const rectangleFields = [["x","横坐标","X"],["y","纵坐标","Y"],["width","矩形宽度","Frame width"],["height","矩形高度","Frame height"]] as const;
const braces: Choice[] = [["curly","花括号","Curly"],["square","方括号","Square"],["round","圆括号","Round"],["angled","折角括号","Angled"]];

function Field({label, children}: {label: string; children: ReactNode}) {
  return <label className="ma-field"><span>{label}</span>{children}</label>;
}

function Options({label, value, onChange, choices}: {label: string; value: string; onChange(value: string): void; choices: Choice[]}) {
  const t = useText();
  const options: AxSelectOption[] = [];
  if (!choices.some(([key]) => key === value)) options.push({ value, label: value });
  for (const [key, zh, en] of choices) options.push({ value: key, label: t(zh, en) });
  return <AxSelect size="sm" aria-label={label} value={value} options={options} onChange={onChange} />;
}

function colorParts(css: string): [string, number] {
  const hex = /^#([a-f\d]{6})([a-f\d]{2})?$/i.exec(css);
  if (hex) return ["#" + hex[1], hex[2] ? parseInt(hex[2], 16) / 255 : 1];
  const rgba = /^rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)(?:\s*,\s*([\d.]+))?\s*\)$/i.exec(css);
  if (rgba) return ["#" + rgba.slice(1,4).map(n => Number(n).toString(16).padStart(2, "0")).join(""), Number(rgba[4] ?? 1)];
  return ["#609ceb", 1];
}

const annotationSwatches = ["#609CEB", "#E06C75", "#E5A00D", "#4CAF50", "#9C6ADE", "#2EA3B7", "#F08C42", "#6E7681"] as const;

function normalizeHex(raw: string): string | null {
  const cleaned = raw.trim().replace(/^#/, "");
  if (/^[0-9a-f]{6}$/i.test(cleaned)) return "#" + cleaned.toLowerCase();
  if (/^[0-9a-f]{3}$/i.test(cleaned)) return "#" + cleaned.split("").map(c => c + c).join("").toLowerCase();
  return null;
}

function ColorField({label, color, change, alpha = false}: {label: string; color: string; change(value:string): void; alpha?: boolean}) {
  const [hex, opacity] = colorParts(color);
  const [draft, setDraft] = useState(hex.toUpperCase());
  const t = useText();
  useEffect(() => { setDraft(hex.toUpperCase()); }, [hex]);
  const withOpacity = (v: string, a: number) => alpha ? v + Math.round(a * 255).toString(16).padStart(2, "0") : v;
  const commitHex = (raw: string) => {
    const parsed = normalizeHex(raw);
    if (parsed) {
      setDraft(parsed.toUpperCase());
      change(withOpacity(parsed, opacity));
    } else {
      setDraft(hex.toUpperCase());
    }
  };
  return <>
    <div className="ma-field ma-color-field">
      <span>{label}</span>
      <div className="ma-color-picker">
        <div className="ma-color-swatches" role="group" aria-label={label}>
          {annotationSwatches.map(swatch => (
            <button key={swatch} type="button" className="ma-color-dot" title={swatch} aria-label={swatch}
              aria-pressed={hex.toUpperCase() === swatch} style={{ background: swatch }}
              onClick={() => { setDraft(swatch); change(withOpacity(swatch.toLowerCase(), opacity)); }}/>
          ))}
        </div>
        <div className="ma-color-hex">
          <span className="ma-color-chip" style={{ background: hex }} aria-hidden="true"/>
          <input type="text" aria-label={label} value={draft} maxLength={7}
            onChange={e => {
              const next = e.currentTarget.value;
              setDraft(next);
              const parsed = normalizeHex(next);
              if (parsed) change(withOpacity(parsed, opacity));
            }}
            onBlur={e => commitHex(e.currentTarget.value)}
            onKeyDown={e => { if (!e.nativeEvent.isComposing && e.nativeEvent.keyCode !== 229 && e.key === "Enter") { e.preventDefault(); commitHex(e.currentTarget.value); } }}/>
        </div>
      </div>
    </div>
    {alpha && <Field label={t("填充不透明度","Fill opacity")}><span className="ma-range">
      <input type="range" min="0" max="100" value={Math.round(opacity * 100)} onChange={e => change(withOpacity(hex, Number(e.target.value)/100))}/>
      {Math.round(opacity * 100)}%
    </span></Field>}
  </>;
}

interface FormProps extends Props { group: Group; itemId: string | null; onSaved(id: string | null): void; onDirtyChange(dirty: boolean): void }
function AnnotationForm({sheet, group, itemId, selectedIds, onEdit, onSaved, onDirtyChange}: FormProps) {
  const t = useText();
  const nodes = useMemo(() => entries(sheet), [sheet]);
  const boundary = group === "boundaries" ? sheet.boundaries.find(item => item.id === itemId) : undefined;
  const summary = group === "summaries" ? sheet.summaries.find(item => item.id === itemId) : undefined;
  const relationship: Rel | undefined = group === "relationships" ? sheet.relationships.find(item => item.id === itemId) : undefined;
  const item = boundary ?? summary ?? relationship;
  const isRel = group === "relationships";
  const isBoundary = group === "boundaries";
  const groupName = isRel ? t("联系","Relationship") : isBoundary ? t("外框","Boundary") : t("概要","Summary");
  const members = boundary?.topics ?? summary?.topics ?? selectedIds.filter(id => nodes.some(n => n.topic.id === id));
  const savedRect = boundary ? fixedBoundaryRect(boundary) : undefined;
  const rect = savedRect ?? {x:100,y:100,width:420,height:260};
  const initial = useRef({
    title: item?.title ?? groupName,
    topics: members,
    fixed: !!savedRect || (isBoundary && !itemId && !members.length),
    rectangle: {x:String(rect.x),y:String(rect.y),width:String(rect.width),height:String(rect.height)},
    source: relationship?.source ?? selectedIds[0] ?? nodes[0]?.topic.id ?? "",
    target: relationship?.target ?? selectedIds[1] ?? nodes.find(n => n.topic.id !== (selectedIds[0] ?? nodes[0]?.topic.id))?.topic.id ?? "",
    pattern: boundary?.lineStyle ?? relationship?.lineStyle ?? "dashed",
    width: boundary?.borderWidth ?? relationship?.lineWidth ?? (isBoundary ? 1.4 : 1.6),
    color: boundary?.borderColor ?? relationship?.lineColor ?? summary?.lineColor ?? (isRel ? "#E06C75" : "#609CEB"),
    fill: boundary?.fillColor ?? "#609ceb14",
    shape: isBoundary ? boundary?.shape ?? "rounded" : summary?.braceShape ?? "curly",
    lineShape: relationship?.lineShape === "curved" ? "curve" : relationship?.lineShape ?? "curve",
    start: relationship?.startArrow ?? "none", end: relationship?.endArrow ?? "arrow"
  });
  const [form, setForm] = useState(initial.current);
  const [query, setQuery] = useState("");
  const [resetControls, setResetControls] = useState(false);
  const hasUnsaved = form !== initial.current || resetControls;
  useEffect(() => { onDirtyChange(hasUnsaved); return () => onDirtyChange(false); }, [hasUnsaved, onDirtyChange]);
  function set<K extends keyof typeof form>(key: K, val: typeof form[K]) {
    setForm(old => ({...old, [key]: val}));
  }
  function dirty(key: keyof typeof form) { return itemId === null || form[key] !== initial.current[key]; }
  const known = new Set(nodes.map(n => n.topic.id));
  const box = {x:Number(form.rectangle.x),y:Number(form.rectangle.y),width:Number(form.rectangle.width),height:Number(form.rectangle.height)};
  const validBox = rectangleFields.every(([key]) => !!form.rectangle[key].trim() && Number.isFinite(box[key])) && box.width > 0 && box.height > 0;
  const hasMember = form.topics.some(id => known.has(id));
  const valid = (!itemId || !!item) && (isRel ? known.has(form.source) && known.has(form.target) && form.source !== form.target
    : isBoundary && form.fixed ? validBox : hasMember);
  function save() {
    if (!valid) return;
    const id = itemId ?? crypto.randomUUID();
    onEdit(draft => {
      if (isRel) {
        let rel: Rel | undefined = draft.relationships.find(x => x.id === id);
        if (!rel) {
          if (itemId) return;
          rel = {id, title: form.title, source: form.source, target: form.target};
          draft.relationships.push(rel);
        }
        if (dirty("source")) rel.source = form.source;
        if (dirty("target")) rel.target = form.target;
        if (dirty("pattern")) rel.lineStyle = form.pattern;
        if (dirty("lineShape")) rel.lineShape = form.lineShape;
        if (dirty("width")) rel.lineWidth = form.width;
        if (dirty("color")) rel.lineColor = form.color;
        if (dirty("start")) rel.startArrow = form.start;
        if (dirty("end")) rel.endArrow = form.end;
        if (resetControls || dirty("source") || dirty("target")) { rel.control1 = null; rel.control2 = null; }
        if (dirty("title")) rel.title = form.title;
      } else if (isBoundary) {
        let b: Boundary | undefined = draft.boundaries.find(x => x.id === id);
        if (!b) {
          if (itemId) return;
          b = {id, title: form.title, topics: form.topics.slice()};
          draft.boundaries.push(b);
        }
        if (dirty("title")) b.title = form.title;
        if (dirty("topics")) b.topics = form.topics.slice();
        if (dirty("shape")) b.shape = form.shape;
        if (dirty("pattern")) b.lineStyle = form.pattern;
        if (dirty("width")) b.borderWidth = form.width;
        if (dirty("color")) b.borderColor = form.color;
        if (dirty("fill")) b.fillColor = form.fill;
        if (form.fixed && (dirty("fixed") || dirty("rectangle"))) Object.assign(b,{[rectKey]:box});
        else if (!form.fixed && dirty("fixed")) Reflect.deleteProperty(b,rectKey);
      } else {
        let s: Summary | undefined = draft.summaries.find(x => x.id === id);
        if (!s) {
          if (itemId) return;
          s = {id, title: form.title, topics: form.topics.slice()};
          draft.summaries.push(s);
        }
        if (dirty("title")) s.title = form.title;
        if (dirty("topics")) s.topics = form.topics.slice();
        if (dirty("shape")) s.braceShape = form.shape;
        if (dirty("color")) s.lineColor = form.color;
      }
    });
    onSaved(id);
  }

  const topicOptions = (other: string): AxSelectOption[] => nodes.map(({topic,depth}) => ({
    value: topic.id,
    label: "　".repeat(Math.min(5,depth)) + (topic.title || t("无标题主题","Untitled topic")),
    disabled: topic.id === other,
  }));
  return <form className="ma-form" onSubmit={e => { e.preventDefault(); save(); }}>
    <div className="ma-body">
      <Field label={t("标题","Title")}><input type="text" value={form.title} onChange={e => set("title", e.target.value)}/></Field>
      {isRel ? <>
        <Field label={t("起点","From")}><AxSelect size="sm" aria-label={t("起点","From")} value={form.source} options={topicOptions(form.target)} onChange={v => set("source", v)}/></Field>
        <Field label={t("终点","To")}><AxSelect size="sm" aria-label={t("终点","To")} value={form.target} options={topicOptions(form.source)} onChange={v => set("target", v)}/></Field>
        <button type="button" className="ma-swap" disabled={!known.has(form.source) || !known.has(form.target)} onClick={() =>
          setForm(old => ({...old, source: old.target, target: old.source}))}><ArrowLeftRight size={13}/>{t("交换起点和终点","Reverse direction")}</button>
        {nodes.length < 2 && <p>{t("联系需要两个不同的主题。","A relationship needs two different topics.")}</p>}
        <Field label={t("线形","Shape")}><Options label={t("线形","Shape")} value={form.lineShape} onChange={v => set("lineShape",v)} choices={[["curve","曲线","Curve"],["straight","直线","Straight"]]}/></Field>
      </> : <div className="ma-members" role="group" aria-label={t("包含主题","Included topics")}>
        <div className="ma-members-head"><span>{t("包含主题","Included topics")}</span><small>{form.topics.length}</small></div>
        <label className="ma-search"><Search size={13}/><input aria-label={t("查找主题","Find topic")} value={query} onChange={e => setQuery(e.target.value)} placeholder={t("查找主题","Find topic")}/></label>
        <div className="ma-tree">{nodes.filter(({topic}) => topic.title.toLowerCase().includes(query.trim().toLowerCase())).map(({topic,depth}) =>
          <label key={topic.id} style={{paddingInlineStart:Math.min(6,depth)*10+3}}>
            <input type="checkbox" checked={form.topics.includes(topic.id)} onChange={e => set("topics",
              e.target.checked ? [...form.topics, topic.id] : form.topics.filter(id => id !== topic.id))}/>
            <span>{topic.title || t("无标题主题","Untitled topic")}</span>
          </label>)}</div>
      </div>}
      {isBoundary && <>
        <Field label={t("固定位置和尺寸","Fixed position and size")}><input type="checkbox" checked={form.fixed} onChange={e=>set("fixed",e.target.checked)}/></Field>
        {form.fixed && rectangleFields.map(([key,zh,en])=><Field key={key} label={t(zh,en)}>
          <input type="number" step="any" required value={form.rectangle[key]}
            onChange={e=>set("rectangle",{...form.rectangle,[key]:e.target.value})}/>
        </Field>)}
        {form.fixed && !validBox && <p role="alert">{t("请输入有效坐标，矩形宽度和高度必须大于零。","Enter finite coordinates and positive frame dimensions.")}</p>}
      </>}
      {!isRel && <Field label={isBoundary ? t("形状","Shape") : t("括号","Brace")}><Options label={isBoundary ? t("形状","Shape") : t("括号","Brace")} value={form.shape}
        onChange={v => set("shape",v)} choices={isBoundary ? shapes : braces}/></Field>}
      {(isRel || isBoundary) && <>
        <Field label={t("线型","Pattern")}><Options label={t("线型","Pattern")} value={form.pattern} onChange={v => set("pattern",v)} choices={patterns}/></Field>
        <Field label={t("线宽","Width")}><input type="number" min="0.25" max="32" step="any" required value={form.width}
          onChange={e => set("width",e.target.valueAsNumber || 0)}/></Field>
      </>}
      <ColorField label={isBoundary ? t("边框颜色","Border color") : t("线条颜色","Line color")} color={form.color} change={v => set("color",v)}/>
      {isBoundary && <ColorField alpha label={t("填充","Fill")} color={form.fill} change={v => set("fill",v)}/>}
      {isRel && <>
        <Field label={t("起点箭头","Start arrow")}><Options label={t("起点箭头","Start arrow")} value={form.start} onChange={v => set("start",v)} choices={arrows}/></Field>
        <Field label={t("终点箭头","End arrow")}><Options label={t("终点箭头","End arrow")} value={form.end} onChange={v => set("end",v)} choices={arrows}/></Field>
        {(relationship?.control1 || relationship?.control2) && <label className="ma-reset"><input type="checkbox" checked={resetControls} onChange={e => setResetControls(e.target.checked)}/>{t("重置控制点","Reset control points")}</label>}
      </>}
    </div>
    <footer>
      {itemId && <button type="button" className="ma-delete" onClick={() => {
        onEdit(draft => { const list = draft[group]; const ix = list.findIndex(x => x.id === itemId); if (ix >= 0) list.splice(ix,1); });
        onSaved(null);
      }}><Trash2 size={13}/>{t("删除","Delete")}</button>}
      <button type="submit" className="ma-save" disabled={!valid || (!!itemId && form === initial.current && !resetControls)}>
        {itemId ? t("保存","Save") : t("创建","Create")}
      </button>
    </footer>
  </form>;
}

export function MapAnnotations(props: Props) {
  const t = useText();
  const dialog = useRef<HTMLDialogElement>(null);
  const backdropDownRef = useRef(false);
  const [formDirty, setFormDirty] = useState(false);
  const formDirtyRef = useRef(false);
  formDirtyRef.current = formDirty;
  const confirmDiscard = async (): Promise<boolean> => {
    if (!formDirtyRef.current) return true;
    return await confirmAction({
      title: t("放弃未保存的批注修改？", "Discard unsaved annotation changes?"),
      message: t("当前批注表单中有尚未保存的更改，继续将丢失这些修改。", "Your annotation form has unsaved edits that will be lost."),
      okLabel: t("放弃修改", "Discard"),
      cancelLabel: t("继续编辑", "Keep Editing"),
      kind: "warning",
    });
  };
  const guardedClose = () => {
    void confirmDiscard().then(ok => { if (ok) props.onClose(); });
  };
  const guardedSwitch = (apply: () => void) => {
    void confirmDiscard().then(ok => { if (ok) { setFormDirty(false); apply(); } });
  };
  const { onCompositionStart, onCompositionEnd, isImeActive, onCancel } = useDialogImeGuard(guardedClose);
  const [group, setGroup] = useState<Group>(props.initialGroup ?? "boundaries");
  const [itemId, setItemId] = useState<string | null>(props.initialItemId ?? null);
  const [revision, setRevision] = useState(0);
  useEffect(() => { setGroup(props.initialGroup ?? "boundaries"); setItemId(props.initialItemId ?? null); }, [props.initialGroup, props.initialItemId]);
  const groupLabels = { boundaries:t("外框","Boundaries"), summaries:t("概要","Summaries"), relationships:t("联系","Relationships") };
  useEffect(() => {
    const element = dialog.current;
    element?.showModal();
    return () => { if (element?.open) element.close(); };
  }, []);
  return <dialog ref={dialog} role="dialog" className="ma-dialog" data-map-annotation={group} data-workbook-editing={formDirty ? "true" : undefined} aria-label={t("外框、概要与联系","Boundaries, summaries and relationships")}
    onCompositionStartCapture={onCompositionStart}
    onCompositionEndCapture={onCompositionEnd}
    onKeyDownCapture={e => { if (e.key === "Escape" && isImeActive(e)) { e.preventDefault(); e.stopPropagation(); } }}
    onCancel={onCancel}
    onPointerDown={e => {
      if (e.target === dialog.current) {
        const box = e.currentTarget.getBoundingClientRect();
        backdropDownRef.current = e.clientX < box.left || e.clientX > box.right || e.clientY < box.top || e.clientY > box.bottom;
      } else {
        backdropDownRef.current = false;
      }
    }}
    onClick={e => {
      const startedOnBackdrop = backdropDownRef.current;
      backdropDownRef.current = false;
      if (startedOnBackdrop && e.target === dialog.current) {
        const box = e.currentTarget.getBoundingClientRect();
        if (e.clientX < box.left || e.clientX > box.right || e.clientY < box.top || e.clientY > box.bottom) guardedClose();
      }
    }}>
    <header><h2>{t("外框、概要与联系","Boundaries, summaries and relationships")}</h2>
      <button type="button" aria-label={t("关闭","Close")} onClick={guardedClose}><X size={16}/></button></header>
    <nav aria-label={t("标注类型","Annotation type")}>{(["boundaries","summaries","relationships"] as const).map(kind => {
      const Icon = kind === "boundaries" ? SquareDashed : kind === "summaries" ? Braces : GitMerge;
      return <button type="button" key={kind} aria-pressed={group === kind} onClick={() => { if (kind !== group) guardedSwitch(() => { setGroup(kind); setItemId(null); }); }}>
        <Icon size={14}/>{groupLabels[kind]}</button>;
    })}</nav>
    <div className="ma-layout">
      <aside>
        <button type="button" className="ma-new" aria-pressed={!itemId} onClick={() => guardedSwitch(() => { setItemId(null); setRevision(n => n+1); })}><Plus size={13}/>{t("新建","New")}</button>
        {props.sheet[group].length === 0 ? (
          <p className="ma-aside-empty">{group === "boundaries" ? t("暂无外框","No boundaries yet") : group === "summaries" ? t("暂无概要","No summaries yet") : t("暂无联系","No relationships yet")}</p>
        ) : props.sheet[group].map(item => <button type="button" key={item.id} aria-pressed={itemId === item.id} title={item.title}
          onClick={() => { if (item.id !== itemId) guardedSwitch(() => setItemId(item.id)); }}>{item.title || t("无标题","Untitled")}</button>)}
      </aside>
      <AnnotationForm key={[props.sheet.id,group,itemId,revision].join(":")} {...props} itemId={itemId} group={group}
        onDirtyChange={setFormDirty}
        onSaved={id => { setFormDirty(false); setItemId(id); setRevision(n => n+1); }}/>
    </div>
  </dialog>;
}
