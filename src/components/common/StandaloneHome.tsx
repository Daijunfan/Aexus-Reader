import { useState } from "react";
import { Clock, FileText, FolderOpen, Grid2X2, LayoutTemplate, List, Plus, Search, Star, X } from "lucide-react";
import { useText } from "../../store/i18n";
import type { Workbook } from "../../types/aexus";
import { MapTemplateGallery } from "../mindmap/MapTemplateGallery";
import { blankWorkbook } from "./StandaloneDocument";

function savedPaths(key: string): string[] {
  try {
    const value: unknown = JSON.parse(localStorage.getItem(key) ?? "[]");
    return Array.isArray(value) ? value.filter((path): path is string => typeof path === "string" && !!path) : [];
  } catch { return []; }
}

function persistPaths(key: string, values: string[]) {
  try { localStorage.setItem(key, JSON.stringify(values)); } catch { /* The current window can still use its in-memory list. */ }
}

const recentsKey = "aexus.mind.recent-workbooks.v1";
const favoritesKey = "aexus.mind.favorite-workbooks.v1";
export function rememberOpenedWorkbook(path: string) {
  persistPaths(recentsKey, [path, ...savedPaths(recentsKey).filter((item) => item !== path)].slice(0, 32));
}
export const workbookTitle = (path: string) => (path.split(/[\\/]/).pop() || path).replace(/\.(?:xmind|json)$/i, "");

interface HomeProps {
  isolated: boolean;
  resumeTitle: string | null;
  initialSection: "recent" | "favorites";
  templates: boolean;
  setTemplates(value: boolean): void;
  resume(): void;
  choose(): void;
  open(path: string): void;
  create(book: Workbook): Promise<void>;
}

export function StandaloneHome({ isolated, resumeTitle, initialSection, templates, setTemplates, resume, choose, open, create }: HomeProps) {
  const t = useText();
  const [page, setPage] = useState<"recent" | "favorites">(initialSection);
  const [recent] = useState(() => isolated ? [] : savedPaths(recentsKey));
  const [favorites, setFavorites] = useState<string[]>(() => isolated ? [] : savedPaths(favoritesKey));
  const [query, setQuery] = useState("");
  const [list, setList] = useState(false);
  const [selected, setSelected] = useState<string | null>(null);
  const [creating, setCreating] = useState(false);
  const [error, setError] = useState("");
  const title = page === "recent" ? t("最近使用", "Recents") : t("收藏", "Favorites");
  const paths = (page === "recent" ? recent : favorites).filter((item) => item.toLocaleLowerCase().includes(query.trim().toLocaleLowerCase()));
  const active = selected && paths.includes(selected) ? selected : paths[0];
  function favorite(item: string) {
    const next = favorites.includes(item) ? favorites.filter((value) => value !== item) : [...favorites, item];
    setFavorites(next);
    if (!isolated) persistPaths(favoritesKey, next);
  }
  async function blank() {
    if (creating) return;
    setCreating(true); setError("");
    try { await create(blankWorkbook()); }
    catch (cause) { setError(cause instanceof Error ? cause.message : String(cause)); }
    finally { setCreating(false); }
  }
  if (templates) return <MapTemplateGallery documentHome variant="gallery" onClose={() => setTemplates(false)} onChoose={create} />;
  return <section className="mtg-gallery wb-home" data-shell-element="documents.content" aria-label={t("首页", "Home")}>
    <div className="mtg-main"><nav data-shell-element="gallery.sidebar" aria-label={t("首页导航", "Home navigation")}>
      <button type="button" aria-current={page === "recent" ? "page" : undefined} data-shell-element="gallery.section.recent" onClick={() => { setPage("recent"); setQuery(""); }}><span><Clock size={15}/>{t("最近使用", "Recents")}</span></button>
      <button type="button" aria-current={page === "favorites" ? "page" : undefined} data-shell-element="gallery.section.favorites" onClick={() => { setPage("favorites"); setQuery(""); }}><span><Star size={15}/>{t("收藏", "Favorites")}</span></button>
      <button type="button" data-shell-element="gallery.section.templates" onClick={() => setTemplates(true)}><span><LayoutTemplate size={15}/>{t("模板", "Templates")}</span></button>
      <hr/><button type="button" data-shell-element="gallery.blank" disabled={creating} onClick={() => void blank()}><span><Plus size={15}/>{t("新建思维导图", "New Mind Map")}</span></button>
      <button type="button" data-shell-element="home.sidebar.open" onClick={choose}><span><FolderOpen size={15}/>{t("打开文件", "Open File")}</span></button>
    </nav><main>
      <header data-shell-element="gallery.header"><h1>{title}</h1>
        <label className="mtg-search" data-shell-element="gallery.search"><Search size={15}/><input type="search" aria-label={t("搜索思维导图", "Search mind maps")} placeholder={page === "recent" ? t("搜索最近思维导图", "Search recent mind maps") : t("搜索收藏", "Search favorites")} value={query} onChange={(event) => setQuery(event.target.value)}/></label>
        <button type="button" data-shell-element="home.open" onClick={choose} title={t("打开文件", "Open File")} aria-label={t("打开文件", "Open File")}><FolderOpen size={16}/></button>
        <button type="button" data-shell-element="home.header.new" onClick={() => setTemplates(true)} aria-label={t("从模板新建", "Create from a template")}><Plus size={17}/></button>
        {resumeTitle && <button type="button" data-shell-element="home.resume" onClick={resume} title={resumeTitle} aria-label={t("返回当前文档", "Resume current document")}><X size={16}/></button>}
      </header>
      <div className="mtg-filters" data-shell-element="gallery.filters"><div><h2>{page === "recent" ? t("最近思维导图", "Recent Mind Maps") : t("收藏的思维导图", "Favorite Mind Maps")}</h2></div>
        <button type="button" data-shell-element="gallery.view.grid" aria-pressed={!list} onClick={() => setList(false)} aria-label={t("网格视图", "Grid view")}><Grid2X2 size={15}/></button>
        <button type="button" data-shell-element="gallery.view.list" aria-pressed={list} onClick={() => setList(true)} aria-label={t("列表视图", "List view")}><List size={16}/></button>
      </div>
      {error && <p role="alert" className="workbook-error">{error}</p>}
      <div className="mtg-scroll" data-shell-element="gallery.grid"><div className={list ? "wb-home-list" : "wb-home-grid"} data-shell-element={"home.page." + page}>
        {!query && page === "recent" && <button type="button" className="wb-home-file" disabled={creating} data-shell-element="home.new-map" onClick={() => void blank()}><Plus size={28}/><strong>{t("新建思维导图", "New Mind Map")}</strong></button>}
        {paths.map((item) => <button type="button" className="wb-home-file" key={item} aria-pressed={active === item} data-shell-element={"home.document." + item} onClick={() => setSelected(item)} onDoubleClick={() => open(item)} onKeyDown={(event) => { if (event.key === "Enter") { event.preventDefault(); open(item); } }}><FileText size={22}/><strong>{workbookTitle(item)}</strong><small title={item}>{item}</small></button>)}
      </div>
      {!paths.length && <p data-shell-element="gallery.empty">{query ? t("未找到结果", "No results found") : page === "recent" ? t("暂无最近思维导图", "No recent mind maps") : t("暂无收藏", "No favorites yet")}</p>}</div>
    </main></div>
    <footer data-shell-element="gallery.footer"><div>{active ? workbookTitle(active) : t("选择思维导图", "Select a mind map")}</div><i/>
      {active && <button type="button" data-shell-element="gallery.favorite" aria-pressed={favorites.includes(active)} onClick={() => favorite(active)} aria-label={t("收藏思维导图", "Favorite mind map")}><Star size={15}/></button>}
      <button type="button" data-shell-element="home.document.open" disabled={!active} onClick={() => active && open(active)}>{t("打开", "Open")}</button>
      <button type="button" className="mtg-create" data-shell-element="home.footer.open" onClick={choose}><FolderOpen size={14}/>{t("打开文件…", "Open File…")}</button>
    </footer>
  </section>;
}
