import { HIGHLIGHT_PALETTE, type Flashcard, type Topic } from "../../types/aexus";
import { ReaderGlyph } from "../common/ReaderGlyph";
import { bodyOf, colorOf } from "../study/StudyCardModel";
import { RichText, splitClozes, type Translate } from "./ReviewContent";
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
  t: Translate;
}

function NodeCard({ topic, badge, current = false, maskBody = false, t }: NodeProps) {
  const title = cleanText(topic.title);
  const body = maskBody ? "" : cleanText(bodyOf(topic));
  return <div className="rv-neighbor-node" data-current={current} data-topic-id={topic.id}>
    <div className="rv-neighbor-line">
      <Swatch topic={topic}/>
      <span className="rv-neighbor-text"><NodeText text={title || t("无标题节点", "Untitled topic")}/></span>
      {badge && <span className="rv-neighbor-badge">{badge}</span>}
    </div>
    {body && !headingDuplicates(title, body) &&
      <div className="rv-neighbor-text rv-neighbor-body"><NodeText text={body}/></div>}
  </div>;
}

export function ReviewMapNeighborhood({ card, context, compact, flipped, opening, openMap, onBranch, t }: NeighborhoodProps) {
  const { topic, ancestors, children, siblings, links } = context;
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
        <NodeCard t={t} topic={topic} current badge={t("当前卡片", "Current card")}/>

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
            <span className="rv-neighbor-text"><NodeText text={cleanText(sibling.title || bodyOf(sibling))}/></span>
          </div>)}
        </div>}

        {links.length > 0 && <div className="rv-neighbor-group rv-neighbor-links">
          <div className="rv-neighbor-count">{t("关联连线", "Cross-links")} ({links.length})</div>
          {links.map(link => <div className="rv-neighbor-line" key={link.id}>
            <ReaderGlyph kind="crossLink" size={11.5}/>
            <span className="rv-neighbor-text"><NodeText text={cleanText(link.topic?.title ?? t("关联节点", "Linked topic"))}/></span>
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
