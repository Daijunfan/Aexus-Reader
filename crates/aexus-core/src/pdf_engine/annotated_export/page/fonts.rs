use super::{nums, Dictionary, Document, Object, ObjectId, Result, Stream};
use anyhow::{anyhow, Context};
use lopdf::dictionary;
use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::sync::OnceLock;
use ttf_parser::{Face as TrueType, GlyphId};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(in crate::pdf_engine::annotated_export) enum Face {
    Regular,
    Bold,
    Italic,
    BoldItalic,
    Code,
    Math,
    MathItalic,
    MathBold,
}
const PREFIXES: [&str; 11] = [
    "Lat",
    "Bold",
    "Italic",
    "BoldItalic",
    "Code",
    "Han",
    "Math",
    "MathIt",
    "MathBold",
    "AMS",
    "SizeOne",
];
const STANDARD: [&str; 5] = [
    "Helvetica",
    "Helvetica-Bold",
    "Helvetica-Oblique",
    "Helvetica-BoldOblique",
    "Courier",
];
const MATH: [(&str, &[u8]); 5] = [
    (
        "KaTeX_Main-Regular",
        include_bytes!("fonts/KaTeX_Main-Regular.ttf"),
    ),
    (
        "KaTeX_Math-Italic",
        include_bytes!("fonts/KaTeX_Math-Italic.ttf"),
    ),
    (
        "KaTeX_Main-Bold",
        include_bytes!("fonts/KaTeX_Main-Bold.ttf"),
    ),
    (
        "KaTeX_AMS-Regular",
        include_bytes!("fonts/KaTeX_AMS-Regular.ttf"),
    ),
    (
        "KaTeX_Size1-Regular",
        include_bytes!("fonts/KaTeX_Size1-Regular.ttf"),
    ),
];
struct Entry {
    cid: u16,
    gid: GlyphId,
    width: f64,
}
struct Data {
    font: TrueType<'static>,
    chars: BTreeMap<char, Entry>,
}
fn tables() -> Result<&'static [Data]> {
    static DATA: OnceLock<Result<Vec<Data>, String>> = OnceLock::new();
    DATA.get_or_init(|| {
        MATH.iter()
            .map(|(name, bytes)| {
                let font = TrueType::parse(bytes, 0)
                    .map_err(|e| format!("invalid bundled font {name}: {e}"))?;
                let mut points = BTreeSet::new();
                if let Some(table) = font.tables().cmap {
                    for sub in table.subtables {
                        if sub.is_unicode() {
                            sub.codepoints(|u| {
                                if let Some(c) = char::from_u32(u) {
                                    if !c.is_control() {
                                        points.insert(c);
                                    }
                                }
                            });
                        }
                    }
                }
                let mut chars = BTreeMap::new();
                for c in points {
                    if let Some(gid) = font.glyph_index(c) {
                        let cid = u16::try_from(chars.len() + 1)
                            .map_err(|_| format!("too many glyphs in {name}"))?;
                        let width =
                            f64::from(font.glyph_hor_advance(gid).unwrap_or(font.units_per_em()))
                                / f64::from(font.units_per_em());
                        chars.insert(c, Entry { cid, gid, width });
                    }
                }
                Ok(Data { font, chars })
            })
            .collect()
    })
    .as_ref()
    .map(Vec::as_slice)
    .map_err(|e| anyhow!("{e}"))
}
fn afm(c: char, bold: bool) -> f64 {
    // Standard 14 Helvetica widths, in 1/1000 em. Oblique variants have the same advances.
    const REGULAR: [u16; 95] = [
        278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556,
        556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556, 1015, 667, 667, 722,
        722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722,
        667, 944, 667, 667, 611, 278, 278, 278, 469, 556, 333, 556, 556, 500, 556, 556, 278, 556,
        556, 222, 222, 500, 222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500,
        500, 334, 260, 334, 584,
    ];
    const BOLD: [u16; 95] = [
        278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556,
        556, 556, 556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611, 975, 722, 722, 722,
        722, 667, 611, 778, 722, 278, 556, 722, 611, 833, 722, 778, 667, 778, 722, 667, 611, 722,
        667, 944, 667, 667, 611, 333, 278, 333, 584, 556, 333, 556, 611, 556, 611, 556, 333, 611,
        611, 278, 278, 556, 278, 889, 611, 611, 611, 611, 389, 556, 333, 611, 556, 778, 556, 556,
        500, 389, 280, 389, 584,
    ];
    let i = (c as usize).saturating_sub(32);
    f64::from(
        if bold { BOLD.get(i) } else { REGULAR.get(i) }
            .copied()
            .unwrap_or(556),
    ) / 1000.
}
#[derive(Clone, Copy)]
pub(super) struct Glyph {
    pub key: usize,
    pub code: u32,
    pub width: f64,
    pub rise: f64,
    pub fall: f64,
}
pub(super) fn glyph(c: char, face: Face) -> Glyph {
    let standard = match face {
        Face::Regular => Some(0),
        Face::Bold => Some(1),
        Face::Italic => Some(2),
        Face::BoldItalic => Some(3),
        Face::Code => Some(4),
        _ => None,
    };
    if let Some(key) = standard.filter(|_| c.is_ascii()) {
        return Glyph {
            key,
            code: c as u32,
            width: if key == 4 {
                0.6
            } else {
                afm(c, key == 1 || key == 3)
            },
            rise: 0.78,
            fall: 0.22,
        };
    }
    let order = match face {
        Face::Italic | Face::MathItalic => [1, 0, 3, 2, 4],
        Face::MathBold | Face::Bold | Face::BoldItalic => [2, 0, 1, 3, 4],
        _ => [0, 3, 1, 2, 4],
    };
    if let Ok(data) = tables() {
        for index in order {
            if let Some(d) = data.get(index) {
                if let Some(g) = d.chars.get(&c) {
                    let up = f64::from(d.font.units_per_em());
                    let box_ = d.font.glyph_bounding_box(g.gid);
                    let rise = f64::from(d.font.ascender().max(box_.map_or(0, |b| b.y_max))) / up;
                    let fall = -f64::from(d.font.descender().min(box_.map_or(0, |b| b.y_min))) / up;
                    return Glyph {
                        key: index + 6,
                        code: u32::from(g.cid),
                        width: g.width,
                        rise: rise.max(0.),
                        fall: fall.max(0.),
                    };
                }
            }
        }
    }
    if let Some((code, width)) = match c {
        '·' => Some((0xb7, 0.278)),
        '•' => Some((0x95, 0.35)),
        _ => None,
    } {
        return Glyph {
            key: 0,
            code,
            width,
            rise: 0.78,
            fall: 0.22,
        };
    }
    Glyph {
        key: 5,
        code: c as u32,
        width: 1.,
        rise: 0.88,
        fall: 0.12,
    }
}
pub(in crate::pdf_engine::annotated_export) fn text_width(s: &str, size: f64, face: Face) -> f64 {
    s.chars()
        .filter(|c| !c.is_control())
        .map(|c| glyph(c, face).width * size)
        .sum()
}
pub(in crate::pdf_engine::annotated_export) fn text_extents(
    s: &str,
    size: f64,
    face: Face,
) -> (f64, f64) {
    s.chars()
        .filter(|c| !c.is_control())
        .map(|c| glyph(c, face))
        .fold((0., 0.), |(a, b), g| {
            (a.max(g.rise * size), b.max(g.fall * size))
        })
}
pub(super) fn prefix(key: usize) -> &'static str {
    PREFIXES[key]
}
pub(in crate::pdf_engine::annotated_export) struct Fonts {
    refs: [ObjectId; 11],
}
impl Fonts {
    pub(super) fn resources(&self, used: &BTreeSet<usize>) -> Dictionary {
        let mut d = Dictionary::new();
        for &idx in used {
            d.set(prefix(idx), self.refs[idx]);
        }
        d
    }
}
fn compressed(doc: &mut Document, dict: Dictionary, bytes: Vec<u8>) -> Result<ObjectId> {
    let mut stream = Stream::new(dict, bytes);
    stream.compress()?;
    Ok(doc.add_object(stream))
}
fn embedded(doc: &mut Document, index: usize, data: &Data) -> Result<ObjectId> {
    let (name, bytes) = MATH[index];
    let f = &data.font;
    let unit = 1000. / f64::from(f.units_per_em());
    let bbox = f.global_bounding_box();
    let file = compressed(
        doc,
        dictionary! {"Length1"=>i64::try_from(bytes.len())?},
        bytes.to_vec(),
    )?;
    let desc=doc.add_object(dictionary!{"Type"=>"FontDescriptor","FontName"=>name,"Flags"=>if index==1{70}else{6},"FontBBox"=>nums([bbox.x_min,bbox.y_min,bbox.x_max,bbox.y_max].map(|n|f64::from(n)*unit)),"ItalicAngle"=>f.italic_angle(),"Ascent"=>f64::from(f.ascender())*unit,"Descent"=>f64::from(f.descender())*unit,"CapHeight"=>f64::from(f.capital_height().unwrap_or(f.ascender()))*unit,"StemV"=>if index==2{125}else{80},"FontFile2"=>file});
    let mut ids = vec![0u8, 0];
    let mut widths = Vec::new();
    let mut cmap=String::from("/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def /CMapName /AexusMathUnicode def /CMapType 2 def 1 begincodespacerange <0000> <FFFF> endcodespacerange\n");
    let mappings = data.chars.iter().collect::<Vec<_>>();
    for chunk in mappings.chunks(100) {
        let _ = writeln!(cmap, "{} beginbfchar", chunk.len());
        for &(c, g) in chunk {
            ids.extend(g.gid.0.to_be_bytes());
            widths.push(Object::from((g.width * 1000.).round() as i64));
            let mut buffer = [0u16; 2];
            let _ = write!(cmap, "<{:04X}> <", g.cid);
            for u in c.encode_utf16(&mut buffer) {
                let _ = write!(cmap, "{:04X}", *u);
            }
            cmap.push_str(">\n");
        }
        cmap.push_str("endbfchar\n");
    }
    cmap.push_str("endcmap CMapName currentdict /CMap defineresource pop end end");
    let to_unicode = compressed(doc, dictionary! {}, cmap.into_bytes())?;
    let gid_map = compressed(doc, dictionary! {}, ids)?;
    let cid=doc.add_object(dictionary!{"Type"=>"Font","Subtype"=>"CIDFontType2","BaseFont"=>name,"CIDSystemInfo"=>dictionary!{"Registry"=>Object::string_literal("Adobe"),"Ordering"=>Object::string_literal("Identity"),"Supplement"=>0},"FontDescriptor"=>desc,"DW"=>1000,"W"=>vec![Object::Integer(1),Object::Array(widths)],"CIDToGIDMap"=>gid_map});
    Ok(doc.add_object(dictionary!{"Type"=>"Font","Subtype"=>"Type0","BaseFont"=>name,"Encoding"=>"Identity-H","DescendantFonts"=>vec![Object::from(cid)],"ToUnicode"=>to_unicode}))
}
pub(in crate::pdf_engine::annotated_export) fn make_fonts(doc: &mut Document) -> Result<Fonts> {
    let mut refs = [(0, 0); 11];
    for (i, name) in STANDARD.iter().enumerate() {
        refs[i]=doc.add_object(dictionary!{"Type"=>"Font","Subtype"=>"Type1","BaseFont"=>*name,"Encoding"=>"WinAnsiEncoding"});
    }
    let cid=doc.add_object(dictionary!{"Type"=>"Font","Subtype"=>"CIDFontType0","BaseFont"=>"STSong-Light","CIDSystemInfo"=>dictionary!{"Registry"=>Object::string_literal("Adobe"),"Ordering"=>Object::string_literal("GB1"),"Supplement"=>4},"DW"=>1000});
    let cmap=compressed(doc,dictionary!{},b"/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def /CMapName /AexusUnicode def /CMapType 2 def 1 begincodespacerange <0000> <FFFF> endcodespacerange 1 beginbfrange <0000> <FFFF> <0000> endbfrange endcmap CMapName currentdict /CMap defineresource pop end end".to_vec())?;
    refs[5]=doc.add_object(dictionary!{"Type"=>"Font","Subtype"=>"Type0","BaseFont"=>"STSong-Light","Encoding"=>"UniGB-UCS2-H","DescendantFonts"=>vec![Object::from(cid)],"ToUnicode"=>cmap});
    for (i, d) in tables()?.iter().enumerate() {
        *refs.get_mut(i + 6).context("invalid bundled font index")? = embedded(doc, i, d)?;
    }
    Ok(Fonts { refs })
}
