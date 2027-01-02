use super::excerpt_merge as ex;
use aexus_core::{
    db::{snapshot_study_workbook, write_workbook},
    models::StudySet,
    now_millis, AexusDatabase,
};
use aexus_mind::{Point2D, Sheet, Topic, Workbook};
use anyhow::{bail, ensure, Context, Result};
use clap::{Args, Subcommand};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    io::{IsTerminal, Read},
    path::PathBuf,
};

#[path = "graph_merge_nodes.rs"]
mod merge_nodes;
#[path = "graph_query.rs"]
mod query;
#[path = "graph_scope.rs"]
mod scope;

const DETAILS: &str = "aexus.margin.nodeDetails";
const OWNER: &str = "aexus.margin.childMapID";

#[derive(Args)]
pub(super) struct Target {
    id: String,
    #[arg(long, alias = "study-set")]
    studyset: Option<String>,
}
#[derive(Args, Default)]
pub(super) struct Study {
    #[arg(long, alias = "study-set")]
    studyset: Option<String>,
}
#[derive(Args, Default)]
pub(super) struct Properties {
    #[arg(long, short = 't')]
    title: Option<String>,
    #[arg(long,aliases=["body","content"],conflicts_with="text_file")]
    text: Option<String>,
    #[arg(long, alias = "file")]
    text_file: Option<PathBuf>,
    #[arg(long, short = 'c')]
    color: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    x: Option<f64>,
    #[arg(long, allow_hyphen_values = true)]
    y: Option<f64>,
    #[arg(long)]
    width: Option<f64>,
    #[arg(long)]
    height: Option<f64>,
    #[arg(long,alias="fold",action=clap::ArgAction::Set)]
    collapsed: Option<bool>,
    #[arg(long,action=clap::ArgAction::Set)]
    child_mindmap: Option<bool>,
    #[arg(long, alias = "tag", value_delimiter = ',')]
    tags: Vec<String>,
    #[arg(long, alias = "add-tag", value_delimiter = ',')]
    add_tags: Vec<String>,
    #[arg(long, alias = "remove-tag", value_delimiter = ',')]
    remove_tags: Vec<String>,
    #[arg(long)]
    clear_tags: bool,
    #[arg(long, alias = "document")]
    doc: Option<String>,
    #[arg(long)]
    page: Option<i32>,
}
#[derive(Args)]
pub(super) struct CommentArgs {
    #[command(flatten)]
    target: Target,
    #[arg(conflicts_with_all=["text","file"])]
    content: Option<String>,
    #[arg(long,aliases=["content","comment","latex"],conflicts_with="file")]
    text: Option<String>,
    #[arg(long, alias = "text-file")]
    file: Option<PathBuf>,
    #[arg(long,alias="type",default_value="plainText",value_parser=["plainText","markdown","latex","image","drawing"])]
    kind: String,
    #[arg(long, alias = "image-path")]
    image: Option<PathBuf>,
}
#[derive(Args, Default)]
pub(super) struct Filter {
    #[command(flatten)]
    study: Study,
    #[arg(long)]
    query: Option<String>,
    #[arg(long, short = 'c')]
    color: Option<String>,
    #[arg(long, alias = "tags", value_delimiter = ',')]
    tag: Vec<String>,
    #[arg(long, alias = "document")]
    doc: Option<String>,
    #[arg(long)]
    parent: Option<String>,
    #[arg(long,aliases=["has-cloze","cloze"])]
    only_cloze: bool,
    #[arg(long, alias = "has-comments")]
    only_comments: bool,
}
#[derive(Subcommand)]
pub(super) enum GraphExtras {
    #[command(aliases=["create","add"])]
    NodeCreate {
        #[command(flatten)]
        study: Study,
        #[arg(long)]
        parent: Option<String>,
        #[command(flatten)]
        fields: Properties,
    },
    #[command(alias = "import")]
    ImportTree {
        #[command(flatten)]
        study: Study,
        #[arg(long)]
        parent: Option<String>,
        #[arg(long)]
        items: Option<String>,
    },
    #[command(aliases=["edit","update","set"])]
    NodeEdit {
        #[command(flatten)]
        target: Target,
        #[command(flatten)]
        fields: Properties,
    },
    #[command(aliases=["reparent","move"])]
    NodeReparent {
        #[command(flatten)]
        target: Target,
        #[arg(
            long,
            alias = "to",
            conflicts_with = "root",
            required_unless_present = "root"
        )]
        parent: Option<String>,
        #[arg(long)]
        root: bool,
        #[arg(long, alias = "index")]
        order: Option<usize>,
    },
    #[command(alias = "merge")]
    NodeMerge {
        #[command(flatten)]
        target: Target,
        #[arg(long,aliases=["source","sources"],value_delimiter=',')]
        from: Vec<String>,
        #[arg(value_delimiter = ',')]
        sources: Vec<String>,
        #[arg(long)]
        keep_sources: bool,
    },
    #[command(alias = "focus")]
    NodeFocus {
        id: Option<String>,
        #[command(flatten)]
        study: Study,
        #[arg(long, alias = "reset")]
        clear: bool,
    },
    #[command(alias = "comment")]
    CommentAdd(CommentArgs),
    #[command(alias = "tag")]
    TagAdd {
        #[command(flatten)]
        target: Target,
        #[arg(long,aliases=["tags","add"],value_delimiter=',')]
        tag: Vec<String>,
        #[arg(long, alias = "rm", value_delimiter = ',')]
        remove: Vec<String>,
        #[arg(long)]
        clear: bool,
        #[arg(value_delimiter = ',')]
        positional: Vec<String>,
    },
    #[command(alias = "submap")]
    ChildMap(Target),
    Clone {
        #[command(flatten)]
        target: Target,
        #[arg(long)]
        parent: Option<String>,
    },
    Delete {
        #[command(flatten)]
        target: Target,
        #[arg(long)]
        cascade: bool,
    },
    Indent(Target),
    Outdent(Target),
    Fold {
        id: Option<String>,
        #[command(flatten)]
        study: Study,
        #[arg(long,value_parser=["toggle","fold","unfold","collapse","expand"])]
        state: Option<String>,
        #[arg(long, conflicts_with = "id")]
        all: bool,
        #[arg(long)]
        recursive: bool,
    },
    Tree {
        #[command(flatten)]
        study: Study,
        #[arg(long)]
        root: Option<String>,
        #[arg(long)]
        max_depth: Option<usize>,
    },
    List(Filter),
    Filter(Filter),
    Stats(Study),
}

type Key = (usize, String);
struct Graph {
    study: StudySet,
    book: Workbook,
    revision: i64,
    original: HashMap<String, Value>,
}
fn details(t: &Topic) -> Value {
    t.extras
        .get(DETAILS)
        .filter(|v| v.is_object())
        .cloned()
        .unwrap_or_else(|| json!({}))
}
fn field(t: &Topic, key: &str) -> Value {
    t.extras
        .get(DETAILS)
        .and_then(|v| v.get(key))
        .cloned()
        .unwrap_or(Value::Null)
}
fn put(t: &mut Topic, key: &str, value: Value) {
    let mut d = details(t);
    d[key] = value;
    t.extras.insert(DETAILS.into(), d);
}
fn unique(s: &mut Vec<String>, v: String) {
    if !s.contains(&v) {
        s.push(v);
    }
}
fn tag_edit(t: &mut Topic, add: &[String], remove: &[String], clear: bool) {
    if clear {
        t.labels.clear();
    }
    for raw in add {
        let name = raw.trim().trim_start_matches('#');
        if !name.is_empty() {
            unique(&mut t.labels, name.into());
        }
    }
    t.labels.retain(|s| {
        !remove
            .iter()
            .any(|raw| raw.trim().trim_start_matches('#') == s)
    });
}
fn input(path: &std::path::Path) -> Result<String> {
    let mut s = String::new();
    if path == std::path::Path::new("-") {
        std::io::stdin().read_to_string(&mut s)?;
    } else {
        crate::ai_guard::deny_if_restricted(
            "--file/--text-file path reads are blocked under restricted AI policy",
        )?;
        s = std::fs::read_to_string(path)?;
    }
    Ok(s)
}
fn selected_sheet(book: &Workbook) -> Option<usize> {
    // The history writer stores a native worksheet's foreign ID when present.
    ["activeSheetId", "activeSheetID", "aexusActiveSheetID"]
        .iter()
        .find_map(|key| book.metadata.get(*key).and_then(Value::as_str))
        .and_then(|id| book.sheets.iter().position(|sheet| {
            sheet.id.eq_ignore_ascii_case(id) || sheet.foreign_id.as_deref() == Some(id)
        }))
}
fn active(book: &Workbook) -> usize {
    selected_sheet(book).unwrap_or(0)
}
fn select_sheet(book: &mut Workbook, index: usize) {
    let sheet = &book.sheets[index];
    let id = sheet.foreign_id.as_deref().unwrap_or(&sheet.id);
    book.metadata.insert("activeSheetId".into(), json!(id));
}
fn set_pref(c: &Connection, key: String, value: &str) -> Result<()> {
    c.execute("INSERT INTO app_kv(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value=excluded.value WHERE value<>excluded.value",params![key,value])?;
    Ok(())
}
fn projected(book: &Workbook, study: &str) -> HashMap<String, Value> {
    let mut out = HashMap::new();
    for s in &book.sheets {
        let owner = s.extras.get(OWNER).and_then(Value::as_str);
        let mut stack = vec![(&s.root, None::<&str>, 0)];
        stack.extend(s.floating.iter().enumerate().map(|(i, t)| (t, None, i)));
        while let Some((t, p, idx)) = stack.pop() {
            let id = ex::row_key(t);
            let mut d = details(t);
            d["id"] = json!(id);
            d["studySetID"] = json!(study);
            d["title"] = json!(t.title);
            let body = d.get("bodyText").cloned().unwrap_or_else(|| json!(t.notes));
            d["bodyText"] = body;
            d["parentID"] = json!(p);
            d["sortOrder"] = json!(idx);
            d["childMindMapOwnerID"] = json!(owner);
            d["isCollapsed"] = json!(t.collapsed);
            d["tags"] = json!(t.labels);
            d["colorIndex"] = json!(t.color_index().unwrap_or(0));
            if let Some(pos) = t.position {
                d["x"] = json!(pos.x);
                d["y"] = json!(pos.y);
            }
            if let Some(doc) = t.document_id() {
                d["documentID"] = json!(doc);
            }
            if let Some(page) = t.page_index() {
                d["pageIndex"] = json!(page);
            }
            let ids = ex::source_ids(t);
            d["excerptID"] = json!(ids.first());
            d["mergedExcerptIDs"] = json!(ids.get(1..).unwrap_or_default());
            out.insert(id.to_owned(), d);
            stack.extend(
                t.children
                    .iter()
                    .enumerate()
                    .map(|(i, ch)| (ch, Some(id), i)),
            );
        }
    }
    out
}

impl Graph {
    fn load(c: &Connection, study: Option<&str>, topic: Option<&str>) -> Result<Self> {
        let id = study.map(|s| ex::resolve_study(c, s)).transpose()?;
        ensure!(
            id.is_some() || topic.is_some(),
            "supply --studyset or a node ID"
        );
        let mut q=c.prepare("SELECT payload_json FROM study_sets WHERE is_trashed=0 AND (?1 IS NULL OR id=?1) ORDER BY id")?;
        let studies = q
            .query_map([id.as_deref()], |r| r.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut hit = None;
        for raw in studies {
            let study: StudySet = serde_json::from_str(&raw)?;
            let book = snapshot_study_workbook(c, &study)?;
            if let Some(sel) = topic {
                if ex::locate(&book, sel, true)?.is_none() {
                    continue;
                }
            }
            ensure!(
                hit.is_none(),
                "node is ambiguous across studies; supply --studyset"
            );
            ensure!(!book.sheets.is_empty(), "study has no sheets");
            let revision = c
                .query_row(
                    "SELECT revision FROM study_mind_maps WHERE study_set_id=?",
                    [&study.id],
                    |r| r.get(0),
                )
                .optional()?
                .unwrap_or(0);
            let original = projected(&book, &study.id);
            hit = Some(Self {
                study,
                book,
                revision,
                original,
            });
        }
        hit.context("study or node not found")
    }

    fn resolve(&self, sel: &str) -> Result<Key> {
        ex::locate(&self.book, sel, true)?.with_context(|| format!("unknown node {sel:?}"))
    }
    fn get(&self, k: &Key) -> Result<&Topic> {
        self.book
            .sheets
            .get(k.0)
            .and_then(|s| s.find(&k.1))
            .context("node no longer exists")
    }
    fn edit(&mut self, k: &Key) -> Result<&mut Topic> {
        self.book
            .sheets
            .get_mut(k.0)
            .and_then(|s| s.find_mut(&k.1))
            .context("node no longer exists")
    }
    fn save(&mut self, c: &Connection) -> Result<i64> {
        let after = projected(&self.book, &self.study.id);
        let now = now_millis();
        for (id, detail) in &after {
            if self.original.get(id) == Some(detail) {
                continue;
            }
            let raw: Option<String> = c
                .query_row(
                    "SELECT payload_json FROM mindmap_nodes WHERE id=? AND study_set_id=?",
                    params![id, self.study.id],
                    |r| r.get(0),
                )
                .optional()?;
            let mut obj = if let Some(raw) = raw {
                serde_json::from_str(&raw)?
            } else {
                json!({"createdAt":now})
            };
            obj.as_object_mut().context("invalid node record")?.extend(
                detail
                    .as_object()
                    .context("invalid projected node")?
                    .clone(),
            );
            obj["updatedAt"] = json!(now);
            if obj["createdAt"].is_null() {
                obj["createdAt"] = json!(now);
            }
            let n: aexus_core::MindMapNode = serde_json::from_value(obj.clone())?;
            c.execute("INSERT INTO mindmap_nodes(id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10) ON CONFLICT(id) DO UPDATE SET parent_id=excluded.parent_id,sort_order=excluded.sort_order,x=excluded.x,y=excluded.y,width=excluded.width,height=excluded.height,updated_at=excluded.updated_at,payload_json=excluded.payload_json WHERE mindmap_nodes.study_set_id=excluded.study_set_id",params![id,self.study.id,n.parent_id,n.sort_order,n.x,n.y,n.width,n.height,now,obj.to_string()]).and_then(|count|if count==1{Ok(count)}else{Err(rusqlite::Error::QueryReturnedNoRows)})?;
            if let Some((i, k)) = ex::locate(&self.book, id, false)? {
                self.book.sheets[i]
                    .find_mut(&k)
                    .context("projected node missing")?
                    .extras
                    .insert(DETAILS.into(), obj);
            }
        }
        for id in self.original.keys().filter(|id| !after.contains_key(*id)) {
            c.execute(
                "DELETE FROM mindmap_nodes WHERE study_set_id=? AND id=?",
                params![self.study.id, id],
            )?;
        }
        write_workbook(c, &self.study.id, &self.book, Some(self.revision))
    }
}

pub(super) fn source_node(db:&AexusDatabase, study:Option<&str>, token:&str)->Result<(String,String)> {
    db.with_transaction(|conn|{
        let graph=Graph::load(conn,study,Some(token))?;
        let (_,id)=graph.resolve(token)?;
        Ok((graph.study.id,id))
    })
}

impl CommentArgs {
    fn block(&self) -> Result<Value> {
        let text = if let Some(path) = &self.file {
            input(path)?
        } else if let Some(s) = self.text.as_ref().or(self.content.as_ref()) {
            s.clone()
        } else if !std::io::stdin().is_terminal() {
            input(std::path::Path::new("-"))?
        } else {
            String::new()
        };
        if self.image.is_some() {
            crate::ai_guard::deny_if_restricted(
                "--image-path is blocked under restricted AI policy",
            )?;
        }
        let image = self.image.as_ref().map(std::fs::canonicalize).transpose()?;
        ensure!(
            !text.trim().is_empty() || image.is_some(),
            "provide --text, --file, or --image"
        );
        Ok(
            json!({"id":uuid::Uuid::new_v4().to_string().to_uppercase(),"kind":self.kind,"content":text,"imagePath":image,"drawingStrokes":[],"createdAt":now_millis()}),
        )
    }
}
fn comment(topic: &mut Topic, block: &Value) {
    let mut list = ex::objects(details(topic).get("comments"));
    list.push(block.clone());
    put(topic, "comments", json!(list));
}
pub(super) fn excerpt_comment(db: &AexusDatabase, args: CommentArgs) -> Result<Value> {
    let block = args.block()?;
    db.with_transaction(|c|{
        let study=args.target.studyset.as_deref().map(|s|ex::resolve_study(c,s)).transpose()?;
        let e=ex::excerpt(c,&args.target.id,study.as_deref())?.context("excerpt not found")?;
        crate::ai_guard::check_page(&e.document_id, e.page_index)?;
        let now=now_millis();
        if e.study_set_id.is_empty(){
            ensure!(args.kind!="image"&&args.kind!="drawing"&&args.image.is_none(),"document notes require text, Markdown or LaTeX");
            let valid:bool=c.query_row("SELECT EXISTS(SELECT 1 FROM documents WHERE id=? AND is_trashed=0)",[&e.document_id],|r|r.get(0))?;ensure!(valid,"document was deleted");
            let content=block["content"].as_str().unwrap_or_default();let next=e.comment_text.filter(|s|!s.trim().is_empty()).map_or_else(||content.to_owned(),|s|format!("{s}\n\n{content}"));
            c.execute("UPDATE excerpts SET payload_json=json_set(payload_json,'$.commentText',?1,'$.updatedAt',?2) WHERE id=?3",params![next,now,e.id])?;
            return Ok(json!({"excerptID":e.id,"nodeID":null,"commentText":next,"ipcSynced":false}));
        }
        let mut g=Graph::load(c,Some(&e.study_set_id),None)?;
        let linked=e.linked_node_id.as_deref().map(|s|ex::locate(&g.book,s,false)).transpose()?.flatten();
        let key=if let Some(k)=linked{k}else{
            let found:Vec<_>=super::all_topics(&g.book).filter(|(_,t)|ex::source_ids(t).contains(&e.id)).map(|(i,t)|(i,t.id.clone())).collect();
            ensure!(found.len()<=1,"excerpt is linked to multiple nodes");
            if let Some(k)=found.into_iter().next(){k}else{
                let i=active(&g.book);let mut t=Topic::new(e.text.lines().next().filter(|s|!s.trim().is_empty()).map(|s|s.chars().take(48).collect()).unwrap_or_else(||format!("摘录 · 第 {} 页",e.page_index+1)));
                t.notes=e.effective_cloze_markup();t.labels=e.tags.clone();
                ex::sync_sources(&mut t,std::slice::from_ref(&e.id),&ex::all_captures(c,&e.study_set_id)?,Vec::new(),Some(e.color_index));
                let key=(i,t.id.clone());g.book.sheets[i].root.children.push(t);key
            }
        };
        comment(g.edit(&key)?,&block);
        c.execute("UPDATE excerpts SET payload_json=json_set(payload_json,'$.linkedNodeID',?1,'$.updatedAt',?2) WHERE id=?3",params![key.1,now,e.id])?;
        let revision=g.save(c)?;Ok(json!({"excerptID":e.id,"nodeID":key.1,"studySetID":e.study_set_id,"comment":block,"revision":revision,"ipcSynced":false}))
    })
}

impl GraphExtras {
    pub(super) fn mutates_history(&self) -> bool {
        !matches!(
            self,
            Self::Tree { .. } | Self::List(_) | Self::Filter(_) | Self::Stats(_)
        )
    }
    fn selection(&self) -> (Option<&str>, Option<&str>) {
        let t = match self {
            Self::NodeEdit { target, .. }
            | Self::NodeReparent { target, .. }
            | Self::NodeMerge { target, .. }
            | Self::TagAdd { target, .. }
            | Self::Clone { target, .. }
            | Self::Delete { target, .. }
            | Self::ChildMap(target)
            | Self::Indent(target)
            | Self::Outdent(target) => target,
            Self::CommentAdd(a) => &a.target,
            Self::NodeCreate { study, .. }
            | Self::ImportTree { study, .. }
            | Self::Stats(study)
            | Self::Tree { study, .. } => return (study.studyset.as_deref(), None),
            Self::Filter(f) | Self::List(f) => return (f.study.studyset.as_deref(), None),
            Self::NodeFocus { id, study, clear } => {
                return (
                    study.studyset.as_deref(),
                    id.as_deref()
                        .filter(|s| !clear && !matches!(*s, "clear" | "none")),
                )
            }
            Self::Fold { study, id, .. } => return (study.studyset.as_deref(), id.as_deref()),
        };
        (t.studyset.as_deref(), Some(&t.id))
    }
    pub(super) fn run(
        self,
        db: &AexusDatabase,
        outer_study: Option<&str>,
        outline: bool,
    ) -> Result<Value> {
        let (named, node) = self.selection();
        db.with_transaction(|c| {
            let mut g = Graph::load(c, named.or(outer_study), node)?;
            if let Some(s) = outer_study {
                ensure!(
                    ex::resolve_study(c, s)? == g.study.id,
                    "conflicting study selectors"
                );
            }
            if !self.mutates_history() {
                return query::run(c, &g, &self, outline);
            }
            let prior = g.book.clone();
            let mut result = scope::apply(c, &mut g, &self)?;
            if prior != g.book {
                let revision = g.save(c)?;
                result["revision"] = json!(revision);
            }
            result["studySetID"] = json!(g.study.id);
            Ok(result)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn node_create_without_parent_uses_active_foreign_sheet_id() -> Result<()> {
        let mut second = Sheet::new("Second", Topic::new("B"));
        second.foreign_id = Some("native-sheet-B".into());
        let mut book = Workbook::new(vec![Sheet::new("First", Topic::new("A")), second]);
        book.metadata.insert("activeSheetId".into(), json!("native-sheet-B"));
        let mut graph = Graph {
            study: StudySet::new("Outline", vec![]), book, revision: 0, original: HashMap::new(),
        };
        let create = GraphExtras::NodeCreate {
            study: Study::default(), parent: None,
            fields: Properties { title: Some("Child".into()), ..Default::default() },
        };
        scope::apply(&Connection::open_in_memory()?, &mut graph, &create)?;
        assert!(graph.book.sheets[0].root.children.is_empty());
        assert_eq!(graph.book.sheets[1].root.children[0].title, "Child");
        let child = graph.book.sheets[1].root.children[0].id.clone();
        AexusDatabase::open_in_memory()?.with_transaction(|conn| {
            merge_nodes::delete(conn, &mut graph, &child, false)?;
            assert_eq!(graph.book.metadata["activeSheetId"], "native-sheet-B");
            scope::apply(conn, &mut graph, &create)?;
            assert!(graph.book.sheets[0].root.children.is_empty());
            assert_eq!(graph.book.sheets[1].root.children.len(), 1);
            Ok(())
        })?;
        Ok(())
    }
}
