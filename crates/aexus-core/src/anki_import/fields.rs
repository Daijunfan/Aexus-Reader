use aexus_review::cloze::{normalize_cloze_markup,parse_cloze_tokens};
use anyhow::Result;
use regex::{Captures,Regex};
use std::collections::BTreeMap;

pub(super) struct Note {
    pub(super) title:String,
    pub(super) prompt:String,
    pub(super) answer:String,
    pub(super) markup:String,
    pub(super) cloze:bool,
    pub(super) color:i32,
    pub(super) tags:Vec<String>,
    pub(super) images:Vec<String>,
}

pub(super) fn preview(markup:&str,target:Option<usize>,reveal:bool)->String {
    let tokens=parse_cloze_tokens(markup);
    let target=target.filter(|wanted|tokens.iter().any(|t|t.index==*wanted));
    let mut out=String::new();
    let mut end=0;
    for token in tokens {
        out.push_str(&markup[end..token.start]);
        if reveal || target.is_some_and(|group|group!=token.index) { out.push_str(&token.answer); }
        else {
            out.push('[');
            out.push_str(token.hint.as_deref().unwrap_or("…"));
            out.push(']');
        }
        end=token.end;
    }
    out.push_str(&markup[end..]);
    out
}

pub(super) struct Fields {
    line_breaks:Regex, tags:Regex, entities:Regex, inline_math:Regex, block_math:Regex,
    title:Regex, cloze:Regex, citation:Regex, bold_prefix:Regex, image:Regex, swatch:Regex,
}

impl Fields {
    pub(super) fn new()->Result<Self>{
        let div=|class:&str| Regex::new(&format!(r#"(?is)<div\b[^>]*\bclass\s*=\s*["'][^"']*\b{class}\b[^"']*["'][^>]*>(.*?)</div\s*>"#));
        Ok(Self{
            line_breaks:Regex::new(r"(?i)<br\s*/?>|</(?:div|p)\s*>")?,
            tags:Regex::new(r"(?s)</?[a-zA-Z][^>]*>|<!--.*?-->")?,
            entities:Regex::new(r"&(#(?:[xX][0-9A-Fa-f]+|[0-9]+)|[a-zA-Z]+);")?,
            inline_math:Regex::new(r"(?s)\\\((.*?)\\\)")?,
            block_math:Regex::new(r"(?s)\\\[(.*?)\\\]")?,
            title:div("mn-title")?,cloze:div("mn-cloze-body")?,citation:div("mn-source")?,
            bold_prefix:Regex::new(r"(?is)^\s*<b>(.*?)</b>\s*(?:<br\s*/?>)?")?,
            image:Regex::new(r#"(?is)<img\b[^>]*?\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'<>]+))"#)?,
            swatch:Regex::new(r"(?i)border-left-color\s*:\s*(#[0-9a-f]{6})")?,
        })
    }

    fn entities(&self,source:&str)->String{
        self.entities.replace_all(source,|c:&Captures<'_>| {
            let name=&c[1];
            let value=match name {
                "nbsp"=>Some(' '),"amp"=>Some('&'),"lt"=>Some('<'),"gt"=>Some('>'),"quot"=>Some('"'),"apos"=>Some('\''),
                _ if name.starts_with("#x") || name.starts_with("#X") => u32::from_str_radix(&name[2..],16).ok().and_then(char::from_u32),
                _ => name.strip_prefix('#').and_then(|v|v.parse::<u32>().ok()).and_then(char::from_u32),
            };
            value.map(|v|v.to_string()).unwrap_or_else(||c[0].to_owned())
        }).into_owned()
    }

    fn plain(&self,html:&str)->String{
        let lines=self.line_breaks.replace_all(html,"\n");
        let source=self.tags.replace_all(&lines,"");
        let source=self.block_math.replace_all(&source,|c:&Captures<'_>|format!("{0}{1}{0}","$$",&c[1]));
        let source=self.inline_math.replace_all(&source,|c:&Captures<'_>|format!("{0}{1}{0}","$",&c[1]));
        self.entities(&source).trim().to_owned()
    }

    pub(super) fn decode(&self,raw:&str,raw_tags:&str,cloze_model:bool,own_model:bool,index:usize,media:&BTreeMap<String,String>)->Note{
        let mut fields=raw.split('\u{1f}');
        let front=fields.next().unwrap_or("");
        let back=fields.next().unwrap_or("");
        let own_title=own_model.then(||self.bold_prefix.captures(front)).flatten();
        let main=own_title.as_ref().and_then(|c|c.get(0)).map(|matched|&front[matched.end()..]).unwrap_or(front);
        let stripped=self.plain(main);
        let raw_back=self.plain(&self.citation.replace_all(back,""));
        let answer=raw_back.lines().filter(|s|!s.trim_start().starts_with("📖 ")).collect::<Vec<_>>().join("\n");
        let answer=answer.trim().to_owned();
        let cloze=cloze_model || !parse_cloze_tokens(&stripped).is_empty();
        let markup=if cloze {
            let body=self.cloze.captures(front).map(|c|self.plain(&c[1])).filter(|s|!s.is_empty()).unwrap_or_else(||stripped.clone());
            normalize_cloze_markup(&body)
        } else {String::new()};
        let mut prompt=if cloze {preview(&markup,None,false)} else {stripped};
        let title=self.title.captures(front).map(|c|self.plain(&c[1]))
            .or_else(||own_title.as_ref().map(|c|self.plain(&c[1]))).filter(|s|!s.is_empty()).unwrap_or_else(|| {
                let first=prompt.lines().next().unwrap_or("");
                if first.is_empty() {format!("{} #{}",if cloze {"重点填空"}else{"卡片"},index+1)}
                else if cloze && first.chars().count()>48 { format!("{}…",first.chars().take(48).collect::<String>()) }
                else {first.to_owned()}
            });
        if prompt.is_empty() { prompt=title.clone(); }
        let answer=if cloze {
            let plain=preview(&markup,None,true);
            if !plain.is_empty() && !answer.is_empty() && plain!=answer {format!("{plain}\n\n{answer}")}
            else if answer.is_empty() {plain} else {answer}
        } else {answer};
        let mut images=Vec::new();
        for html in [front,back] {
            for c in self.image.captures_iter(html) {
                if let Some(name)=c.get(1).or_else(||c.get(2)).or_else(||c.get(3)) {
                    if let Some(path)=media.get(&self.entities(name.as_str())) {
                        if !images.contains(path) { images.push(path.clone()); }
                    }
                }
            }
        }
        let color=self.swatch.captures(front).and_then(|c|crate::highlight_palette().iter().find(|p|p.card_header.eq_ignore_ascii_case(&c[1])).map(|p|p.index))
            .unwrap_or((index%6) as i32);
        let tags=raw_tags.split_whitespace().map(|s|s.trim_matches('#')).filter(|s|!s.is_empty()).map(str::to_owned).collect();
        Note{title,prompt,answer,markup,cloze,color,tags,images}
    }
}
