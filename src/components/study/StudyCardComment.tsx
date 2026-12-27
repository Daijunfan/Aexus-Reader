import { useLayoutEffect, useRef, type ReactNode } from "react";
import type { CommentBlock } from "../../types/aexus";
import { useText } from "../../store/i18n";
import { NoteResource } from "../reader/NoteResource";
import { snippets } from "./StudyCardActions";
import { StudyCardGlyph } from "./StudyCardGlyph";
import { StudyCardProse } from "./StudyCardProse";
import { hasRichMarkdownMarkup } from "../review/ReviewContent";
import { CardExcerpt } from "./StudyCardSources";

interface Props {
  block: CommentBlock;
  text: string;
  editing: boolean;
  busy: boolean;
  recall: boolean;
  menuOpen: boolean;
  drawing?: ReactNode;
  edit: () => void;
  done: () => void;
  remove: () => void;
  change: (text: string) => void;
  menu: (anchor: HTMLElement, point?: {x:number;y:number}) => void;
}

/** A real comment row: edit controls occupy their own line above its content. */
export function StudyCardComment({block,text,editing,busy,recall,menuOpen,drawing,edit,done,remove,change,menu}:Props) {
  const t=useText(),row=useRef<HTMLElement>(null);
  const textKind=block.kind!=="latex"&&block.kind!=="image"&&block.kind!=="drawing";
  const label=textKind?t("批注","Comment"):block.kind==="latex"?t("公式","Formula"):block.kind==="image"?t("图片","Image"):t("手绘","Drawing");
  useLayoutEffect(()=>{
    if(!editing)return;
    const frame=requestAnimationFrame(()=>row.current?.querySelector<HTMLInputElement|HTMLTextAreaElement>("input,textarea")?.focus({preventScroll:true}));
    return()=>cancelAnimationFrame(frame);
  },[editing]);
  return <article ref={row} className="study-card-comment" data-comment-id={block.id}
    tabIndex={block.kind==="image"||block.kind==="drawing"?0:-1}
    onContextMenu={event=>{
      if(busy||(event.target instanceof Element&&event.target.closest("input,textarea")))return;
      event.preventDefault();
      const rect=event.currentTarget.getBoundingClientRect();
      menu(event.currentTarget,event.clientX||event.clientY?{x:event.clientX,y:event.clientY}:{x:rect.left+12,y:rect.top+8});
    }}>
    {editing&&<header className="study-card-comment-head">
      <small>{label}</small><span className="study-card-spacer"/>
      {(textKind||block.kind==="latex")&&<button type="button" className="study-card-comment-done" disabled={busy} onClick={done}>{t("完成","Done")}</button>}
      <button type="button" className="study-card-comment-more" data-card-trigger="comment-actions" data-comment-id={block.id}
        aria-label={t("批注操作","Comment actions")} title={t("批注操作","Comment actions")} aria-expanded={menuOpen} disabled={busy}
        onClick={event=>menu(event.currentTarget)}><StudyCardGlyph kind="ellipsis" size={11.5} lineWidth={1.38}/></button>
      <button type="button" className="study-card-comment-delete" aria-label={t("删除此条批注","Delete comment")}
        title={t("删除此条批注","Delete comment")} disabled={busy} onClick={remove}><StudyCardGlyph kind="close" size={9.5} lineWidth={1.35}/></button>
    </header>}
    {textKind&&(editing||!text.trim()?<>
      <textarea className="study-card-comment-input" aria-label={t("编辑批注","Edit comment")} disabled={busy}
        value={text} onChange={event=>change(event.target.value)}/>
      {hasRichMarkdownMarkup(text)&&<div className="study-card-comment-preview"><CardExcerpt text={text}/></div>}
    </>:<StudyCardProse label={t("编辑批注","Edit comment")} disabled={busy} edit={edit} recall={recall}><CardExcerpt text={text} recall={recall}/></StudyCardProse>)}
    {block.kind==="latex"&&<div className="study-card-comment-formula">
      {(editing||!text.trim())&&<>
        <div className="study-card-comment-snippets">{snippets.map(([cn,en,value])=><button type="button" key={cn} disabled={busy}
          onClick={()=>change(text+(text?" ":"")+value)}>{t(cn,en)}</button>)}</div>
        <input className="study-card-formula-input" aria-label={t("编辑公式","Edit formula")} disabled={busy} value={text}
          placeholder={t("输入 LaTeX 公式…","Enter a LaTeX formula…")} onChange={event=>change(event.target.value)}/>
      </>}
      {!!text.trim()&&<StudyCardProse label={t("编辑公式","Edit formula")} disabled={busy} edit={edit} recall={recall}>
        <CardExcerpt text={"$$"+text+"$$"} recall={recall}/></StudyCardProse>}
    </div>}
    {block.kind==="image"&&<>
      <NoteResource block={block}/>
      {(!!text||editing)&&<input className="study-card-image-caption" aria-label={t("图片备注","Image caption")} disabled={busy} value={text}
        placeholder={t("图片备注（可选）…","Image caption (optional)…")} onChange={event=>change(event.target.value)}/>}
    </>}
    {block.kind==="drawing"&&drawing}
  </article>;
}
