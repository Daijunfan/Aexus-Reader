export type CodeLanguage = "markdown" | "mermaid";

type Run = { text: string; kind: string };
type SourceLine = { source: string; runs: Run[]; signature: string; before: number; after: number };
const documents = new WeakMap<HTMLElement,{language:CodeLanguage; lines:SourceLine[]}>();

const token = (text: string, kind = ""): Run => ({text, kind});
const style = (outer: string, inner: string) => outer ? outer + " " + inner : inner;

function inlineMarkdown(source: string, outer = ""): Run[] {
  const tokens = /\[[xX ]\]|\[[^\]]+\]\([^)]+\)|\[P[1-9]\]|\bdue:\s*\d{4}-\d{2}-\d{2}\b|@[\p{L}\p{N}_-]+|#[A-Za-z0-9_-]+|\([^()]{1,48}\)|\$\$[^$]+\$\$/gu;
  const result: Run[] = [];
  let end = 0;
  for (const match of source.matchAll(tokens)) {
    const text = match[0], start = match.index!, next = start + text.length;
    const previous = source[start - 1] ?? "", following = source[next] ?? "";
    if (/^[@#]/.test(text) && previous && !/\s/.test(previous)) continue;
    if (text.startsWith("(") && (previous === "]" || (following && !/\s/.test(following)))) continue;
    const kind = text === "[ ]" ? "unchecked" : /^\[[xX]\]$/.test(text) ? "checked"
      : /^\[P[1-9]\]$/.test(text) ? "priority" : text.startsWith("[") ? "link"
      : text.startsWith("due:") ? "due" : text.startsWith("@") ? "assignee"
      : text.startsWith("$") ? "math" : "tags";
    result.push(token(source.slice(end,start),outer),token(text,style(outer,"lc-" + kind)));
    end = next;
  }
  result.push(token(source.slice(end),outer));
  return result;
}

function sourceLines(value: string, language: CodeLanguage, previous: SourceLine[]): SourceLine[] {
  const raw = value.split("\n");
  let front = 0, oldEnd = previous.length, newEnd = raw.length;
  while (front < newEnd && front < oldEnd && raw[front] === previous[front].source) front++;
  while (oldEnd > front && newEnd > front && raw[newEnd-1] === previous[oldEnd-1].source) { oldEnd--;newEnd--; }
  let first = true, header = false, math = false;
  const parserState = () => Number(first) + 2*Number(header) + 4*Number(math);
  return raw.map((source,index) => {
    const before = parserState();
    const cached = index < front ? previous[index] : index >= newEnd ? previous[oldEnd+index-newEnd] : undefined;
    if (cached && cached.before === before) {
      first = !!(cached.after & 1); header = !!(cached.after & 2); math = !!(cached.after & 4);
      return cached;
    }
    const trimmed = source.trim();
    function syntax(): Run[] {
      if (!trimmed) return [token(source)];
      if (language === "mermaid") {
        if (trimmed.startsWith("%%")) return [token(source,"lc-mermaid-comment")];
        return source.split(/(::icon\([^)]*\)|\b(?:mindmap|root)\b|[(){}\[\]]+)/).map((text,i) =>
          token(text,i%2 === 0 ? "" : text.startsWith("::icon") ? "lc-math" : /^(mindmap|root)$/.test(text) ? "lc-heading" : "lc-bracket"));
      }
      if (first) {
        first = false;
        if (trimmed === "---") { header = true; return [token(source,"lc-fence")]; }
      }
      if (header) {
        if (trimmed === "---") { header = false; return [token(source,"lc-fence")]; }
        const colon = source.indexOf(":");
        return colon < 0 ? [token(source,"lc-value")] : [token(source.slice(0,colon+1),"lc-key"),token(source.slice(colon+1),"lc-value")];
      }
      if (trimmed === "$$") { math = !math; return [token(source,"lc-math-fence")]; }
      if (math) return [token(source,"lc-math")];
      if (trimmed.startsWith(">")) {
        const callout = /\*\*Callout:\*\*|\[!(?:NOTE|TIP|WARNING|IMPORTANT|CAUTION)\]/.test(trimmed);
        const base = callout ? "lc-callout" : "lc-quote";
        if (!source.includes("$")) return [token(source, base)];
        return source.split(/(\$\$[^$\n]+\$\$|\$(?:\\.|[^$\n])+?\$)/).map((part, i) =>
          token(part, i % 2 === 1 ? "lc-math" : base),
        );
      }
      const heading = /^([ \t]*)(#{1,6})(?=[ \t]|$)(.*)$/.exec(source);
      if (heading) return [token(heading[1]),token(heading[2],"lc-hash"),...inlineMarkdown(heading[3],heading[2] === "#" ? "lc-root" : "lc-heading")];
      const list = /^([ \t]*)([-*+]) (.*)$/.exec(source);
      if (list) return [token(list[1]),token(list[2],"lc-bullet"),token(" "),...inlineMarkdown(list[3])];
      return inlineMarkdown(source);
    }
    const runs = syntax().filter(run => run.text.length);
    return {source,runs,signature:JSON.stringify(runs),before,after:parserState()};
  });
}

// Source: CoreText CTLineGetOffsetForStringIndex differences at 12.5 pt,
// NSFont.monospacedSystemFont regular/italic and semibold. Each row gives
// the ordinary advance, left-neighbour corrections, and right-neighbour
// advances. Identical measured neighbours share a rule. "|" means a real
// paragraph edge, "~" whitespace/ASCII punctuation, "w" a lexical neighbour.
const punctuation = "。，：；！？、「」『』（）《》【】";
type SideRules = readonly (readonly [neighbours:string, points:number])[];
type OpticalTable = Readonly<Record<string,readonly [ordinary:number, left:SideRules, right:SideRules]>>;
const nativeMetrics: OpticalTable = {
  "。": [12.573, [["。，：；！？、",-1.07]], [["|",6.323], ["。，：；！？、",9.448], ["」』）》】",7.393]]],
  "，": [12.573, [["。，：；！？、",-1.4227]], [["|",6.323], ["。，：；！？、",9.448], ["「『（《【",11.323], ["」』）》】",6.3473]]],
  "：": [12.573, [["。，：；！？、",-2.2617]], [["|",6.323], ["。，：；！？、",9.448], ["」』）》】",6.9553]]],
  "；": [12.573, [["。，：；！？、",-2.1887]], [["|",6.323], ["。，：；！？、",9.448], ["」』）》】",7.1133]]],
  "！": [12.573, [["。，：；！？、",-2.2617]], [["|",6.323], ["。，：；！？、",9.448], ["」』）》】",6.9188]]],
  "？": [12.573, [["。，：；！？、",-0.3526]], [["|",6.323], ["。，：；！？、",9.448], ["」』）》】",8.8643]]],
  "、": [12.573, [["。，：；！？、",-1.1187]], [["|",6.323], ["。，：；！？、",9.448], ["「『（《【",11.323], ["」』）》】",7.3079]]],
  "「": [9.5233, [["~|",-3.2004], ["。，：；！？、",-5], ["「」『』（）《》【】",-1.875]], [["「『（《【",8.9154]]],
  "」": [9.2802, [["。，：；！？、」』）》】",-0.3648]], [["~|",6.323], ["。，：；！？、",5.8427], ["「」『』（）《》【】",7.4052]]],
  "『": [9.9368, [["~|",-3.6138], ["。，：；！？、",-5], ["「」『』（）《》【】",-1.875]], [["「『（《【",9.341]]],
  "』": [9.6936, [["。，：；！？、」』）》】",-0.3526]], [["~|",6.323], ["。，：；！？、",6.2561], ["「」『』（）《》【】",7.8186]]],
  "（": [8.9154, [["~|",-2.5924], ["。，：；！？、",-5], ["「」『』（）《》【】",-1.875]], [["「『（《【",7.7237]]],
  "）": [8.6843, [["。，：；！？、」』）》】",-0.9606]], [["~|",6.323], ["。，：；！？、",5.2468], ["「」『』（）《》【】",6.8093]]],
  "《": [10.8366, [["~|",-4.5136], ["。，：；！？、",-5], ["「『（《【",-2.3958], ["」』）》】",-1.875]], [["「『（《【",10.1192]]],
  "》": [10.7758, [["。，：；！？、」』）》】",-0.4864]], [["~|",6.323], ["。，：；！？、",7.3383], ["「『（《【",8.9008], ["」』）》】",8.3799]]],
  "【": [9.4139, [["~|",-3.091], ["。，：；！？、",-5], ["「」『』（）《》【】",-1.875]], [["「『（《【",8.5749]]],
  "】": [9.1707, [["。，：；！？、」』）》】",-0.5958]], [["~|",6.323], ["。，：；！？、",5.7332], ["「」『』（）《》【】",7.2957]]],
};
const semiboldMetrics: OpticalTable = {
  "。": [12.573, [["。，：；！？、",-0.9728]], [["|",6.323], ["。，：；！？、",9.448], ["」』）》】",7.4903]]],
  "，": [12.573, [["。，：；！？、",-1.3497]], [["|",6.323], ["。，：；！？、",9.448], ["「『（《【",11.323], ["」』）》】",6.5783]]],
  "：": [12.573, [["。，：；！？、",-2.1036]], [["|",6.323], ["。，：；！？、",9.448], ["」』）》】",7.1133]]],
  "；": [12.573, [["。，：；！？、",-2.055]], [["|",6.323], ["。，：；！？、",9.448], ["」』）》】",7.2957]]],
  "！": [12.573, [["。，：；！？、",-2.1036]], [["|",6.323], ["。，：；！？、",9.448], ["」』）》】",7.0647]]],
  "？": [12.573, [["。，：；！？、",-0.2797]], [["|",6.323], ["。，：；！？、",9.448], ["」』）》】",8.9494]]],
  "、": [12.573, [["。，：；！？、",-0.9971]], [["|",6.323], ["。，：；！？、",9.448], ["「『（《【",11.323], ["」』）》】",7.4173]]],
  "「": [9.6328, [["~|",-3.3098], ["。，：；！？、",-5], ["「」『』（）《》【】",-1.875]], [["「『（《【",9.0248]]],
  "」": [9.3896, [["。，：；！？、」』）》】",-0.3648]], [["~|",6.323], ["。，：；！？、",5.9521], ["「」『』（）《》【】",7.5146]]],
  "『": [9.9976, [["~|",-3.6746], ["。，：；！？、",-5], ["「」『』（）《》【】",-1.875]], [["「『（《【",9.3896]]],
  "』": [9.7544, [["。，：；！？、」』）》】",-0.3526]], [["~|",6.323], ["。，：；！？、",6.3169], ["「」『』（）《》【】",7.8794]]],
  "（": [9.2194, [["~|",-2.8964], ["。，：；！？、",-5], ["「」『』（）《》【】",-1.875]], [["「『（《【",8.0277]]],
  "）": [8.9883, [["。，：；！？、」』）》】",-0.9606]], [["~|",6.323], ["。，：；！？、",5.5508], ["「」『』（）《》【】",7.1133]]],
  "《": [11.1162, [["~|",-4.7933], ["。，：；！？、",-5], ["「『（《【",-2.3958], ["」』）》】",-1.875]], [["「『（《【",10.411]]],
  "》": [11.0676, [["。，：；！？、」』）》】",-0.4742]], [["~|",6.323], ["。，：；！？、",7.6301], ["「『（《【",9.1926], ["」』）》】",8.6718]]],
  "【": [9.5477, [["~|",-3.2247], ["。，：；！？、",-5], ["「」『』（）《》【】",-1.875]], [["「『（《【",8.7087]]],
  "】": [9.3045, [["。，：；！？、」』）》】",-0.5958]], [["~|",6.323], ["。，：；！？、",5.867], ["「」『』（）《》【】",7.4295]]],
};
function metric(rules: SideRules, neighbour: string, fallback: number) {
  for (const [group,points] of rules) if (group.includes(neighbour)) return points;
  return fallback;
}
const strongToken = /\blc-(?:root|heading|key|hash|bullet|checked|unchecked|priority|callout|math-fence|bracket)\b/;
type Face = "regular" | "italic" | "strong";
function face(kind: string): Face {
  return strongToken.test(kind) ? "strong" : /lc-(?:quote|mermaid-comment)/.test(kind) ? "italic" : "regular";
}
function neighbour(text: string, offset: number, previous: boolean) {
  if (offset < 0 || offset >= text.length) return "|";
  // A left neighbour's UTF-16 offset can point at the trailing surrogate.
  if (previous && offset > 0 && /[\uDC00-\uDFFF]/.test(text[offset]) && /[\uD800-\uDBFF]/.test(text[offset-1])) offset--;
  const character = String.fromCodePoint(text.codePointAt(offset)!);
  if (punctuation.includes(character)) return character;
  if (/[\p{Script=Han}A-Za-z0-9]/u.test(character)) return "w";
  if (/[\s\u0021-\u002F\u003A-\u0040\u005B-\u0060\u007B-\u007E]/u.test(character)) return "~";
  // Leave unmeasured neighbour scripts (and emoji or combining sequences)
  // to the active platform's own shaping rather than assuming a word boundary.
  return null;
}
function advanceName(mark: string, weight: Face) {
  return "--lc-advance-" + mark.charCodeAt(0).toString(16) + "-" + weight;
}

// Measure an isolated span's layout advance. A DOM Range may include ink
// overhang or round outwards, so it cannot supply the advance of the face.
type FontMetric = {mark: string; weight: Face};
const usedFaces = new WeakMap<HTMLElement,Map<string,FontMetric>>();
const measuredFaces = new WeakMap<Document,Map<string,number>>();

export function measureOpticalAdvances(editor: HTMLElement, probe: HTMLElement, refresh = false) {
  const doc = editor.ownerDocument;
  const items: {key:string; node:HTMLElement}[] = [];
  const required = usedFaces.get(editor);
  if (!required?.size) return;
  let cached = measuredFaces.get(doc);
  if (!cached) { cached = new Map(); measuredFaces.set(doc,cached); }
  const fragment = doc.createDocumentFragment();
  for (const [key,{mark,weight}] of required) {
    if (cached.has(key) && !refresh) continue;
    const node = doc.createElement("span");
    node.className = weight === "italic" ? "lc-quote" : weight === "strong" ? "lc-heading" : "";
    node.style.display = "inline-block";
    node.textContent = mark;
    fragment.append(node);
    items.push({key,node});
  }
  if (items.length) {
    probe.replaceChildren(fragment);
    for (const {key,node} of items) {
      const width = node.getBoundingClientRect().width;
      if (width > 0) cached.set(key,width);
    }
    probe.replaceChildren();
  }
  for (const key of required.keys()) {
    const width = cached.get(key);
    if (width && editor.style.getPropertyValue(key) !== width + "px") editor.style.setProperty(key,width + "px");
  }
}

function addRun(parent: HTMLElement, run: Run, line: string, start: number, required: Map<string,FontMetric>) {
  const doc = parent.ownerDocument;
  const host = run.kind ? doc.createElement("span") : parent;
  if (host !== parent) { host.className = run.kind; parent.append(host); }
  const weight = face(run.kind);
  const table = weight === "strong" ? semiboldMetrics : nativeMetrics;
  let last = 0;
  for (let i=0;i<run.text.length;i++) {
    const mark = run.text[i], metrics = table[mark];
    if (!metrics) continue;
    const left = neighbour(line,start+i-1,true), right = neighbour(line,start+i+1,false);
    if (left === null || right === null) continue;
    if (last < i) host.append(run.text.slice(last,i));
    const span = doc.createElement("span");
    span.className = "lc-optical";
    const advance = metric(metrics[1],left,0) + metric(metrics[2],right,metrics[0]);
    const key = advanceName(mark,weight);
    if (!required.has(key)) required.set(key,{mark,weight});
    span.style.letterSpacing = "calc(" + advance + "px - var(" + key + ", 1em))";
    span.textContent = mark;
    host.append(span);
    last = i+1;
  }
  if (last < run.text.length) host.append(run.text.slice(last));
}
const signature = new WeakMap<Node,string>();

function makeLine(doc: Document, line: SourceLine, required: Map<string,FontMetric>) {
  const element = doc.createElement("div");
  element.className = "lc-line";
  let offset = 0;
  for (const run of line.runs) { addRun(element,run,line.source,offset,required); offset += run.text.length; }
  if (!line.source) element.append(doc.createElement("br"));
  signature.set(element,line.signature);
  return element;
}

// Retain untouched DOM on both sides of the edit, including when lines are
// inserted near the top of a large document. The edit owner restores selection
// only when its native anchor/focus would otherwise be detached.
export function renderCodeDocument(editor: HTMLElement, text: string, language: CodeLanguage) {
  const previous = documents.get(editor);
  const lines = sourceLines(text,language,previous?.language === language ? previous.lines : []);
  documents.set(editor,{language,lines});
  const children = Array.from(editor.childNodes);
  const matches = (child: Node, line: SourceLine) =>
    signature.get(child) === line.signature && child.textContent === line.source;
  let first = 0;
  while (first < lines.length && first < children.length && matches(children[first],lines[first])) first++;
  let oldEnd = children.length, newEnd = lines.length;
  while (first < oldEnd && first < newEnd && matches(children[oldEnd-1],lines[newEnd-1])) { oldEnd--;newEnd--; }
  if (first < newEnd || first < oldEnd) {
    const next = children[oldEnd] ?? null;
    for (let i=first;i<oldEnd;i++) children[i].remove();
    const added = editor.ownerDocument.createDocumentFragment();
    let required = usedFaces.get(editor);
    if (!required) { required = new Map(); usedFaces.set(editor,required); }
    for (let i=first;i<newEnd;i++) added.append(makeLine(editor.ownerDocument,lines[i],required));
    editor.insertBefore(added,next);
    // A browser line split/merge may already have changed the DOM count.
    // Skip the suffix only when its source and DOM ranks both stayed fixed.
    const numberUntil = previous?.lines.length===lines.length && oldEnd===newEnd ? newEnd : lines.length;
    for (let i=first;i<numberUntil;i++) {
      const line = editor.children[i] as HTMLElement;
      if (line.dataset.number !== String(i+1)) line.dataset.number = String(i+1);
    }
  }
  return lines.length;
}
