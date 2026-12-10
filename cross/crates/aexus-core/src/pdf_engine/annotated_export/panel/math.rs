//! Device-independent math geometry in top-down logical points. Only the last drawing
//! step maps it to the PDF's bottom-up user space.
mod parser;

use super::super::page::{text_extents, text_width, Canvas, Color, Face};
use anyhow::{ensure, Result};
use parser::Node;
use std::fmt::Write as _;

#[derive(Clone)]
struct Glyph {
    text: String,
    x: f64,
    y: f64,
    size: f64,
    face: Face,
    negated: Option<char>,
}

#[derive(Clone)]
struct Rule {
    start: (f64, f64),
    end: (f64, f64),
    width: f64,
}

#[derive(Clone, Default)]
struct LayoutBox {
    width: f64,
    ascent: f64,
    descent: f64,
    glyphs: Vec<Glyph>,
    rules: Vec<Rule>,
}

impl LayoutBox {
    fn space(width: f64) -> Self { Self { width, ..Self::default() } }

    fn push(&mut self, child: Self, x: f64, y: f64) {
        self.ascent = self.ascent.max(child.ascent-y);
        self.descent = self.descent.max(child.descent+y);
        for mut glyph in child.glyphs {
            glyph.x += x;
            glyph.y += y;
            self.glyphs.push(glyph);
        }
        for mut rule in child.rules {
            rule.start.0 += x;
            rule.start.1 += y;
            rule.end.0 += x;
            rule.end.1 += y;
            self.rules.push(rule);
        }
    }

    fn rule(&mut self, start: (f64,f64), end: (f64,f64), width: f64) {
        self.ascent = self.ascent.max(-start.1.min(end.1)+width/2.);
        self.descent = self.descent.max(start.1.max(end.1)+width/2.);
        self.rules.push(Rule { start, end, width });
    }

    fn join(parts: impl IntoIterator<Item=Self>) -> Self {
        let mut result = Self::default();
        let mut x: f64 = 0.;
        for part in parts {
            let advance = part.width;
            if advance > 0. { result.width = result.width.max(x + advance); }
            result.push(part, x, 0.);
            x = (x + advance).max(0.);
        }
        result.width = result.width.max(x);
        result
    }
}

#[derive(Clone)]
pub(super) struct Formula {
    body: LayoutBox,
    inset: f64,
    scale: f64,
    height: f64,
}

pub(super) fn layout(tex: &str, size: f64, max_width: f64) -> Result<Formula> {
    ensure!(max_width.is_finite() && max_width > 0., "invalid available formula width");
    let size = if size.is_finite() { size.clamp(1.,256.) } else { 16. };
    let body = render(&parser::parse(tex), size, Face::MathItalic);
    if body.glyphs.is_empty() && body.rules.is_empty() {
        return Ok(Formula { body, inset: 0., scale: 1., height: 0. });
    }
    let inset = (size*0.04).max(1.);
    let width = (body.width.max(0.) + inset*2.).ceil();
    let scale = (max_width/width.max(1.)).min(1.);
    let height = (body.ascent+body.descent+inset*2.).ceil()*scale;
    ensure!(height.is_finite() && width.is_finite(), "formula geometry exceeds the printable area");
    Ok(Formula {body, inset, scale, height})
}

impl Formula {
    pub(super) fn height(&self) -> f64 { self.height }

    pub(super) fn draw(&self, c: &mut Canvas, x: f64, top: f64, color: Color) {
        let s = self.scale;
        let baseline = top - (self.body.ascent + self.inset)*s;
        let origin = x + self.inset*s;
        c.color(color, false);
        c.color(color, true);
        for glyph in &self.body.glyphs {
            let (gx, gy, size) = (origin+glyph.x*s, baseline-glyph.y*s, glyph.size*s);
            if let Some(symbol) = glyph.negated {
                // The available math faces have the base but no precomposed negated glyph.
                // ActualText gives this visible combination its original Unicode value on copy/search.
                let _ = writeln!(c.ops, "/Span <</ActualText <FEFF{:04X}>>> BDC", symbol as u32);
            }
            c.styled_text(gx,gy,size,&glyph.text,glyph.face);
            if glyph.negated.is_some() {
                let width=text_width(&glyph.text,size,glyph.face);
                c.width(size*0.055);
                c.line(&[(gx+width*0.18,gy-size*0.08),(gx+width*0.83,gy+size*0.69)]);
                c.ops.push_str("EMC\n");
            }
        }
        for rule in &self.body.rules {
            c.width(rule.width*s);
            c.line(&[(origin+rule.start.0*s, baseline-rule.start.1*s),
                     (origin+rule.end.0*s, baseline-rule.end.1*s)]);
        }
    }
}

fn text(value: &str, size: f64, face: Face) -> LayoutBox {
    if !value.chars().any(|c|matches!(c,'∉'|'≠')) { return text_run(value,size,face); }
    let mut parts=Vec::new();
    let mut start=0;
    for (offset,ch) in value.char_indices().filter(|(_,c)|matches!(*c,'∉'|'≠')) {
        if offset>start { parts.push(text_run(&value[start..offset],size,face)); }
        let mut atom=text_run(if ch=='∉' {"∈"} else {"="},size,face);
        if let Some(glyph)=atom.glyphs.first_mut() { glyph.negated=Some(ch); }
        atom.ascent=atom.ascent.max(size*0.72);
        atom.descent=atom.descent.max(size*0.11);
        parts.push(atom);
        start=offset+ch.len_utf8();
    }
    if start<value.len() { parts.push(text_run(&value[start..],size,face)); }
    LayoutBox::join(parts)
}

fn text_run(value: &str, size: f64, face: Face) -> LayoutBox {
    let width = text_width(value,size,face).max(0.);
    if value.chars().all(|c| c.is_whitespace() || c.is_control() || matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{fe00}'..='\u{fe0f}' | '\u{feff}')) {
        return LayoutBox::space(width);
    }
    let (ascent, descent) = text_extents(value,size,face);
    LayoutBox { width, ascent:ascent.max(0.), descent:descent.max(0.),
        glyphs:vec![Glyph {text:value.to_owned(), x:0., y:0., size, face, negated:None}], rules:Vec::new() }
}

fn upright(face: Face) -> Face {
    if matches!(face,Face::MathItalic) { Face::Math } else { face }
}

fn limits_base(node: &Node, size: f64, face: Face) -> (LayoutBox,f64) {
    match node {
        Node::Function(name) => (text(name,size,upright(face)), size*0.12),
        Node::Styled(child, style) => limits_base(child,size,*style),
        Node::Sequence(parts) if parts.len()==1 => limits_base(&parts[0],size,face),
        _ => (render(node,size,face),0.),
    }
}

fn render(node: &Node, size: f64, face: Face) -> LayoutBox {
    match node {
        Node::Empty => LayoutBox::default(),
        Node::Space(em) => LayoutBox::space(size*em),
        Node::Text(value,is_upright) => text(value,size,if *is_upright { upright(face) } else { face }),
        Node::Op(value) => {
            let operator_face = if matches!(face,Face::MathBold) { Face::MathBold } else { Face::Math };
            LayoutBox::join([LayoutBox::space(size*0.17),text(value,size,operator_face),LayoutBox::space(size*0.17)])
        }
        Node::Large(value) => text(value,size*1.3,Face::Math),
        Node::Function(name) => LayoutBox::join([text(name,size,upright(face)),LayoutBox::space(size*0.12)]),
        Node::Sequence(children) => LayoutBox::join(children.iter().map(|n|render(n,size,face))),
        Node::Styled(child, style) => render(child,size,*style),
        Node::Fraction(top,bottom) => {
            let small = (size*0.86).max(1.);
            fraction(render(top,small,face),render(bottom,small,face),size)
        }
        Node::Root(body,degree) => {
            let degree = degree.as_deref().map(|n|render(n,(size*0.55).max(1.),face));
            radical(render(body,size,face),degree,size)
        }
        Node::Scripts{base,lower,upper,limits} => {
            let (main,trailing) = if *limits { limits_base(base,size,face) } else { (render(base,size,face),0.) };
            let small = (size*0.68).max(1.);
            let lower = lower.as_deref().map(|n|render(n,small,face));
            let upper = upper.as_deref().map(|n|render(n,small,face));
            scripts(main,lower,upper,*limits,trailing,size)
        }
        Node::Accent(child,kind) => accent(render(child,size,face),kind,size),
        Node::Delimited(left,child,right) => delimiters(left,render(child,size,face),right,size),
    }
}

fn fraction(top: LayoutBox, bottom: LayoutBox, size: f64) -> LayoutBox {
    let padding = size*0.18;
    let gap = (size*0.14).max(1.);
    let thickness = (size*0.055).max(0.55);
    let width = top.width.max(bottom.width) + 2.*padding;
    let axis = -size*0.25;
    let mut result = LayoutBox::space(width);
    let (top_x, top_y) = ((width-top.width)/2., axis-gap-thickness/2.-top.descent);
    let (bottom_x, bottom_y) = ((width-bottom.width)/2., axis+gap+thickness/2.+bottom.ascent);
    result.push(top,top_x,top_y);
    result.push(bottom,bottom_x,bottom_y);
    result.rule((padding*0.3,axis),(width-padding*0.3,axis),thickness);
    result
}

fn radical(body: LayoutBox, degree: Option<LayoutBox>, size: f64) -> LayoutBox {
    let index_width = degree.as_ref().map_or(0.,|index|index.width);
    let hook_width = (size*0.75).max(index_width*0.7 + size*0.3);
    let thickness = (size*0.055).max(0.55);
    let bar_y = -body.ascent - size*0.12;
    let body_x = hook_width+size*0.06;
    let width = (body_x+body.width+size*0.10).max(index_width);
    let toe = body.descent+size*0.02;
    let mut result = LayoutBox::space(width);
    result.push(body,body_x,0.);
    if let Some(index)=degree { result.push(index,0.,bar_y+size*0.28); }
    let path = [(hook_width*0.04,-size*0.15),(hook_width*0.25,-size*0.23),
                (hook_width*0.47,toe),(hook_width*0.81,bar_y),(width,bar_y)];
    for segment in path.windows(2) { result.rule(segment[0],segment[1],thickness); }
    result.descent = result.descent.max(size*0.03+thickness/2.);
    result
}

fn scripts(main: LayoutBox, lower: Option<LayoutBox>, upper: Option<LayoutBox>,
           limits: bool, trailing: f64, size: f64) -> LayoutBox {
    let script_width = lower.as_ref().map_or(0.,|b|b.width)
        .max(upper.as_ref().map_or(0.,|b|b.width)).max(0.);
    let width = main.width.max(0.);
    if limits {
        let width = width.max(script_width);
        let gap = (size*0.12).max(1.);
        let top = -main.ascent-gap;
        let bottom = main.descent+gap;
        let mut result = LayoutBox::space(width+trailing);
        let x = (width-main.width.max(0.))/2.;
        result.push(main,x,0.);
        if let Some(sub)=lower {
            let (x,y)=((width-sub.width.max(0.))/2.,bottom+sub.ascent);
            result.push(sub,x,y);
        }
        if let Some(sup)=upper {
            let (x,y)=((width-sup.width.max(0.))/2.,top-sup.descent);
            result.push(sup,x,y);
        }
        return result;
    }
    let sup_y = (-size*0.48).min(-main.ascent + upper.as_ref().map_or(0.,|b|b.ascent)*0.45);
    let mut sub_y = (size*0.26).max(main.descent + lower.as_ref().map_or(0.,|b|b.ascent)*0.60);
    if let (Some(sub),Some(sup))=(&lower,&upper) {
        sub_y=sub_y.max(sup_y + sup.descent + sub.ascent + size*0.14);
    }
    let x = width+size*0.06;
    let mut result = LayoutBox::space(x+script_width);
    result.push(main,0.,0.);
    if let Some(sub)=lower { result.push(sub,x,sub_y); }
    if let Some(sup)=upper { result.push(sup,x,sup_y); }
    result
}

fn accent(mut body: LayoutBox, kind: &str, size: f64) -> LayoutBox {
    body.width = body.width.max(size*0.5);
    let thickness = (size*0.05).max(0.55);
    let gap = size*0.13;
    let y = if kind=="underline" {body.descent+gap} else {-body.ascent-gap};
    let (left,right) = if kind=="bar" { (body.width*0.2,body.width*0.8) } else { (0.,body.width) };
    if matches!(kind,"hat"|"widehat") {
        let peak=(body.width/2., y-size*0.17);
        body.rule((left,y),peak,thickness);
        body.rule(peak,(right,y),thickness);
    } else {
        body.rule((left,y),(right,y),thickness);
        if matches!(kind,"vec"|"overrightarrow") {
            let wing = size*0.16;
            body.rule((right-wing,y-wing*0.6),(right,y),thickness);
            body.rule((right-wing,y+wing*0.6),(right,y),thickness);
        }
    }
    body
}

fn delimiters(lhs: &str, body: LayoutBox, rhs: &str, size: f64) -> LayoutBox {
    let delimiter_size = size.max((body.ascent+body.descent)*0.98);
    let lhs=text(lhs,delimiter_size,Face::Math);
    let rhs=text(rhs,delimiter_size,Face::Math);
    let center = (body.descent-body.ascent)/2.;
    let gap = size*0.04;
    let lhs_y=center-(lhs.descent-lhs.ascent)/2.;
    let rhs_y=center-(rhs.descent-rhs.ascent)/2.;
    let body_x=lhs.width+gap;
    let rhs_x=body_x+body.width+gap;
    let mut result=LayoutBox::space(rhs_x+rhs.width);
    result.push(lhs,0.,lhs_y);
    result.push(body,body_x,0.);
    result.push(rhs,rhs_x,rhs_y);
    result
}
