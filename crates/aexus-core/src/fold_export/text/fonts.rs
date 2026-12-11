use crate::pdf_engine::PdfExportWork;
use anyhow::Result;
use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream};
use std::fmt::Write as _;

// Type 3 simple fonts use one-byte codes; reserve zero and leave room below 255.
pub(super) const CHARACTERS_PER_FONT: usize = 250;
const CMAP_BATCH_SIZE: usize = 100;
const FONT_UNITS: i64 = 1000;

fn font(
    doc: &mut Document, letters: &[char], index: usize, blank: ObjectId, work: &PdfExportWork,
) -> Result<ObjectId> {
    work.check()?;
    let mut chars = Dictionary::new();
    let mut names = vec![Object::Integer(1)];
    let mut cmap = format!(
        "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n\
         /CIDSystemInfo << /Registry (Aexus) /Ordering (Fold) /Supplement 0 >> def\n\
         /CMapName /Fold{index} def\n/CMapType 2 def\n1 begincodespacerange\n\
         <00> <FF>\nendcodespacerange\n"
    );
    for (chunk_index, chunk) in letters.chunks(CMAP_BATCH_SIZE).enumerate() {
        work.check()?;
        writeln!(cmap, "{} beginbfchar", chunk.len())?;
        for (offset, character) in chunk.iter().enumerate() {
            let code = chunk_index * CMAP_BATCH_SIZE + offset + 1;
            let name = format!("g{code}").into_bytes();
            chars.set(name.clone(), blank);
            names.push(Object::Name(name));
            write!(cmap, "<{code:02X}> <")?;
            for unit in character.encode_utf16(&mut [0; 2]) { write!(cmap, "{unit:04X}")?; }
            cmap.push_str(">\n");
        }
        cmap.push_str("endbfchar\n");
    }
    cmap.push_str("endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n");
    let map = doc.add_object(Stream::new(dictionary! {}, cmap.into_bytes()));
    let unit = Object::Integer(FONT_UNITS);
    let matrix = 1.0 / FONT_UNITS as f32;
    work.check()?;
    Ok(doc.add_object(dictionary! {
        "Type" => "Font", "Subtype" => "Type3", "Name" => format!("Fold{index}").as_str(),
        "FontBBox" => vec![0.into(), 0.into(), unit.clone(), unit.clone()],
        "FontMatrix" => vec![matrix.into(), 0.into(), 0.into(), matrix.into(), 0.into(), 0.into()],
        "FirstChar" => 1, "LastChar" => i64::try_from(letters.len())?,
        "Widths" => vec![unit; letters.len()], "CharProcs" => chars,
        "Resources" => dictionary! {},
        "Encoding" => dictionary! { "Type" => "Encoding", "Differences" => names },
        "ToUnicode" => map
    }))
}

pub(super) fn build(doc: &mut Document, alphabet: &[char], work: &PdfExportWork) -> Result<Dictionary> {
    let mut fonts = Dictionary::new();
    if !alphabet.is_empty() {
        work.check()?;
        let blank = doc.add_object(Stream::new(
            dictionary! {}, format!("{FONT_UNITS} 0 0 0 {FONT_UNITS} {FONT_UNITS} d1\n").into_bytes(),
        ));
        for (index, letters) in alphabet.chunks(CHARACTERS_PER_FONT).enumerate() {
            work.check()?;
            fonts.set(format!("T{index}").into_bytes(), font(doc, letters, index, blank, work)?);
        }
    }
    Ok(fonts)
}
