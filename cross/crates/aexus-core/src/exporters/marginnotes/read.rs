use anyhow::{ensure, Context, Result};
use rusqlite::{Connection, OptionalExtension, Row};
use std::collections::HashSet;
use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};

fn sqlite_header(path: &Path) -> Result<bool> {
    let mut header = [0; 16];
    match File::open(path)?.read_exact(&mut header) {
        Ok(()) => Ok(&header == b"SQLite format 3\0"),
        Err(e) if e.kind() == std::io::ErrorKind::UnexpectedEof => Ok(false),
        Err(e) => Err(e.into()),
    }
}

pub(super) fn source_file(input: &Path) -> Result<PathBuf> {
    if input.is_file() {
        ensure!(sqlite_header(input)?, "invalid SQLite header in .marginnotes file");
        return Ok(input.into());
    }
    ensure!(input.is_dir(), ".marginnotes export file or folder is missing");
    let mut files = Vec::new();
    let mut dirs = vec![input.to_owned()];
    while let Some(dir) = dirs.pop() {
        for entry in fs::read_dir(dir)? {
            let entry = entry?;
            if entry.file_name().to_string_lossy().starts_with('.') {
                continue;
            }
            let ty = entry.file_type()?;
            let path = entry.path();
            if ty.is_dir() {
                dirs.push(path);
            } else if ty.is_file() && sqlite_header(&path)? {
                files.push(path);
            }
        }
    }
    files.sort_by_key(|p| {
        let name = p
            .file_name()
            .unwrap_or_default()
            .to_string_lossy()
            .to_ascii_lowercase();
        let preferred = [".marginnotes", ".mn4", ".sqlite", ".db"]
            .iter()
            .any(|s| name.ends_with(s))
            || name.contains("persistentstore");
        (!preferred, p.clone())
    });
    for path in files {
        let con = Connection::open_with_flags(&path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        if con.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND upper(name) IN ('ZBOOKNOTE','ZTOPIC'))",[],|r|r.get::<_,bool>(0))? {return Ok(path);}
    }
    anyhow::bail!("no SQLite database found in the .marginnotes bundle")
}

fn columns(conn: &Connection, table: &str) -> Result<HashSet<String>> {
    let mut query = conn.prepare("SELECT upper(name) FROM pragma_table_info(?1)")?;
    let rows = query.query_map([table], |r| r.get(0))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

fn select_columns(schema: &HashSet<String>, names: &[&str]) -> String {
    names
        .iter()
        .map(|name| {
            if schema.contains(*name) {
                *name
            } else {
                "NULL"
            }
        })
        .collect::<Vec<_>>()
        .join(",")
}

pub(super) struct Board {
    pub id: String,
    pub title: String,
    pub primary: String,
    pub books: Vec<String>,
    pub roots: Vec<String>,
}
fn field(row: &Row<'_>, i: usize) -> rusqlite::Result<String> {
    use rusqlite::types::ValueRef;
    Ok(match row.get_ref(i)? {
        ValueRef::Null => String::new(),
        ValueRef::Text(t) => String::from_utf8_lossy(t).into_owned(),
        ValueRef::Integer(n) => n.to_string(),
        ValueRef::Real(n) => n.to_string(),
        ValueRef::Blob(_) => String::new(),
    })
}
fn list(s: &str) -> Vec<String> {
    s.split('|')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}
pub(super) fn board(conn: &Connection, fallback: &str) -> Result<Board> {
    let schema = columns(conn, "ZTOPIC")?;
    let mut board = Board {
        id: String::new(),
        title: fallback.into(),
        primary: String::new(),
        books: Vec::new(),
        roots: Vec::new(),
    };
    if schema.is_empty() {
        return Ok(board);
    }
    let fields = select_columns(
        &schema,
        &[
            "ZTOPICID",
            "ZTITLE",
            "ZLOCALBOOKMD5",
            "ZBOOKLIST",
            "ZMINDLINKS",
        ],
    );
    let book = if schema.contains("ZBOOKLIST") {
        "length(coalesce(ZBOOKLIST,''))"
    } else {
        "0+0"
    };
    let pk = if schema.contains("Z_PK") {
        "Z_PK"
    } else {
        "rowid"
    };
    let row = conn
        .query_row(
            &format!("SELECT {fields} FROM ZTOPIC ORDER BY {book} DESC,{pk} LIMIT 1"),
            [],
            |r| {
                Ok((
                    field(r, 0)?,
                    field(r, 1)?,
                    field(r, 2)?,
                    field(r, 3)?,
                    field(r, 4)?,
                ))
            },
        )
        .optional()?;
    if let Some((id, title, primary, books, roots)) = row {
        board.id = id;
        if !title.trim().is_empty() {
            board.title = title.trim().into();
        }
        board.primary = primary.trim().into();
        board.books = list(&books);
        board.roots = list(&roots);
    }
    Ok(board)
}

pub(super) struct Note {
    pub id: String,
    pub board: String,
    pub book: String,
    pub page: Option<i32>,
    pub title: String,
    pub body: String,
    pub comment: String,
    pub color: i32,
    pub rect: Option<crate::CodableRect>,
    pub children: Vec<String>,
    pub submap: String,
    pub closed: bool,
    pub pos: Option<(f64, f64)>,
    pub media: Vec<String>,
    pub listed_media: bool,
    pub group: String,
}

fn pair(s: &str) -> Option<(f64, f64)> {
    let (a, b) = s.split_once(',')?;
    let (x, y) = (a.trim().parse::<f64>().ok()?, b.trim().parse::<f64>().ok()?);
    (x.is_finite() && y.is_finite()).then_some((x, y))
}

fn tokens(s: &str) -> impl Iterator<Item = &str> {
    s.split(|c: char| c == '-' || c == '|' || c == ',' || c.is_whitespace())
        .filter(|p| !p.is_empty())
}
fn media_refs(row: &Row<'_>, index: usize) -> rusqlite::Result<Vec<String>> {
    use rusqlite::types::ValueRef;
    let bytes = match row.get_ref(index)? {
        ValueRef::Blob(b) | ValueRef::Text(b) => b,
        _ => return Ok(Vec::new()),
    };
    let mut refs = Vec::new();
    if bytes.starts_with(b"bplist00") {
        if let Ok(plist) = plist::Value::from_reader(std::io::Cursor::new(bytes)) {
            let mut pending = vec![&plist];
            while let Some(v) = pending.pop() {
                match v {
                    plist::Value::String(s) => refs.extend(tokens(s).map(str::to_owned)),
                    plist::Value::Array(items) => pending.extend(items.iter().rev()),
                    plist::Value::Dictionary(dict) => {
                        let v: Vec<_> = dict.values().collect();
                        pending.extend(v.into_iter().rev());
                    }
                    _ => {}
                }
            }
        }
    } else if let Ok(s) = std::str::from_utf8(bytes) {
        refs.extend(tokens(s).map(str::to_owned));
    }
    Ok(refs)
}

pub(super) fn notes(conn: &Connection) -> Result<Vec<Note>> {
    let schema = columns(conn, "ZBOOKNOTE")?;
    if schema.is_empty() {
        ensure!(
            !columns(conn, "ZTOPIC")?.is_empty(),
            "expected tables are missing from the .marginnotes database"
        );
        return Ok(Vec::new());
    }
    let legacy = !schema.contains("ZNOTEID") && schema.contains("ZEXCERPTTEXT");
    ensure!(
        legacy || schema.contains("ZNOTEID"),
        "the .marginnotes notes table has no identity column"
    );
    let fields = select_columns(
        &schema,
        &[
            "ZNOTEID",
            "ZTOPICID",
            "ZBOOKMD5",
            "ZSTARTPAGE",
            "ZNOTETITLE",
            if legacy {
                "ZEXCERPTTEXT"
            } else {
                "ZHIGHLIGHT_TEXT"
            },
            "ZNOTES_TEXT",
            "ZHIGHLIGHT_STYLE",
            "ZSTARTPOS",
            "ZENDPOS",
            "ZMINDLINKS",
            "ZCHILDMAPNOTEID",
            "ZMINDCLOSE",
            "ZMINDPOS",
            "ZMEDIA_LIST",
            "ZHIGHLIGHT_PIC",
            "ZNOTES",
            "ZGROUPNOTEID",
        ],
    );
    let pk = if schema.contains("Z_PK") {
        "Z_PK"
    } else {
        "rowid"
    };
    let mut stmt = conn.prepare(&format!("SELECT {fields} FROM ZBOOKNOTE ORDER BY {pk}"))?;
    let mut rows = stmt.query([])?;
    let mut result = Vec::new();
    let mut seen = HashSet::new();
    while let Some(r) = rows.next()? {
        let i = result.len();
        let id = if legacy {
            format!("legacy-{}", i + 1)
        } else {
            field(r, 0)?
        };
        if id.is_empty() {
            continue;
        }
        ensure!(
            seen.insert(id.clone()),
            "Duplicate ZNOTEID in .marginnotes: {id}"
        );
        let page = r
            .get::<_, Option<i64>>(3)?
            .map(|p| if p >= 65536 { p & 255 } else { p })
            .map(|p| p.saturating_sub(1).max(0))
            .map(i32::try_from)
            .transpose()
            .context("invalid note page")?;
        let rect = pair(&field(r, 8)?)
            .zip(pair(&field(r, 9)?))
            .map(|((x, y), (a, b))| crate::CodableRect {
                x: x.min(a),
                y: y.min(b),
                width: (x - a).abs().max(12.),
                height: (y - b).abs().max(14.),
                is_normalized: false,
            });
        let raw_pos = field(r, 13)?;
        let pos =
            pair(raw_pos.split(";;;").next().unwrap_or("")).map(|(x, y)| (x * 0.25, y * 0.25));
        let mut media = media_refs(r, 15)?;
        let listed = field(r, 14)?;
        let listed_media = tokens(&listed).next().is_some();
        media.extend(tokens(&listed).map(str::to_owned));
        media.extend(media_refs(r, 16)?);
        let mut unique = HashSet::new();
        media.retain(|s| unique.insert(s.clone()));
        result.push(Note {
            id,
            board: field(r, 1)?,
            book: field(r, 2)?,
            page,
            title: field(r, 4)?,
            body: field(r, 5)?,
            comment: field(r, 6)?,
            color: field(r, 7)?
                .trim()
                .chars()
                .next_back()
                .and_then(|c| c.to_digit(16))
                .unwrap_or(0) as i32,
            rect,
            children: list(&field(r, 10)?),
            submap: field(r, 11)?,
            closed: r.get::<_, Option<i64>>(12)?.unwrap_or(0) != 0,
            pos,
            media,
            listed_media,
            group: field(r, 17)?.trim().to_owned(),
        });
    }
    Ok(result)
}
