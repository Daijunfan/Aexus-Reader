import { HIGHLIGHT_PALETTE, type Flashcard, type Topic } from "../../types/aexus";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { bodyOf, colorOf } from "../study/StudyCardModel";
import { cardClozes, RichMarkdown, RichText, splitClozes, type Translate } from "./ReviewContent";
import { headingDuplicates } from "./ReviewPrompt";
import type { ReviewSourceContext } from "./reviewSourceContext";
import "./ReviewMapNeighborhood.css";

interface NeighborhoodProps {
  card: Flashcard;
  context: ReviewSourceContext;
  compact: boolean;
  flipped: boolean;
  opening: boolean;
  openMap: (topic: Topic) => void;
  onBranch?: () => void;
  t: Translate;
}

function cleanText(raw: string) {
  return splitClozes(raw).map(part => part.text).join("").trim();
}

function maskClozeText(raw: string) {
  return splitClozes(raw).map(part => part.group === undefined ? part.text : part.hint ? `[… · ${part.hint}]` : "[…]").join("").trim();
}

function cleanSingleLine(raw: string) {
  return cleanText(raw)
    .replace(/\r\n?/g, "\n")
    .split("\n")
    .map(line => line.trim())
    .filter(line => line && !/^(?:---+|\*\*\*+|___+)$/.test(line))
    .map(line => line
      .replace(/^#{1,6}\s+/, "")
      .replace(/^>\s*/, "")
      .replace(/^[-*+]\s+\[[ xX]\]\s+/, "")
      .replace(/^[-*+]\s+/, ""))
    .join(" ")
    .replace(/```[A-Za-z0-9_-]*|~~~/g, " ")
    .replace(/\s+(?:---+|\*\*\*+|___+)(?=\s|$)/g, " ")
    .replace(/(?:^|\s)#{1,6}\s+/g, " ")
    .replace(/(?:^|\s)[-*+]\s+\[[ xX]\]\s+/g, " ")
    .replace(/\*\*([^*\n]+)\*\*/g, "$1")
    .replace(/__([^_\n]+)__/g, "$1")
    .replace(/~~([^~\n]+)~~/g, "$1")
    .replace(/<\/?u>/gi, "")
    .replace(/`([^`\n]+)`/g, "$1")
    .replace(/\s+/g, " ")
    .trim();
}

function titleLeaksCloze(title: string, card: Flashcard): boolean {
  const parts = cardClozes(card);
  const titleLower = title.toLocaleLowerCase();
  const maskedLower = parts.map(part => part.group === undefined ? part.text : "[…]").join("").toLocaleLowerCase();
  return parts.some(part => {
    if (part.group === undefined) return false;
    const ans = part.text.trim().toLocaleLowerCase();
    return ans.length >= 2 && titleLower.includes(ans) && !maskedLower.includes(ans);
  });
}

function bodyMarkdown(raw: string) {
  if (!/[$]|\\\(|\\\[/.test(raw) && /\\(?:frac|sum|int)\b/.test(raw)) return "$" + raw + "$";
  return raw;
}

// The native drawer renders isolated commands in ordinary text without changing the font.
const symbols: Readonly<Record<string, string>> = {
  alpha: "α", beta: "β", gamma: "γ", delta: "δ", epsilon: "ϵ", varepsilon: "ε", theta: "θ",
  lambda: "λ", mu: "μ", pi: "π", rho: "ρ", sigma: "σ", tau: "τ", phi: "ϕ", omega: "ω",
  Delta: "Δ", Sigma: "Σ", Omega: "Ω", Gamma: "Γ", Lambda: "Λ", prod: "∏", infty: "∞",
  partial: "∂", nabla: "∇", leq: "≤", le: "≤", geq: "≥", ge: "≥", neq: "≠", ne: "≠",
  approx: "≈", equiv: "≡", times: "×", cdot: "·", pm: "±", rightarrow: "→", to: "→",
  Rightarrow: "⇒", leftrightarrow: "↔", in: "∈", notin: "∉", subset: "⊂", subseteq: "⊆",
  cup: "∪", cap: "∩", forall: "∀", exists: "∃", sqrt: "√",
};

function NodeText({ text }: { text: string }) {
  if (text.includes("$") || text.includes("\\(") || text.includes("\\[")) return <RichText text={text}/>;
  if (/\\(?:frac|sum|int)\b/.test(text)) return <RichText text={"$" + text + "$"}/>;
  return <>{text.replace(/\\([a-zA-Z]+)/g, (raw, key: string) => Object.hasOwn(symbols, key) ? symbols[key] : raw)}</>;
}

function Swatch({ topic }: { topic: Topic }) {
  return <span aria-hidden="true" className="rv-neighbor-dot" style={{background: HIGHLIGHT_PALETTE[colorOf(topic)].cardHeader}}/>;
}

interface NodeProps {
  topic: Topic;
  badge?: string;
  current?: boolean;
  maskBody?: boolean;
  maskClozeCard?: Flashcard;
  t: Translate;
}

function NodeCard({ topic, badge, current = false, maskBody = false, maskClozeCard, t }: NodeProps) {
  const rawTitle = maskClozeCard ? maskClozeText(topic.title) : topic.title;
  const cleanedTitle = cleanSingleLine(rawTitle);
  const title = maskClozeCard && cleanedTitle && titleLeaksCloze(cleanedTitle, maskClozeCard)
    ? t("当前挖空卡片（翻面后展开）", "Active cloze card (flip to reveal)")
    : cleanedTitle;
  const body = maskBody ? "" : cleanText(bodyOf(topic));
  return <div className="rv-neighbor-node" data-current={current} data-topic-id={topic.id}>
    <div className="rv-neighbor-line">
      <Swatch topic={topic}/>
      <span className="rv-neighbor-text"><NodeText text={title || t("无标题节点", "Untitled topic")}/></span>
      {badge && <span className="rv-neighbor-badge">{badge}</span>}
    </div>
    {body && !headingDuplicates(title, cleanSingleLine(body)) &&
      <div className="rv-neighbor-body"><RichMarkdown text={bodyMarkdown(body)}/></div>}
  </div>;
}

export function ReviewMapNeighborhood({ card, context, compact, flipped, opening, openMap, onBranch, t }: NeighborhoodProps) {
  const { topic, ancestors, children, siblings, links } = context;
  const hasCloze = cardClozes(card).some(part => part.group !== undefined);
  const maskCurrent = !flipped && hasCloze;
  const heading = t("选中卡片的脑图上下文", "Mind map context for the selected card");
  return <section className="rv-neighborhood" data-review-neighborhood={card.id} aria-label={heading}>
    {compact && <div className="rv-neighbor-subbar">
      <ReaderGlyph kind="mindMapTree" size={11.5}/>{heading}
    </div>}
    <div className="rv-neighbor-scroll" key={card.id}>
      {!topic ? <div className="rv-neighbor-empty">
        <ReaderGlyph kind="mindMapTree" size={22}/>
        {t("该卡片未关联脑图节点", "This card is not linked to a mind map topic")}
      </div> : <>
        {!compact && <div className="rv-neighbor-heading">{heading}</div>}
        {ancestors.map((ancestor, index) => <div className="rv-neighbor-ancestor" key={ancestor.id}>
          <NodeCard t={t} topic={ancestor} badge={index === 0 ? t("根分支", "Root branch") : t("上级", "Parent")}/>
        </div>)}
        <NodeCard t={t} topic={topic} current maskBody={maskCurrent} maskClozeCard={maskCurrent ? card : undefined}
          badge={maskCurrent ? t("当前卡片 · 翻面后展开", "Current card · Flip to reveal") : t("当前卡片", "Current card")}/>

        {children.length > 0 && <div className="rv-neighbor-children">
          <div className="rv-neighbor-count">
            <ReaderGlyph kind="addChild" size={11.5}/>{t("子卡片", "Child cards")} ({children.length})
          </div>
          {children.map(child => <NodeCard key={child.id} t={t} topic={child} maskBody={!flipped}
            badge={flipped ? undefined : t("翻面后展开", "Flip to reveal")}/>)}
        </div>}

        {siblings.length > 0 && <div className="rv-neighbor-group">
          <div className="rv-neighbor-count">{t("同级卡片", "Sibling cards")} ({siblings.length})</div>
          {siblings.map(sibling => <div className="rv-neighbor-line" key={sibling.id}>
            <Swatch topic={sibling}/>
            <span className="rv-neighbor-text"><NodeText text={cleanSingleLine(sibling.title || bodyOf(sibling))}/></span>
          </div>)}
        </div>}

        {links.length > 0 && <div className="rv-neighbor-group rv-neighbor-links">
          <div className="rv-neighbor-count">{t("关联连线", "Cross-links")} ({links.length})</div>
          {links.map(link => <div className="rv-neighbor-line" key={link.id}>
            <ReaderGlyph kind="crossLink" size={11.5}/>
            <span className="rv-neighbor-text"><NodeText text={cleanSingleLine(link.topic?.title ?? t("关联节点", "Linked topic"))}/></span>
          </div>)}
        </div>}

        <div className="rv-neighbor-actions">
          <button type="button" data-review-locate-map aria-keyshortcuts="M" disabled={opening} onClick={() => openMap(topic)}>
            <ReaderGlyph kind="focus" size={12.5}/>{t("在脑图画布中定位 (M)", "Locate on the mind map (M)")}
          </button>
          {onBranch && <button type="button" data-review-branch disabled={opening} onClick={onBranch}>
            <ReaderGlyph kind="mindMapTree" size={12.5}/>{t("仅筛选此分支复习", "Review this branch only")}
          </button>}
        </div>
      </>}
    </div>
  </section>;
}
