use super::*;
use lopdf::{dictionary, Document, Object, ObjectId, StringFormat};

/// A virtual bookmark covers consecutive physical pages from one source. Destination
/// indexes address the newly assembled PDF and are zero-based.
#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) struct SourceBookmark {
    document: String,
    title: String,
    destination: usize,
}

pub(crate) fn source_bookmarks<'a>(
    pages: impl IntoIterator<Item = (&'a str, i32)>,
    mut title: impl FnMut(&str) -> Result<String>,
) -> Result<Vec<SourceBookmark>> {
    let mut previous = None;
    let mut titles = HashMap::new();
    let mut marks = Vec::new();
    for (destination, (document, index)) in pages.into_iter().enumerate() {
        ensure!(index >= 0, "invalid PDF index");
        if previous != Some((document, index - 1)) {
            if !titles.contains_key(document) {
                titles.insert(document, title(document)?);
            }
            marks.push(SourceBookmark {
                document: document.to_owned(),
                title: format!("{} · {}", titles[document], i64::from(index) + 1),
                destination,
            });
        }
        previous = Some((document, index));
    }
    Ok(marks)
}

pub(crate) fn install_source_bookmarks(
    path: &Path,
    count: usize,
    marks: &[SourceBookmark],
) -> Result<()> {
    let mut pdf = Document::load(path)?;
    let visible = pdf.get_pages();
    ensure!(visible.len() == count, "virtual page tree changed");
    let outline = pdf.new_object_id();
    let mut entries: Vec<(ObjectId, &str, ObjectId)> = Vec::with_capacity(marks.len());
    for mark in marks {
        let destination = u32::try_from(mark.destination)?
            .checked_add(1)
            .context("invalid virtual bookmark destination")?;
        let page = *visible.get(&destination).context("missing virtual page")?;
        entries.push((pdf.new_object_id(), mark.title.as_str(), page));
    }
    for (i, (id, title, page)) in entries.iter().enumerate() {
        let mut utf = vec![0xFE, 0xFF];
        for n in title.encode_utf16() {
            utf.extend_from_slice(&n.to_be_bytes());
        }
        let mut item = dictionary! {"Parent"=>outline,"Title"=>Object::String(utf,StringFormat::Hexadecimal),"Dest"=>vec![Object::from(*page),Object::Name(b"Fit".to_vec())]};
        if i > 0 {
            item.set("Prev", entries[i - 1].0);
        }
        if let Some(next) = entries.get(i + 1) {
            item.set("Next", next.0);
        }
        pdf.objects.insert(*id, Object::Dictionary(item));
    }
    pdf.objects.insert(outline,Object::Dictionary(dictionary!{"Type"=>"Outlines","Count"=>entries.len() as i64,"First"=>entries.first().context("empty virtual PDF")?.0,"Last"=>entries.last().context("empty virtual PDF")?.0}));
    pdf.catalog_mut()?.set("Outlines", outline);
    pdf.save(path)?;
    Ok(())
}

pub(super) fn install(c: &Connection, path: &Path, pages: &[Value]) -> Result<()> {
    let source: Vec<_> = pages
        .iter()
        .map(|p| -> Result<_> {
            Ok((
                string(p, "documentID")?,
                i32::try_from(p["pageIndex"].as_u64().context("invalid PDF index")?)?,
            ))
        })
        .collect::<Result<_>>()?;
    let marks = source_bookmarks(source, |id| {
        Ok(
            c.query_row("SELECT title FROM documents WHERE id=?1", [id], |r| {
                r.get::<_, String>(0)
            })?,
        )
    })?;
    install_source_bookmarks(path, pages.len(), &marks)
}
