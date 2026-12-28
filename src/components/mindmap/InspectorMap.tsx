import { useInspectorText } from "./InspectorStrings";
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { setAdaptiveDarkCanvas, useAdaptiveDarkCanvas } from "./MapCanvasPreferences";
import { useText } from "../../store/i18n";
import { isDarkTheme, isThemePreset } from "../../types/themePresets";
import { api, type SkeletonPreview } from "../../api/tauri";
import { useAexusStore } from "../../store/useAexusStore";
import { Maximize2, Moon, RotateCcw, Search, X } from "lucide-react";
import type { Sheet, SkeletonDescriptor, SkeletonKey, Topic } from "../../types/aexus";
import type { MindMapColorTheme, MindMapThemeCategory } from "../../types/reviewSync";
import { skeletonEnglish } from "../../types/mapSkeletons";
import { ColorRow, Menu, Row, Section, TextField, Toggle } from "./InspectorControls";
import { PaletteThumbnail, SelectedCheckBadge, StructureThumbnail } from "./InspectorThumbnails";
import { entries } from "./workbookEditing";

export type NativeTheme = MindMapColorTheme;

type ThemeCategoryFilter = "all" | MindMapThemeCategory;

const THEME_CATEGORIES: readonly { id: ThemeCategoryFilter; zh: string; en: string }[] = [
  { id: "all", zh: "全部", en: "All" },
  { id: "classic", zh: "经典", en: "Classic" },
  { id: "academic", zh: "学术", en: "Academic" },
  { id: "nature", zh: "自然", en: "Nature" },
  { id: "vibrant", zh: "活力", en: "Vibrant" },
  { id: "dark", zh: "暗夜", en: "Dark" },
];

export function isDarkPalette(theme: NativeTheme): boolean {
  if (typeof theme.isDark === "boolean") return theme.isDark;
  const paper = previewRGB(theme.lightCanvasBg);
  if (!paper) return false;
  const rgb = Number.parseInt(paper.slice(1), 16);
  const lum = ((rgb >> 16) * 0.2126 + ((rgb >> 8) & 255) * 0.7152 + (rgb & 255) * 0.0722) / 255;
  return lum < 0.4;
}

export function themeCategoryOf(theme: NativeTheme): MindMapThemeCategory {
  if (theme.category) return theme.category;
  return isDarkPalette(theme) ? "dark" : "classic";
}

export function identifiedThemeFor(themes: NativeTheme[], name: string): NativeTheme | undefined {
  const key = name.trim().toLowerCase();
  if (!key) return undefined;
  return themes.find(item =>
    [item.id, item.nameEn, item.nameZh].some(v => v.trim().toLowerCase() === key),
  );
}

export function themeFor(themes: NativeTheme[], name: string): NativeTheme | undefined {
  return identifiedThemeFor(themes, name) ?? themes[0];
}

export function useNativeThemeCatalog() {
  const [attempt, setAttempt] = useState(0);
  const [catalog, setCatalog] = useState<{themes:NativeTheme[]; loading:boolean; error:string}>({themes:[],loading:true,error:""});
  useEffect(() => {
    let active = true;
    setCatalog(previous => ({...previous,loading:true,error:""}));
    api.getLiveCodeTemplates().then(({themes}) => {
      if (!active) return;
      const list = themes ?? [];
      const current = list.filter(item => !item.isLegacy);
      setCatalog({ themes: current.length ? current : list, loading: false, error: "" });
    }).catch(reason => {
      if (active) setCatalog(previous=>({...previous,loading:false,error:String(reason)}));
    });
    return () => { active=false; };
  },[attempt]);
  return {...catalog,retry:()=>setAttempt(n=>n+1)};
}

let cachedSkeletonPreviewsPromise: Promise<Map<string, SkeletonPreview>> | null = null;
function loadSkeletonPreviews(): Promise<Map<string, SkeletonPreview>> {
  if (!cachedSkeletonPreviewsPromise) {
    cachedSkeletonPreviewsPromise = api.getSkeletonPreviews()
      .then(list => new Map(list.map(item => [item.key, item])))
      .catch(() => new Map<string, SkeletonPreview>());
  }
  return cachedSkeletonPreviewsPromise;
}

function useSkeletonPreviews() {
  const [previews, setPreviews] = useState<Map<string, SkeletonPreview>>(() => new Map());
  useEffect(() => {
    let active = true;
    void loadSkeletonPreviews().then(map => {
      if (active && map.size > 0) setPreviews(map);
    });
    return () => { active = false; };
  }, []);
  return previews;
}

export const fontChoices = [
  "PingFang SC", "SF Pro Text", "Helvetica Neue", "Avenir Next", "Hiragino Sans",
  "Georgia", "Menlo", "Times New Roman", "Arial", "Microsoft YaHei", "Courier New",
];
const fonts = [["","系统默认"], ...fontChoices.map(name => [name,name])] as [string,string][];

function previewRGB(color: string | null | undefined): string | null {
  const hex = color?.trim().replace(/^#/, "") ?? "";
  if (/^[a-f\d]{3,4}$/i.test(hex)) return "#" + [...hex.slice(0,3)].map(c => c+c).join("");
  return /^(?:[a-f\d]{6}|[a-f\d]{8})$/i.test(hex) ? "#" + hex.slice(0,6) : null;
}

function canvasDefault(paper: string, adaptive: boolean): string {
  const rgb = Number.parseInt(paper.slice(1),16);
  const brightness = ((rgb >> 16) * .2126 + ((rgb >> 8) & 255) * .7152 + (rgb & 255) * .0722) / 255;
  return adaptive && brightness >= .4 ? "#1A1C21" : paper;
}

export function MapSettings({sheet,update,catalog,themesOnly=false,onFitMap}:{
  themesOnly?:boolean;
  sheet:Sheet; update:(patch:Partial<Sheet>)=>void; catalog:ReturnType<typeof useNativeThemeCatalog>;
  onFitMap?: () => void;
}) {
  const t = useText();
  const preset = useAexusStore(state=>state.theme);
  const identified = identifiedThemeFor(catalog.themes, sheet.theme);
  const fallbackTheme = identified ?? catalog.themes[0];
  const [leadingThemeId, setLeadingThemeId] = useState<string | null>(identified?.id ?? null);
  const [themeQuery, setThemeQuery] = useState("");
  const [themeCategory, setThemeCategory] = useState<ThemeCategoryFilter>("all");
  useEffect(() => {
    if (identified?.id && !leadingThemeId) setLeadingThemeId(identified.id);
  }, [identified?.id, leadingThemeId]);
  const orderedThemes = useMemo(() => {
    if (!leadingThemeId) return catalog.themes;
    const hit = catalog.themes.find(item => item.id === leadingThemeId);
    if (!hit) return catalog.themes;
    return [hit, ...catalog.themes.filter(item => item.id !== leadingThemeId)];
  }, [catalog.themes, leadingThemeId]);
  const filteredThemes = useMemo(() => {
    const q = themeQuery.trim().toLowerCase();
    return orderedThemes.filter(item => {
      const cat = themeCategoryOf(item);
      if (themeCategory !== "all" && cat !== themeCategory) return false;
      if (!q) return true;
      return `${item.id} ${item.nameZh} ${item.nameEn} ${cat}`.toLowerCase().includes(q);
    });
  }, [orderedThemes, themeCategory, themeQuery]);

  const adaptive = useAdaptiveDarkCanvas();
  const grid = useRef<HTMLDivElement>(null);
  const [override,setOverride] = useState<string | null>(null);
  useLayoutEffect(() => {
    const workspace = grid.current?.closest<HTMLElement>(".mm-workspace");
    if (!workspace) return;
    const read = () => setOverride(workspace.dataset.theme ?? null);
    read();
    const observer = new MutationObserver(read);
    observer.observe(workspace,{attributes:true,attributeFilter:["data-theme"]});
    return () => observer.disconnect();
  },[]);
  const appearance = isThemePreset(override) ? override : preset;
  const dark = isDarkTheme(appearance);
  const background = sheet.options.background;
  const canvas = canvasDefault(previewRGB(fallbackTheme?.lightCanvasBg) ?? "#FFFFFF", dark && adaptive && background == null);

  const allEntries = useMemo(() => entries(sheet), [sheet]);
  const topicCount = allEntries.length;
  const branchOverrideCount = useMemo(
    () => allEntries.filter(({ topic }) => topic.id !== sheet.root.id && topic.skeleton != null).length,
    [allEntries, sheet.root.id],
  );
  const [confirmResetBranches, setConfirmResetBranches] = useState(false);

  function changeAdaptive(value: boolean) {
    try { setAdaptiveDarkCanvas(value); }
    catch (error) { useAexusStore.getState().showToast(t("画布偏好保存失败","Could not save the canvas preference") + " · " + String(error)); }
  }
  const changeOptions = (patch: Partial<Sheet["options"]>) => update({options:{...sheet.options,...patch}});
  function applyTheme(id: string) {
    if (sheet.theme !== id || sheet.options.background != null) {
      update({theme:id, options:{...sheet.options, background:null}});
    }
  }
  function clearBranchOverrides() {
    const copy = structuredClone(sheet);
    for (const { topic } of entries(copy)) {
      if (topic.id !== copy.root.id) topic.skeleton = null;
    }
    update({ root: copy.root, floating: copy.floating });
    setConfirmResetBranches(false);
  }

  const themeSwatches = fallbackTheme
    ? [fallbackTheme.rootFill, fallbackTheme.lightCanvasBg ?? "#FFFFFF", ...(fallbackTheme.rainbow ?? [])]
    : undefined;
  const activeThemeLabel = identified ? t(identified.nameZh, identified.nameEn) : t("自定义", "Custom");
  const paletteCountLabel = t(`${catalog.themes.length} 套配色`, `${catalog.themes.length} palettes`);

  return <>
    <Section title="配色主题" trailing={<span className="mi-section-meta">{activeThemeLabel} · {paletteCountLabel}</span>}>
      {fallbackTheme && fallbackTheme.rainbow.length > 0 && (
        <div className="mi-theme-dots" aria-label={t("当前配色色板", "Active palette swatches")}>
          {fallbackTheme.rainbow.slice(0, 6).map((hex, idx) => (
            <span key={`${fallbackTheme.id}-dot-${idx}`} className="mi-theme-dot" style={{ backgroundColor: hex }} title={hex} />
          ))}
        </div>
      )}
      <label className="mi-search mi-theme-search">
        <Search size={13} strokeWidth={1.6} aria-hidden="true" />
        <input
          data-control-id="mindmap.inspector.themeSearch"
          aria-label={t("搜索配色主题", "Search color themes")}
          type="text"
          placeholder={t("搜索配色…", "Search palettes…")}
          value={themeQuery}
          onChange={e => setThemeQuery(e.currentTarget.value)}
        />
        {themeQuery && (
          <button type="button" className="mi-search-clear" aria-label={t("清空", "Clear")} onClick={() => setThemeQuery("")}>
            <X size={11} />
          </button>
        )}
      </label>
      <div className="mi-theme-cats" role="group" aria-label={t("配色分类", "Theme categories")}>
        {THEME_CATEGORIES.map(cat => (
          <button
            key={cat.id}
            type="button"
            className="mi-theme-cat-pill"
            data-control-id={`mindmap.inspector.themeCategory.${cat.id}`}
            aria-pressed={themeCategory === cat.id}
            onClick={() => setThemeCategory(cat.id)}
          >
            {t(cat.zh, cat.en)}
          </button>
        ))}
      </div>
      {catalog.loading && <p role="status">{t("正在读取配色主题…","Loading color themes…")}</p>}
      {!catalog.loading && (catalog.error || !catalog.themes.length) && <div>
        <p role="status">{catalog.error || t("尚无可用配色主题。","No color themes are available.")}</p>
        <button onClick={catalog.retry}>{t("重新读取","Retry")}</button>
      </div>}
      {dark && adaptive && <small className="mi-hint">{t("暗色模式下自动适配浅色主题","Auto-adapts light themes in Dark Mode")}</small>}
      <div className="mi-palettes" ref={grid}>{filteredThemes.map(p => {
        const isSelected = identified?.id === p.id;
        const darkPalette = isDarkPalette(p);
        return <button type="button" className="mi-gallery-card" data-theme-id={p.id} aria-pressed={isSelected} key={p.id} title={t(p.nameZh, p.nameEn)} onClick={()=>applyTheme(p.id)}>
          <div className="mi-thumb-box mi-palette-box">
            <PaletteThumbnail theme={p}/>
            {darkPalette && <span className="mi-card-dark-badge" title={t("深色画布", "Dark canvas")} aria-hidden="true"><Moon size={10} strokeWidth={2}/></span>}
            {isSelected && <SelectedCheckBadge/>}
          </div>
          <span className="mi-card-label">{t(p.nameZh, p.nameEn)}</span>
        </button>;
      })}</div>
      {!catalog.loading && catalog.themes.length > 0 && filteredThemes.length === 0 && (
        <p className="mi-empty">{t("没有匹配的配色主题", "No matching color themes")}</p>
      )}
    </Section>
    {!themesOnly&&<><Section title="背景与主题">
      <ColorRow title="背景颜色" value={background} fallback={canvas} paletteSwatches={themeSwatches} onChange={background=>changeOptions({background})}/>
      <Toggle label={t("自适应深色画布","Adaptive dark canvas")} checked={adaptive} onChange={changeAdaptive}/>
      <Toggle label="彩虹分支" checked={sheet.options.rainbow} onChange={rainbow => changeOptions({rainbow})}/>
      <Row title="全局字体"><Menu label="全局字体" value={sheet.globalFont} options={fonts} className="mi-menu-wide" onChange={v => update({globalFont: v || null})}/></Row>
    </Section>
    <Section title="导图布局与选项">
      <Toggle label="自动平衡" checked={sheet.options.autoBalance} onChange={autoBalance => changeOptions({autoBalance})}/>
      <Toggle label="紧凑导图" checked={sheet.options.compact} onChange={compact => changeOptions({compact})}/>
      <Toggle label="自由布局" checked={sheet.options.freePosition} onChange={freePosition => changeOptions({freePosition})}/>
      <Toggle label="允许主题重叠" checked={sheet.allowOverlap} onChange={allowOverlap => update({allowOverlap})}/>
      <Toggle label="渐细连线" checked={sheet.taperedDefault} onChange={taperedDefault => update({taperedDefault})}/>
      <Toggle label="显示图标图例" checked={sheet.showLegend} onChange={showLegend => update({showLegend})}/>
      <Row title="编号"><Menu label="编号" value={sheet.options.numbering ? sheet.numberingStyle || "1.1" : ""} options={[["","无"],["1.1","1.1"],["A.a","A.a"],["I.i","I.i"]]}
        onChange={style => update({ options: {...sheet.options, numbering: Boolean(style)}, numberingStyle: style || null })}/></Row>
      {onFitMap && <button type="button" className="mi-full mi-fit-btn" onClick={onFitMap}><Maximize2 size={13} strokeWidth={1.6} aria-hidden="true"/>{t("适应窗口","Fit Map to Window")}</button>}
    </Section>
    <Section title="画布">
      <TextField label="名称" value={sheet.title} required onCommit={title => update({title:title.trim()})}/>
      <div className="mi-stat-row"><span>{t("主题数","Topics")}</span><strong className="mi-mono">{topicCount}</strong></div>
      <div className="mi-stat-row"><span>{t("联系数","Relationships")}</span><strong className="mi-mono">{sheet.relationships.length}</strong></div>
      {branchOverrideCount > 0 && <div className="mi-override-row">
        <span>{t(`${branchOverrideCount} 处分支结构覆盖`, `${branchOverrideCount} branch overrides`)}</span>
        {confirmResetBranches ? (
          <span className="mi-override-confirm">
            <button type="button" className="mi-danger-mini" onClick={clearBranchOverrides}>{t("确认重置","Reset")}</button>
            <button type="button" onClick={()=>setConfirmResetBranches(false)}>{t("取消","Cancel")}</button>
          </span>
        ) : (
          <button type="button" onClick={()=>setConfirmResetBranches(true)}><RotateCcw size={12} aria-hidden="true"/>{t("重置…","Reset…")}</button>
        )}
      </div>}
    </Section></>}
  </>;
}

/** Exact 5-family Swift grouping & order (Theme.swift:1070-1075, Inspector.swift:1478). */
const FAMILY_ORDER = ["思维导图", "层级与逻辑", "时间轴", "因果分析", "矩阵与表格"] as const;
const SKELETON_ORDER: readonly SkeletonKey[] = [
  "mindmap", "clockwise", "counterclockwise", "left", "right",
  "logic", "logicLeft", "bracket", "bracketLeft", "organization", "organizationUp", "tree", "treeLeft",
  "timelineHorizontal", "timelineHorizontalUp", "timelineHorizontalDown", "timelineVertical",
  "fishboneLeft", "fishboneRight",
  "matrix", "matrixColumn", "treeTable", "treeTableVertical",
];
const SKELETON_RANK = new Map<SkeletonKey, number>(SKELETON_ORDER.map((k, i) => [k, i]));

function layoutFamily(key: SkeletonKey): string {
  if (key.startsWith("fishbone")) return "因果分析";
  if (key.startsWith("timeline")) return "时间轴";
  if (key.startsWith("matrix") || key.startsWith("treeTable")) return "矩阵与表格";
  if (key.startsWith("organization") || key.startsWith("tree") || key.startsWith("logic") || key.startsWith("bracket")) return "层级与逻辑";
  return "思维导图";
}

export function StructureSettings({ sheet, branches, skeletons, branch, setBranch, setStructure }: {
  sheet: Sheet; branches: Topic[]; skeletons: SkeletonDescriptor[]; branch: boolean; setBranch: (branch: boolean) => void;
  setStructure:(value:SkeletonKey|null,branch:boolean)=>void;
}) {
  const tr = useInspectorText();
  const t = useText();
  const preset = useAexusStore(state => state.theme);
  const dark = isDarkTheme(preset);
  const previews = useSkeletonPreviews();
  const [query, setQuery] = useState("");
  const scoped = branch && branches.length > 0;
  const overrides = new Set(branches.map(topic => topic.skeleton ?? null));
  const mixed = scoped && overrides.size > 1;
  const chosen = scoped ? (overrides.size === 1 ? branches[0].skeleton : null) : sheet.root.skeleton ?? sheet.skeleton;

  const grouped = useMemo(() => {
    const q = query.toLowerCase().trim();
    const filtered = skeletons
      .filter(item => !q || (item.title + " " + item.key + " " + tr(layoutFamily(item.key)) + " " + skeletonEnglish[item.key]).toLowerCase().includes(q))
      .slice()
      .sort((a, b) => (SKELETON_RANK.get(a.key) ?? 99) - (SKELETON_RANK.get(b.key) ?? 99));
    const map = new Map<string, SkeletonDescriptor[]>();
    for (const fam of FAMILY_ORDER) {
      const items = filtered.filter(item => layoutFamily(item.key) === fam);
      if (items.length > 0) map.set(fam, items);
    }
    return map;
  }, [skeletons, query, tr]);

  return <>
    <Section title="导图结构" trailing={<span className="mi-section-meta">{t(`${skeletons.length || 23} 种布局`, `${skeletons.length || 23} layouts`)}</span>}>
      {branches.length > 0 && <div className="mi-pair">
        <button aria-pressed={!branch} onClick={() => setBranch(false)}>{tr("整个导图")}</button>
        <button aria-pressed={branch} onClick={() => setBranch(true)}>{tr("选中分支")}</button>
      </div>}
      {scoped && <button className="mi-full mi-inherit-btn" aria-pressed={!mixed && chosen == null} onClick={() => setStructure(null, true)}>
        <span>{tr("继承导图结构")}</span>
        {!mixed && chosen == null && <span className="mi-inherit-check" aria-hidden="true">✓</span>}
      </button>}
      <label className="mi-search">
        <Search size={13} strokeWidth={1.6}/>
        <input aria-label={tr("搜索结构")} type="text" placeholder={tr("搜索结构…")} value={query} onChange={e => setQuery(e.currentTarget.value)}/>
        {query && <button type="button" className="mi-search-clear" aria-label={t("清空","Clear")} onClick={() => setQuery("")}><X size={11}/></button>}
      </label>
    </Section>
    {[...grouped.entries()].map(([name, items]) => (
      <Section key={name} title={name}>
        <div className="mi-layouts">
          {items.map(item => {
            const isSelected = !mixed && chosen === item.key;
            const label = t(item.title, skeletonEnglish[item.key]);
            return <button key={item.key} className="mi-gallery-card" aria-pressed={isSelected} title={label} onClick={() => setStructure(item.key, scoped)}>
              <div className="mi-thumb-box mi-structure-box">
                <StructureThumbnail preview={previews.get(item.key)} dark={dark}/>
                {isSelected && <SelectedCheckBadge/>}
              </div>
              <span className="mi-card-label">{label}</span>
            </button>;
          })}
        </div>
      </Section>
    ))}
    {grouped.size === 0 && <p className="mi-empty">{tr(skeletons.length === 0 ? "尚未载入布局目录" : "没有匹配的布局")}</p>}
  </>;
}
