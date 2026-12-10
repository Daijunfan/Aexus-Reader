use super::{ReadingBlock,ReadingRun};
use anyhow::{ensure,Context,Result};
use quick_xml::events::{BytesStart,Event};
use quick_xml::Reader;
use std::collections::HashMap;
use std::fs::File;
use std::io::Read;
use std::path::Path;
use zip::ZipArchive;

type Archive=ZipArchive<File>;
#[derive(Default)]
struct Node {name:String, attrs:HashMap<String,String>, text:String, children:Vec<Node>}
impl Node {
    fn new(e:&BytesStart<'_>)->Result<Self>{
        let mut attrs=HashMap::new();
        for a in e.attributes(){let a=a?;attrs.insert(std::str::from_utf8(a.key.as_ref())?.to_owned(),a.unescape_value()?.into_owned());}
        Ok(Self{name:std::str::from_utf8(e.local_name().as_ref())?.to_owned(),attrs,..Default::default()})
    }
    fn attr(&self,n:&str)->Option<&str>{self.attrs.get(n).map(String::as_str)}
    fn all<'a>(&'a self,name:&str,out:&mut Vec<&'a Node>){if self.name==name{out.push(self);}for c in &self.children{c.all(name,out);}}
    fn list(&self,name:&str)->Vec<&Node>{let mut out=vec![];self.all(name,&mut out);out}
    fn value(&self,name:&str)->String{self.list(name).into_iter().map(|n|n.text.as_str()).collect()}
}
fn tree(data:&[u8])->Result<Node>{
    let xml=if let Some(raw)=data.strip_prefix(&[0xff,0xfe]).or_else(||data.strip_prefix(&[0xfe,0xff])){
        ensure!(raw.len()%2==0,"truncated XML");String::from_utf16(&raw.chunks_exact(2).map(|p|if data[0]==255{u16::from_le_bytes([p[0],p[1]])}else{u16::from_be_bytes([p[0],p[1]])}).collect::<Vec<_>>())?
    }else{std::str::from_utf8(data)?.to_owned()};
    let mut r=Reader::from_str(&xml);let mut stack=vec![Node::default()];
    loop {match r.read_event()?{
        Event::Start(e)=>{ensure!(stack.len()<256,"Open XML nesting is too deep");stack.push(Node::new(&e)?);}
        Event::Empty(e)=>stack.last_mut().context("invalid XML")?.children.push(Node::new(&e)?),
        Event::End(_)=>{ensure!(stack.len()>1,"unbalanced XML closing tag");let child=stack.pop().unwrap();stack.last_mut().unwrap().children.push(child);}
        Event::Text(t)=>stack.last_mut().unwrap().text.push_str(&t.unescape()?),
        Event::CData(t)=>stack.last_mut().unwrap().text.push_str(std::str::from_utf8(t.as_ref())?),
        Event::Eof=>break,_=>{}
    }}
    ensure!(stack.len()==1,"unterminated Open XML element");Ok(stack.pop().unwrap())
}
pub(super) fn iwork_xml(bytes:&[u8])->Result<Vec<ReadingBlock>>{
    let tree=tree(bytes)?;
    fn collect(n:&Node,lines:&mut Vec<String>){
        let s=n.text.trim();if !s.is_empty(){lines.push(s.to_owned());}
        for c in &n.children{collect(c,lines);}
    }
    let mut lines=vec![];collect(&tree,&mut lines);
    ensure!(!lines.is_empty(),"iWork XML has no readable text");Ok(vec![ReadingBlock::Text(lines.join("\n"))])
}
fn entry(ar:&mut Archive,name:&str)->Result<Vec<u8>>{
    let entry=ar.by_name(name).with_context(||format!("missing package member {name}"))?;
    const LIMIT:u64=64*1024*1024;ensure!(entry.size()<=LIMIT,"package part {name} exceeds 64 MiB");
    let mut bytes=vec![];entry.take(LIMIT+1).read_to_end(&mut bytes)?;ensure!(bytes.len() as u64<=LIMIT,"oversized package part {name}");Ok(bytes)
}
fn member(ar:&mut Archive,name:&str)->Result<Node>{tree(&entry(ar,name)?)}
fn resolve(part:&str,target:&str)->Option<String>{
    if target.contains(':')||target.contains('\\'){return None;}
    let base=part.rsplit_once('/').map_or("",|(d,_)|d);
    let mut seg:Vec<String>=if target.starts_with('/')||base.is_empty(){vec![]}else{base.split('/').map(str::to_owned).collect()};
    for s in target.split('/') {match s{""|"."=>{},".."=>{seg.pop()?;},_=>seg.push(s.to_owned())}}
    Some(seg.join("/"))
}
fn rels(ar:&mut Archive,part:&str)->Result<HashMap<String,String>>{
    let (dir,file)=part.rsplit_once('/').unwrap_or(("",part));let name=format!("{dir}/_rels/{file}.rels");
    let mut out=HashMap::new();if ar.index_for_name(&name).is_none(){return Ok(out);}
    for r in member(ar,&name)?.list("Relationship"){
        if r.attr("TargetMode").is_some_and(|s|s.eq_ignore_ascii_case("External")){continue;}
        if let (Some(id),Some(t))=(r.attr("Id"),r.attr("Target").and_then(|s|resolve(part,s))){out.insert(id.to_owned(),t);}
    }Ok(out)
}
fn image_node(n:&Node,ar:&mut Archive,rels:&HashMap<String,String>)->Option<ReadingBlock>{
    let name=rels.get(n.attr("r:embed").or_else(||n.attr("r:id"))?)?;
    image::load_from_memory(&entry(ar,name).ok()?).ok().map(ReadingBlock::Image)
}
fn flag(n:&Node,name:&str)->bool{n.list(name).first().is_some_and(|s|!matches!(s.attr("w:val"),Some("0"|"false"|"off")))}
#[derive(Clone, Copy)]
struct RunStyle { bold: bool, italic: bool, size: f64 }

fn word_nodes(n:&Node,style:RunStyle,ar:&mut Archive,rels:&HashMap<String,String>,runs:&mut Vec<ReadingRun>,out:&mut Vec<ReadingBlock>){
    let RunStyle { mut bold, mut italic, mut size } = style;
    if n.name=="r"{if let Some(props)=n.children.iter().find(|c|c.name=="rPr"){
        bold |= flag(props,"b"); italic |= flag(props,"i");
        if let Some(v)=props.list("sz").first().and_then(|c|c.attr("w:val")).and_then(|s|s.parse::<f64>().ok()){size=(v/2.).clamp(6.,72.);}
    }}
    let text=match n.name.as_str(){"t"=>Some(n.text.as_str()),"tab"=>Some("\t"),"br"|"cr"=>Some("\n"),_=>None};
    if let Some(text)=text{runs.push(ReadingRun{text:text.to_owned(),bold,italic,size,code:false});return;}
    if matches!(n.name.as_str(),"blip"|"imagedata"){if let Some(img)=image_node(n,ar,rels){
        if !runs.is_empty(){out.push(ReadingBlock::Rich(std::mem::take(runs)));}out.push(img);
    }return;}
    if n.name!="del"{for c in &n.children{word_nodes(c,RunStyle { bold, italic, size },ar,rels,runs,out);}}
}
fn docx(ar:&mut Archive)->Result<Vec<ReadingBlock>>{
    let part="word/document.xml";let doc=member(ar,part)?;let rel=rels(ar,part)?;let mut out=vec![];
    for p in doc.list("p"){
        let heading=p.list("pStyle").first().and_then(|c|c.attr("w:val")).unwrap_or("").to_ascii_lowercase();
        let size=match heading.as_str(){"title"|"heading1"=>24.,"heading2"=>20.,s if s.starts_with("heading")=>16.,_=>12.};
        let mut runs=vec![];word_nodes(p,RunStyle { bold: size>12., italic: false, size },ar,&rel,&mut runs,&mut out);
        if !runs.is_empty(){out.push(ReadingBlock::Rich(runs));}
    }Ok(out)
}
fn fallback(ar:&Archive,dir:&str,prefix:&str)->Vec<(String,String)>{
    let mut parts:Vec<_>=ar.file_names().filter_map(|n|n.strip_prefix(dir)?.strip_prefix(prefix)?.strip_suffix(".xml")?.parse::<usize>().ok().map(|i|(i,n.to_owned()))).collect();
    parts.sort_by_key(|v|v.0);parts.into_iter().map(|(n,p)|(format!("{prefix} {n}"),p)).collect()
}
fn indexed(ar:&mut Archive,part:&str,element:&str,dir:&str,prefix:&str)->Result<Vec<(String,String)>>{
    if ar.index_for_name(part).is_some(){
        let index=member(ar,part)?;let rel=rels(ar,part)?;let mut parts=vec![];
        for n in index.list(element){
            if let Some(target)=n.attr("r:id").and_then(|id|rel.get(id)){
                let name=n.attr("name").map(str::to_owned).unwrap_or_else(||format!("{prefix} {}",parts.len()+1));
                parts.push((name,target.clone()));
            }
        }
        if !parts.is_empty(){return Ok(parts);}
    }
    Ok(fallback(ar,dir,prefix))
}
fn pptx(ar:&mut Archive)->Result<Vec<ReadingBlock>>{
    let parts=indexed(ar,"ppt/presentation.xml","sldId","ppt/slides/","slide")?;let mut out=vec![];
    for (_,part) in parts{
        let slide=member(ar,&part)?;let rel=rels(ar,&part)?;
        for p in slide.list("p"){
            let mut runs=vec![];
            for r in &p.children{
                if r.name=="br"{runs.push(ReadingRun::body("\n".to_owned()));continue;}
                if !matches!(r.name.as_str(),"r"|"fld"){continue;}
                let props=r.children.iter().find(|c|c.name=="rPr");
                let size=props.and_then(|pr|pr.attr("sz")).and_then(|s|s.parse::<f64>().ok()).map_or(12.,|n|(n/100.).clamp(8.,42.));
                runs.push(ReadingRun{text:r.value("t"),size,bold:props.and_then(|p|p.attr("b"))==Some("1"),italic:props.and_then(|p|p.attr("i"))==Some("1"),code:false});
            }
            if runs.is_empty(){let txt=p.value("t");if !txt.is_empty(){runs.push(ReadingRun::body(txt));}}
            if !runs.is_empty(){out.push(ReadingBlock::Rich(runs));}
        }
        for img in slide.list("blip"){if let Some(block)=image_node(img,ar,&rel){out.push(block);}}
        out.push(ReadingBlock::Break);
    }Ok(out)
}
fn column(s:&str)->Option<usize>{
    let mut col=0usize;
    for c in s.bytes().take_while(u8::is_ascii_alphabetic){col=col.checked_mul(26)?.checked_add(usize::from(c.to_ascii_uppercase()-b'A'+1))?;}
    col.checked_sub(1).filter(|n|*n<16384)
}
fn xlsx(ar:&mut Archive)->Result<Vec<ReadingBlock>>{
    let shared=if ar.index_for_name("xl/sharedStrings.xml").is_some(){member(ar,"xl/sharedStrings.xml")?.list("si").into_iter().map(|n|n.value("t")).collect()}else{Vec::new()};
    let parts=indexed(ar,"xl/workbook.xml","sheet","xl/worksheets/","sheet")?;let mut out=vec![];
    for (name,part) in parts{
        let sheet=member(ar,&part)?;out.push(ReadingBlock::Rich(vec![ReadingRun{text:name,size:18.,bold:true,italic:false,code:false}]));
        for row in sheet.list("row"){
            let mut fields=Vec::<String>::new();
            for c in row.children.iter().filter(|c|c.name=="c"){
                let pos=c.attr("r").and_then(column).unwrap_or(fields.len());ensure!(pos<16384,"worksheet exceeds the column limit");
                let raw=c.value("v");let formula=c.value("f");
                let val=match c.attr("t"){
                    Some("s")=>shared.get(raw.trim().parse::<usize>()?).context("missing shared string")?.clone(),
                    Some("inlineStr")=>c.value("t"),Some("b")=>if raw=="1"{"TRUE"}else{"FALSE"}.to_owned(),
                    _ if raw.is_empty()&&!formula.is_empty()=>format!("={formula}"),_=>raw,
                };
                if fields.len()<=pos{fields.resize(pos+1,String::new());}fields[pos]=val;
            }
            if !fields.is_empty(){out.push(ReadingBlock::Text(fields.join("\t")));}
        }out.push(ReadingBlock::Break);
    }Ok(out)
}
pub(super) fn open_xml(path:&Path,ext:&str)->Result<Vec<ReadingBlock>>{
    let mut ar=ZipArchive::new(File::open(path)?)?;
    let blocks=match ext{"docx"=>docx(&mut ar)?,"pptx"=>pptx(&mut ar)?,_=>xlsx(&mut ar)?};
    ensure!(blocks.iter().any(|b|!matches!(b,ReadingBlock::Break)),"Open XML document contains no readable pages");
    Ok(blocks)
}
