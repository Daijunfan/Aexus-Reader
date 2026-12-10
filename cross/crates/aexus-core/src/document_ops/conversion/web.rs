use super::{ReadingBlock,ReadingRun};
use anyhow::{ensure,Context,Result};
use base64::Engine;
use regex::Regex;
use std::collections::HashMap;
use std::path::Path;

fn entities(text:&str)->String {
    let mut text=text.to_owned();
    for (name,char_) in [("&nbsp;"," "),("&ndash;","–"),("&mdash;","—"),("&hellip;","…"),("&copy;","©"),("&rsquo;","’"),("&lsquo;","‘"),("&ldquo;","“"),("&rdquo;","”"),("&bull;","•")] {text=text.replace(name,char_);}
    // A literal ampersand in ordinary HTML must not suppress the remaining entities.
    let mut out=String::new();let mut rest=text.as_str();
    while let Some(start)=rest.find('&') {
        out.push_str(&rest[..start]);rest=&rest[start..];
        if let Some(end)=rest.find(';').filter(|i|*i<20) {
            if let Ok(decoded)=quick_xml::escape::unescape(&rest[..=end]) {
                out.push_str(&decoded);rest=&rest[end+1..];continue;
            }
        }
        out.push('&');rest=&rest[1..];
    }
    out.push_str(rest);out
}

fn attr(tag:&str,key:&str,attrs:&Regex)->Option<String> {
    attrs.captures_iter(tag).find_map(|c|{
        c.get(1)?.as_str().eq_ignore_ascii_case(key).then(||entities((2..=4).find_map(|i|c.get(i)).map_or("",|s|s.as_str())))
    })
}

fn archived_url(base:&str,src:&str)->String {
    if src.contains("://") || src.starts_with("data:") {return src.to_owned();}
    if let Some((scheme,rest))=base.split_once("://") {
        let host=rest.split('/').next().unwrap_or(rest);
        if src.starts_with("//"){return format!("{scheme}:{src}");}
        let path=if src.starts_with('/') {src.to_owned()} else {
            let path=rest.strip_prefix(host).unwrap_or("");
            format!("{}/{}",path.rsplit_once('/').map_or("",|(p,_)|p),src)
        };
        let mut parts=vec![];
        for part in path.split('/') {match part {""|"."=>{},".."=>{parts.pop();},_=>parts.push(part)}}
        return format!("{scheme}://{host}/{}",parts.join("/"));
    }
    src.to_owned()
}

fn local_image(src:&str,dir:Option<&Path>,base:&str,saved:&HashMap<String,Vec<u8>>)->Option<image::DynamicImage> {
    if let Some((meta,payload))=src.split_once(',').filter(|(meta,_)|meta.to_ascii_lowercase().starts_with("data:image/")) {
        if meta.to_ascii_lowercase().ends_with(";base64"){
            let bytes=base64::engine::general_purpose::STANDARD.decode(payload.split_whitespace().collect::<String>()).ok()?;
            return image::load_from_memory(&bytes).ok();
        }
        return None;
    }
    if let Some(bytes)=saved.get(src).or_else(||saved.get(&archived_url(base,src))) {return image::load_from_memory(bytes).ok();}
    let dir=dir?.canonicalize().ok()?;
    if src.contains(':') || src.starts_with("//") || src.starts_with('\\') {return None;}
    let part=src.split(['?','#']).next()?;
    let mut bytes=vec![];let mut it=part.bytes();
    while let Some(byte)=it.next() {
        if byte==b'%' {let h=char::from(it.next()?).to_digit(16)?;let l=char::from(it.next()?).to_digit(16)?;bytes.push((16*h+l) as u8);}else{bytes.push(byte);}
    }
    let path=dir.join(String::from_utf8(bytes).ok()?).canonicalize().ok()?;
    if !path.starts_with(&dir) || !path.is_file(){return None;}
    super::providers::read_image(&path).ok()
}
fn flush(runs:&mut Vec<ReadingRun>,out:&mut Vec<ReadingBlock>) {
    if runs.iter().any(|r|!r.text.trim().is_empty()) {out.push(ReadingBlock::Rich(std::mem::take(runs)));}
    else {runs.clear();}
}
fn hidden(s:&str)->bool {matches!(s,"head"|"script"|"style"|"iframe"|"noscript"|"object"|"embed"|"template")}
fn block(s:&str)->bool {matches!(s,"p"|"div"|"section"|"article"|"h1"|"h2"|"h3"|"h4"|"h5"|"h6"|"li"|"tr"|"pre"|"blockquote"|"figure"|"figcaption"|"header"|"footer")}
fn push(text:&str,stack:&[String],runs:&mut Vec<ReadingRun>) {
    if text.is_empty() || stack.iter().any(|s|hidden(s)){return;}
    let has=|name:&str|stack.iter().any(|s|s==name);
    let raw=entities(text);
    let mut text=String::new();let mut last_space=runs.last().is_none_or(|r|r.text.ends_with(char::is_whitespace));
    if has("pre") {text=raw;}else{
        for c in raw.chars(){if c.is_whitespace(){if !last_space{text.push(' ');}last_space=true;}else{text.push(c);last_space=false;}}
    }
    let heading=stack.iter().filter_map(|s|match s.as_str(){"h1"=>Some(24.),"h2"=>Some(20.),"h3"=>Some(17.),"h4"|"h5"|"h6"=>Some(15.),_=>None}).next_back();
    if !text.is_empty(){runs.push(ReadingRun{text,size:heading.unwrap_or(12.),bold:heading.is_some()||has("strong")||has("b")||has("th"),italic:has("i")||has("em"),code:has("code")||has("pre")});}
}
pub(super) fn html(text:&str,dir:Option<&Path>,base:&str,resources:&HashMap<String,Vec<u8>>)->Result<Vec<ReadingBlock>> {
    let tags=Regex::new(r#"(?is)<!--.*?-->|<![^>]*>|</?[a-z][a-z0-9:-]*(?:[^'">]|'[^']*'|"[^"]*")*>"#)?;
    let attrs=Regex::new(r#"(?is)\s+([a-z_:][\w:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#)?;
    let mut stack=Vec::<String>::new();let mut runs=vec![];let mut out=vec![];let mut last=0;
    for m in tags.find_iter(text) {
        push(&text[last..m.start()],&stack,&mut runs);last=m.end();let tag=m.as_str();
        if tag.starts_with("<!"){continue;}
        let close=tag.starts_with("</");let name=tag[if close{2}else{1}..].split(|c:char|c.is_whitespace()||c=='>'||c=='/').next().unwrap_or("").to_ascii_lowercase();
        if close{
            if !stack.iter().any(|s|hidden(s)) && block(&name){flush(&mut runs,&mut out);}
            if let Some(i)=stack.iter().rposition(|s|s==&name){stack.truncate(i);}
            continue;
        }
        let visible=!stack.iter().any(|s|hidden(s));
        if visible{
            if block(&name){flush(&mut runs,&mut out);}
            match name.as_str() {
                "img"=>{if let Some(img)=attr(tag,"src",&attrs).and_then(|s|local_image(&s,dir,base,resources)){
                    flush(&mut runs,&mut out);out.push(ReadingBlock::Image(img));
                }else if let Some(alt)=attr(tag,"alt",&attrs){push(&alt,&stack,&mut runs);}}
                "li"=>runs.push(ReadingRun::body("• ".to_owned())),
                "td"|"th" if !runs.is_empty()=>runs.push(ReadingRun::body("\t".to_owned())),
                "br"=>runs.push(ReadingRun::body("\n".to_owned())),
                _=>{}
            }
        }
        if !tag.ends_with("/>") && !matches!(name.as_str(),"br"|"img"|"base"|"meta"|"link"|"hr"|"input"|"area"|"source"|"wbr"|"embed"|"col"|"track"|"param") {
            ensure!(stack.len()<1024,"HTML nesting exceeds 1024 elements");stack.push(name);
        }
    }
    push(&text[last..],&stack,&mut runs);flush(&mut runs,&mut out);
    ensure!(!out.is_empty(),"HTML contains no readable text or local images");Ok(out)
}
pub(super) fn html_file(path:&Path)->Result<Vec<ReadingBlock>> {
    html(&super::text_source(path,"txt")?,path.parent(),"",&HashMap::new())
}
pub(super) fn webarchive(path:&Path)->Result<Vec<ReadingBlock>> {
    let plist=plist::Value::from_file(path)?;
    let obj=plist.as_dictionary().context("invalid WebArchive dictionary")?;
    let main=obj.get("WebMainResource").and_then(plist::Value::as_dictionary).context("missing WebMainResource")?;
    let data=main.get("WebResourceData").and_then(plist::Value::as_data).context("missing WebArchive main resource bytes")?;
    let base=main.get("WebResourceURL").and_then(plist::Value::as_string).unwrap_or("");
    let mut resources=HashMap::new();
    if let Some(entries)=obj.get("WebSubresources").and_then(plist::Value::as_array){
        for entry in entries.iter().filter_map(plist::Value::as_dictionary){
            if let (Some(url),Some(bytes))=(entry.get("WebResourceURL").and_then(plist::Value::as_string),entry.get("WebResourceData").and_then(plist::Value::as_data)) {resources.insert(url.to_owned(),bytes.to_vec());}
        }
    }
    let encoding=main.get("WebResourceTextEncodingName").and_then(plist::Value::as_string).unwrap_or("");
    let body=if data.starts_with(&[0xff,0xfe])||data.starts_with(&[0xfe,0xff])||encoding.to_ascii_lowercase().starts_with("utf-16"){
        let le=data.starts_with(&[0xff,0xfe])||(!data.starts_with(&[0xfe,0xff])&&!encoding.eq_ignore_ascii_case("utf-16be"));
        let raw=data.strip_prefix(&[0xff,0xfe]).or_else(||data.strip_prefix(&[0xfe,0xff])).unwrap_or(data);
        ensure!(raw.len()%2==0,"truncated UTF-16 WebArchive");
        String::from_utf16(&raw.chunks_exact(2).map(|pair|if le{u16::from_le_bytes([pair[0],pair[1]])}else{u16::from_be_bytes([pair[0],pair[1]])}).collect::<Vec<_>>())?
    }else{String::from_utf8_lossy(data).into_owned()};
    html(&body,None,base,&resources)
}
