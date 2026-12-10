use anyhow::{ensure, Context, Result};
use rusqlite::{Connection, OpenFlags};
use std::collections::{BTreeMap, HashSet};
use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use tempfile::{NamedTempFile,TempDir};
use zip::ZipArchive;

/// Keep the file backing the read-only SQLite handle until after the handle closes on Windows.
pub(crate) struct AnkiCollection {
    pub(crate) conn: Connection,
    pub(crate) media: BTreeMap<String,String>,
    zip: ZipArchive<File>,
    _database_file: NamedTempFile,
}

fn copy_entry(zip:&mut ZipArchive<File>,member:&str,destination:&mut File)->Result<u64> {
    let entry=zip.by_name(member).with_context(||format!("missing Anki entry {member}"))?;
    ensure!(entry.is_file(),"invalid Anki entry {member}");
    let size=entry.size();
    let copied=io::copy(&mut entry.take(size.saturating_add(1)),destination)?;
    ensure!(copied==size,"Anki entry size mismatch: {member}");
    Ok(size)
}

pub(crate) fn open_collection(path:&Path)->Result<AnkiCollection> {
    let mut zip=ZipArchive::new(File::open(path).with_context(||format!("open {}",path.display()))?)?;
    let names: HashSet<String> = zip.file_names().map(str::to_owned).collect();
    let database_name=if names.contains("collection.anki21") { "collection.anki21" }
        else if names.contains("collection.anki21b") { anyhow::bail!("unsupported modern Anki collection.anki21b; export with the Anki legacy compatibility option"); }
        else { "collection.anki2" };
    let mut database_file=NamedTempFile::new()?;
    ensure!(copy_entry(&mut zip,database_name,database_file.as_file_mut())?>0,"empty Anki collection");
    let conn=Connection::open_with_flags(database_file.path(),OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX)?;
    conn.execute_batch("PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;")?;
    for table in ["col","notes","cards"] {
        let exists:bool=conn.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1)",[table],|r|r.get(0))?;
        ensure!(exists,"missing Anki collection table {table}");
    }
    let media:BTreeMap<String,String>=if names.contains("media") {
        let f=zip.by_name("media")?;
        let size=f.size();
        ensure!(size<=256*1024*1024,"Anki media mapping is too large");
        let mut bytes=Vec::new();
        f.take(size.saturating_add(1)).read_to_end(&mut bytes)?;
        ensure!(bytes.len() as u64==size,"invalid Anki media mapping size");
        serde_json::from_slice(&bytes).context("invalid Anki media mapping")?
    } else { BTreeMap::new() };
    let mut originals=HashSet::new();
    for (slot,name) in &media {
        ensure!(!slot.is_empty() && slot.bytes().all(|b|b.is_ascii_digit()) && names.contains(slot),"invalid or missing Anki media slot {slot}");
        ensure!(!name.is_empty() && originals.insert(name.as_str()),"empty or duplicate Anki media name {name}");
        ensure!(zip.by_name(slot)?.is_file(),"invalid Anki media slot {slot}");
    }
    drop(originals);
    Ok(AnkiCollection{conn,media,zip,_database_file:database_file})
}

pub(super) struct StagedMedia {
    directory:Option<TempDir>,
    pub(super) paths:BTreeMap<String,String>,
}

impl StagedMedia {
    pub(super) fn extract(collection:&mut AnkiCollection,media_dir:&Path)->Result<Self> {
        if collection.media.is_empty() { return Ok(Self{directory:None,paths:BTreeMap::new()}); }
        fs::create_dir_all(media_dir)?;
        let directory=tempfile::Builder::new().prefix("anki-").tempdir_in(media_dir)?;
        let mut paths=BTreeMap::new();
        for (slot,original) in &collection.media {
            // Archive names are lookup keys. Only validated numeric slots and an ASCII extension
            // are used in local paths, including on Windows with reserved names or separators.
            let leaf=original.rsplit(['/', '\\']).next().unwrap_or(original);
            let extension=Path::new(leaf).extension().and_then(|v|v.to_str())
                .filter(|s|s.len()<=20 && s.bytes().all(|b|b.is_ascii_alphanumeric()));
            let file_name=match extension { Some(ext)=>format!("media-{slot}.{ext}"),None=>format!("media-{slot}") };
            let path:PathBuf=directory.path().join(file_name);
            let mut file=File::create_new(&path)?;
            ensure!(copy_entry(&mut collection.zip,slot,&mut file)?>0,"empty mapped Anki media entry {slot}");
            file.sync_all()?;
            paths.insert(original.clone(),path.to_str().context("media path is not UTF-8")?.to_owned());
        }
        Ok(Self{directory:Some(directory),paths})
    }

    pub(super) fn commit(self) {
        if let Some(dir)=self.directory { let _=dir.keep(); }
    }
}
