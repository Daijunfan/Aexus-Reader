use crate::{Boundary, Relationship, Sheet, Skeleton, Summary, TaskInfo, Topic, Workbook};
use anyhow::{Context, Result};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{collections::HashMap, sync::OnceLock};

#[derive(Deserialize)]
struct Template {
    id: String,
    name: String,
    category: String,
    subtitle: String,
    sheets: Vec<SheetSeed>,
}
#[derive(Deserialize)]
struct SheetSeed {
    name: String,
    skeleton: Skeleton,
    theme: String,
    root: TopicSeed,
    #[serde(default)]
    links: Vec<[String; 3]>,
    #[serde(default)]
    boundaries: Vec<Vec<String>>,
    #[serde(default)]
    summaries: Vec<Vec<String>>,
}
#[derive(Deserialize)]
struct TopicSeed {
    title: String,
    #[serde(default)]
    children: Vec<Self>,
    #[serde(default)]
    notes: String,
    #[serde(default)]
    labels: Vec<String>,
    #[serde(default)]
    markers: Vec<String>,
    callout: Option<String>,
    skeleton: Option<Skeleton>,
    task: Option<TaskInfo>,
    schedule: Option<[i64; 2]>,
}
impl TopicSeed {
    fn count(&self) -> usize {
        1 + self.children.iter().map(Self::count).sum::<usize>()
    }
    fn build(&self, date: &dyn Fn(i64)->Option<String>, ids: &mut HashMap<String, Option<String>>) -> Result<Topic> {
        let mut t = Topic::new(&self.title);
        ids.entry(self.title.clone())
            .and_modify(|id| *id = None)
            .or_insert_with(|| Some(t.id.clone()));
        t.notes.clone_from(&self.notes);
        t.labels.clone_from(&self.labels);
        t.markers.clone_from(&self.markers);
        t.skeleton = self.skeleton;
        t.callout.clone_from(&self.callout);
        t.task.clone_from(&self.task);
        if let (Some(task), Some([start, due])) = (&mut t.task, self.schedule) {
            task.start = date(start);
            task.due = date(due);
        }
        t.children = self
            .children
            .iter()
            .map(|c| c.build(date, ids))
            .collect::<Result<_>>()?;
        Ok(t)
    }
    fn search_terms<'a>(&'a self, words: &mut Vec<&'a str>) {
        words.push(&self.title);
        words.push(&self.notes);
        words.extend(self.labels.iter().chain(&self.markers).map(String::as_str));
        if let Some(callout) = &self.callout {
            words.push(callout);
        }
        if let Some(task) = &self.task {
            words.push(&task.assignee);
        }
        if let Some(skeleton) = self.skeleton {
            add_skeleton(words, skeleton);
        }
        for child in &self.children {
            child.search_terms(words);
        }
    }
}
fn add_skeleton(words: &mut Vec<&str>, skeleton: Skeleton) {
    let (title, family) = match skeleton.as_key() {
        "mindmap" => ("Mind Map", "Mind Maps"),
        "clockwise" => ("Mind Map · Clockwise", "Mind Maps"),
        "counterclockwise" => ("Mind Map · Counterclockwise", "Mind Maps"),
        "left" => ("Mind Map · Left", "Mind Maps"),
        "right" => ("Mind Map · Right", "Mind Maps"),
        "logic" => ("Logic Chart · Right", "Hierarchy"),
        "logicLeft" => ("Logic Chart · Left", "Hierarchy"),
        "bracket" => ("Brace Map · Right", "Hierarchy"),
        "bracketLeft" => ("Brace Map · Left", "Hierarchy"),
        "organization" => ("Org Chart · Down", "Hierarchy"),
        "organizationUp" => ("Org Chart · Up", "Hierarchy"),
        "tree" => ("Tree Chart · Right", "Hierarchy"),
        "treeLeft" => ("Tree Chart · Left", "Hierarchy"),
        "timelineHorizontal" => ("Timeline · Horizontal", "Timelines"),
        "timelineHorizontalUp" => ("Timeline · Up", "Timelines"),
        "timelineHorizontalDown" => ("Timeline · Down", "Timelines"),
        "timelineVertical" => ("Timeline · Vertical", "Timelines"),
        "fishboneLeft" => ("Fishbone · Left", "Cause & Effect"),
        "fishboneRight" => ("Fishbone · Right", "Cause & Effect"),
        "matrix" => ("Matrix · Rows", "Tables"),
        "matrixColumn" => ("Matrix · Columns", "Tables"),
        "treeTable" => ("Tree Table · Horizontal", "Tables"),
        "treeTableVertical" => ("Tree Table · Vertical", "Tables"),
        _ => return,
    };
    words.extend([skeleton.as_key(), title, family]);
}
impl SheetSeed {
    fn sheet(&self, date: &dyn Fn(i64)->Option<String>) -> Result<Sheet> {
        let mut ids = HashMap::new();
        let mut root = self.root.build(date, &mut ids)?;
        root.style.font_size = Some(22.);
        root.style.shape = if matches!(
            self.skeleton,
            Skeleton::FishboneLeft | Skeleton::FishboneRight
        ) {
            "pill"
        } else {
            "rounded"
        }
        .into();
        let mut sheet = Sheet::new(&self.name, root);
        sheet.skeleton = self.skeleton;
        sheet.theme.clone_from(&self.theme);
        let lookup = |title: &str| ids.get(title).and_then(|x| x.as_deref());
        for [from, to, title] in &self.links {
            if let (Some(a), Some(b)) = (lookup(from), lookup(to)) {
                sheet.relationships.push(Relationship::new(a, b, title));
            }
        }
        for (is_summary, groups) in [(false, &self.boundaries), (true, &self.summaries)] {
            for group in groups {
                let Some((title, members)) = group.split_first() else {
                    continue;
                };
                if members.is_empty() {
                    continue;
                }
                if let Some(ids) = members
                    .iter()
                    .map(|s| lookup(s).map(str::to_owned))
                    .collect::<Option<Vec<_>>>()
                {
                    if is_summary {
                        sheet.summaries.push(Summary::new(ids, title));
                    } else {
                        sheet.boundaries.push(Boundary::new(ids, title));
                    }
                }
            }
        }
        Ok(sheet)
    }
}
impl Template {
    fn metadata(&self) -> Value {
        json!({"id":self.id,"name":self.name,"category":self.category,"subtitle":self.subtitle,
            "skeleton":self.sheets[0].skeleton,"theme":self.sheets[0].theme,"sheetCount":self.sheets.len(),
            "topicCount":self.sheets.iter().map(|s|s.root.count()).sum::<usize>()})
    }
    fn searchable(&self) -> String {
        let mut words = vec![
            self.id.as_str(),
            self.name.as_str(),
            self.category.as_str(),
            self.subtitle.as_str(),
        ];
        for sheet in &self.sheets {
            words.extend([
                sheet.name.as_str(),
                sheet.theme.as_str(),
                crate::mind_map_theme(&sheet.theme).name_en,
            ]);
            add_skeleton(&mut words, sheet.skeleton);
            sheet.root.search_terms(&mut words);
            for edge in &sheet.links {
                words.push(&edge[2]);
            }
            for group in sheet.boundaries.iter().chain(&sheet.summaries) {
                if let Some(title) = group.first() {
                    words.push(title);
                }
            }
        }
        fold(&words.join(" "))
    }
}

fn fold(value: &str) -> String {
    value
        .chars()
        .filter_map(|c| {
            let ch = match c {
                '\u{3000}' => ' ',
                '\u{ff01}'..='\u{ff5e}' => char::from_u32(c as u32 - 0xfee0)?,
                '\u{0300}'..='\u{036f}' => return None,
                'À' | 'Á' | 'Â' | 'Ã' | 'Ä' | 'Å' | 'à' | 'á' | 'â' | 'ã' | 'ä' | 'å' | 'Ā'
                | 'ā' | 'Ă' | 'ă' | 'Ą' | 'ą' | 'Ǎ' | 'ǎ' | 'Ǟ' | 'ǟ' | 'Ǡ' | 'ǡ' | 'Ǻ' | 'ǻ'
                | 'Ȁ' | 'ȁ' | 'Ȃ' | 'ȃ' | 'Ȧ' | 'ȧ' | 'ᴬ' | 'ᵃ' | 'Ḁ' | 'ḁ' | 'Ạ' | 'ạ' | 'Ả'
                | 'ả' | 'Ấ' | 'ấ' | 'Ầ' | 'ầ' | 'Ẩ' | 'ẩ' | 'Ẫ' | 'ẫ' | 'Ậ' | 'ậ' | 'Ắ' | 'ắ'
                | 'Ằ' | 'ằ' | 'Ẳ' | 'ẳ' | 'Ẵ' | 'ẵ' | 'Ặ' | 'ặ' => 'a',
                'Ç' | 'ç' | 'Ć' | 'ć' | 'Ĉ' | 'ĉ' | 'Ċ' | 'ċ' | 'Č' | 'č' | 'ᶜ' | 'Ḉ' | 'ḉ' => {
                    'c'
                }
                'È' | 'É' | 'Ê' | 'Ë' | 'è' | 'é' | 'ê' | 'ë' | 'Ē' | 'ē' | 'Ĕ' | 'ĕ' | 'Ė'
                | 'ė' | 'Ę' | 'ę' | 'Ě' | 'ě' | 'Ȅ' | 'ȅ' | 'Ȇ' | 'ȇ' | 'Ȩ' | 'ȩ' | 'ᴱ' | 'ᵉ'
                | 'Ḕ' | 'ḕ' | 'Ḗ' | 'ḗ' | 'Ḙ' | 'ḙ' | 'Ḛ' | 'ḛ' | 'Ḝ' | 'ḝ' | 'Ẹ' | 'ẹ' | 'Ẻ'
                | 'ẻ' | 'Ẽ' | 'ẽ' | 'Ế' | 'ế' | 'Ề' | 'ề' | 'Ể' | 'ể' | 'Ễ' | 'ễ' | 'Ệ' | 'ệ' => {
                    'e'
                }
                'Ì' | 'Í' | 'Î' | 'Ï' | 'ì' | 'í' | 'î' | 'ï' | 'Ĩ' | 'ĩ' | 'Ī' | 'ī' | 'Ĭ'
                | 'ĭ' | 'Į' | 'į' | 'İ' | 'Ǐ' | 'ǐ' | 'Ȉ' | 'ȉ' | 'Ȋ' | 'ȋ' | 'ᴵ' | 'ᵢ' | 'Ḭ'
                | 'ḭ' | 'Ḯ' | 'ḯ' | 'Ỉ' | 'ỉ' | 'Ị' | 'ị' => 'i',
                'Ñ' | 'ñ' | 'Ń' | 'ń' | 'Ņ' | 'ņ' | 'Ň' | 'ň' | 'Ǹ' | 'ǹ' | 'ᴺ' | 'Ṅ' | 'ṅ'
                | 'Ṇ' | 'ṇ' | 'Ṉ' | 'ṉ' | 'Ṋ' | 'ṋ' => 'n',
                'Ò' | 'Ó' | 'Ô' | 'Õ' | 'Ö' | 'ò' | 'ó' | 'ô' | 'õ' | 'ö' | 'Ō' | 'ō' | 'Ŏ'
                | 'ŏ' | 'Ő' | 'ő' | 'Ơ' | 'ơ' | 'Ǒ' | 'ǒ' | 'Ǫ' | 'ǫ' | 'Ǭ' | 'ǭ' | 'Ȍ' | 'ȍ'
                | 'Ȏ' | 'ȏ' | 'Ȫ' | 'ȫ' | 'Ȭ' | 'ȭ' | 'Ȯ' | 'ȯ' | 'Ȱ' | 'ȱ' | 'ᴼ' | 'ᵒ' | 'Ṍ'
                | 'ṍ' | 'Ṏ' | 'ṏ' | 'Ṑ' | 'ṑ' | 'Ṓ' | 'ṓ' | 'Ọ' | 'ọ' | 'Ỏ' | 'ỏ' | 'Ố' | 'ố'
                | 'Ồ' | 'ồ' | 'Ổ' | 'ổ' | 'Ỗ' | 'ỗ' | 'Ộ' | 'ộ' | 'Ớ' | 'ớ' | 'Ờ' | 'ờ' | 'Ở'
                | 'ở' | 'Ỡ' | 'ỡ' | 'Ợ' | 'ợ' => 'o',
                'Ù' | 'Ú' | 'Û' | 'Ü' | 'ù' | 'ú' | 'û' | 'ü' | 'Ũ' | 'ũ' | 'Ū' | 'ū' | 'Ŭ'
                | 'ŭ' | 'Ů' | 'ů' | 'Ű' | 'ű' | 'Ų' | 'ų' | 'Ư' | 'ư' | 'Ǔ' | 'ǔ' | 'Ǖ' | 'ǖ'
                | 'Ǘ' | 'ǘ' | 'Ǚ' | 'ǚ' | 'Ǜ' | 'ǜ' | 'Ȕ' | 'ȕ' | 'Ȗ' | 'ȗ' | 'ᵁ' | 'ᵘ' | 'ᵤ'
                | 'Ṳ' | 'ṳ' | 'Ṵ' | 'ṵ' | 'Ṷ' | 'ṷ' | 'Ṹ' | 'ṹ' | 'Ṻ' | 'ṻ' | 'Ụ' | 'ụ' | 'Ủ'
                | 'ủ' | 'Ứ' | 'ứ' | 'Ừ' | 'ừ' | 'Ử' | 'ử' | 'Ữ' | 'ữ' | 'Ự' | 'ự' => {
                    'u'
                }
                'Ý' | 'ý' | 'ÿ' | 'Ŷ' | 'ŷ' | 'Ÿ' | 'Ȳ' | 'ȳ' | 'ʸ' | 'Ẏ' | 'ẏ' | 'ẙ' | 'Ỳ'
                | 'ỳ' | 'Ỵ' | 'ỵ' | 'Ỷ' | 'ỷ' | 'Ỹ' | 'ỹ' => 'y',
                'Ď' | 'ď' | 'ᴰ' | 'ᵈ' | 'Ḋ' | 'ḋ' | 'Ḍ' | 'ḍ' | 'Ḏ' | 'ḏ' | 'Ḑ' | 'ḑ' | 'Ḓ'
                | 'ḓ' => 'd',
                'Ĝ' | 'ĝ' | 'Ğ' | 'ğ' | 'Ġ' | 'ġ' | 'Ģ' | 'ģ' | 'Ǧ' | 'ǧ' | 'Ǵ' | 'ǵ' | 'ᴳ'
                | 'ᵍ' | 'Ḡ' | 'ḡ' => 'g',
                'Ĥ' | 'ĥ' | 'Ȟ' | 'ȟ' | 'ʰ' | 'ᴴ' | 'Ḣ' | 'ḣ' | 'Ḥ' | 'ḥ' | 'Ḧ' | 'ḧ' | 'Ḩ'
                | 'ḩ' | 'Ḫ' | 'ḫ' | 'ẖ' => 'h',
                'Ĵ' | 'ĵ' | 'ǰ' | 'ʲ' | 'ᴶ' => 'j',
                'Ķ' | 'ķ' | 'Ǩ' | 'ǩ' | 'ᴷ' | 'ᵏ' | 'Ḱ' | 'ḱ' | 'Ḳ' | 'ḳ' | 'Ḵ' | 'ḵ' => {
                    'k'
                }
                'Ĺ' | 'ĺ' | 'Ļ' | 'ļ' | 'Ľ' | 'ľ' | 'ˡ' | 'ᴸ' | 'Ḷ' | 'ḷ' | 'Ḹ' | 'ḹ' | 'Ḻ'
                | 'ḻ' | 'Ḽ' | 'ḽ' => 'l',
                'Ŕ' | 'ŕ' | 'Ŗ' | 'ŗ' | 'Ř' | 'ř' | 'Ȑ' | 'ȑ' | 'Ȓ' | 'ȓ' | 'ʳ' | 'ᴿ' | 'ᵣ'
                | 'Ṙ' | 'ṙ' | 'Ṛ' | 'ṛ' | 'Ṝ' | 'ṝ' | 'Ṟ' | 'ṟ' => 'r',
                'Ś' | 'ś' | 'Ŝ' | 'ŝ' | 'Ş' | 'ş' | 'Š' | 'š' | 'ſ' | 'Ș' | 'ș' | 'ˢ' | 'Ṡ'
                | 'ṡ' | 'Ṣ' | 'ṣ' | 'Ṥ' | 'ṥ' | 'Ṧ' | 'ṧ' | 'Ṩ' | 'ṩ' | 'ẛ' => {
                    's'
                }
                'Ţ' | 'ţ' | 'Ť' | 'ť' | 'Ț' | 'ț' | 'ᵀ' | 'ᵗ' | 'Ṫ' | 'ṫ' | 'Ṭ' | 'ṭ' | 'Ṯ'
                | 'ṯ' | 'Ṱ' | 'ṱ' | 'ẗ' => 't',
                'Ŵ' | 'ŵ' | 'ʷ' | 'ᵂ' | 'Ẁ' | 'ẁ' | 'Ẃ' | 'ẃ' | 'Ẅ' | 'ẅ' | 'Ẇ' | 'ẇ' | 'Ẉ'
                | 'ẉ' | 'ẘ' => 'w',
                'Ź' | 'ź' | 'Ż' | 'ż' | 'Ž' | 'ž' | 'ᶻ' | 'Ẑ' | 'ẑ' | 'Ẓ' | 'ẓ' | 'Ẕ' | 'ẕ' => {
                    'z'
                }
                'ˣ' | 'Ẋ' | 'ẋ' | 'Ẍ' | 'ẍ' => 'x',
                'ᴮ' | 'ᵇ' | 'Ḃ' | 'ḃ' | 'Ḅ' | 'ḅ' | 'Ḇ' | 'ḇ' => 'b',
                'ᴹ' | 'ᵐ' | 'Ḿ' | 'ḿ' | 'Ṁ' | 'ṁ' | 'Ṃ' | 'ṃ' => 'm',
                'ᴾ' | 'ᵖ' | 'Ṕ' | 'ṕ' | 'Ṗ' | 'ṗ' => 'p',
                'ᵛ' | 'ᵥ' | 'Ṽ' | 'ṽ' | 'Ṿ' | 'ṿ' => 'v',
                'ᶠ' | 'Ḟ' | 'ḟ' => 'f',
                _ => c,
            };
            Some(ch)
        })
        .flat_map(char::to_lowercase)
        .collect()
}
fn entries() -> &'static [Template] {
    static STORE: OnceLock<Vec<Template>> = OnceLock::new();
    STORE.get_or_init(|| serde_json::from_str(SEEDS).expect("validated built-in templates"))
}
fn find(key: &str) -> Option<&'static Template> {
    let key = key.trim();
    entries()
        .iter()
        .find(|t| t.id.eq_ignore_ascii_case(key))
        .or_else(|| entries().iter().find(|t| t.name.eq_ignore_ascii_case(key)))
}
pub fn canonical_id(value:&str)->Option<&'static str> {find(value).map(|t|t.id.as_str())}
pub fn make(id: &str, date: &dyn Fn(i64)->Option<String>) -> Result<(Value, Workbook)> {
    let t = find(id).with_context(|| format!("unknown template {id}"))?;
    let book = Workbook::new(
        t.sheets
            .iter()
            .map(|s| s.sheet(date))
            .collect::<Result<_>>()?,
    );
    let mut detail = t.metadata();
    detail["sheets"]=json!(t.sheets.iter().map(|s|json!({"title":s.name,"rootTitle":s.root.title,"skeleton":s.skeleton,"theme":s.theme,"topics":s.root.count()})).collect::<Vec<_>>());
    detail["topics"] = detail["topicCount"].clone();
    Ok((detail, book))
}

pub fn list(
    category: Option<&str>,
    query: Option<&str>,
    skeleton: Option<Skeleton>,
    recent: Option<&[String]>,
) -> Result<Vec<Value>> {
    let category = fold(category.unwrap_or_default().trim());
    let query = fold(query.unwrap_or_default());
    let terms: Vec<_> = query.split_whitespace().collect();
    let selected = if let Some(ids)=recent {
        ids.iter()
            .filter_map(|key| find(key))
            .collect::<Vec<_>>()
    } else {
        entries().iter().collect()
    };
    Ok(selected
        .into_iter()
        .filter(|t| {
            skeleton.is_none_or(|s| t.sheets[0].skeleton == s)
                && fold(&t.category).contains(&category)
                && (terms.is_empty() || {
                    let text = t.searchable();
                    terms.iter().all(|term| text.contains(*term))
                })
        })
        .map(Template::metadata)
        .collect())
}

/// Apply native marker aliases and exclusive groups without rewriting unknown IDs.
pub fn edit_markers(selection:&mut Vec<String>, ids:&[String],add:bool){
    static GROUPS:OnceLock<HashMap<String,String>>=OnceLock::new();
    let groups=GROUPS.get_or_init(||{
        let mut map=HashMap::new();
        for group in markers().as_array().into_iter().flatten(){
            if let Some(k)=group["id"].as_str(){
                for row in group["markers"].as_array().into_iter().flatten(){
                    if let Some(id)=row["id"].as_str(){map.insert(id.into(),k.into());}
                }
            }
        }
        for id in ["priority-8","priority-9"]{map.insert(id.into(),"priority".into());}
        map
    });
    let canonical=|raw:&str|->String{
        let lower=raw.to_ascii_lowercase();
        let alias=match lower.as_str(){
            "star-yellow"=>"star","smiley"=>"smiley-smile","question"=>"symbol-question","warning"=>"symbol-warning",
            "task-3quarter"|"task-three-quarter"|"task-3"=>"task-3quar","task-0"=>"task-start","task-1"=>"task-quarter","task-2"=>"task-half",
            "task-4"|"task-complete"|"task-completed"=>"task-done","task-1eighth"=>"task-1oct","task-3eighth"=>"task-3oct","task-5eighth"=>"task-5oct","task-7eighth"=>"task-7oct",
            "symbol-right"=>"symbol-check","symbol-wrong"=>"symbol-cross",_=>return if groups.contains_key(&lower){lower}else{raw.into()},
        };alias.into()
    };
    for raw in ids{
        let key=canonical(raw);
        if !add{selection.retain(|m|canonical(m)!=key);continue;}
        if selection.iter().any(|m|canonical(m)==key){continue;}
        if let Some(group)=groups.get(&key).filter(|g|g.as_str()!="misc"){
            let mut replaced=false;
            selection.retain_mut(|m|{
                if groups.get(&canonical(m))!=Some(group){return true;}
                if replaced{return false;}*m=key.clone();replaced=true;true
            });
            if replaced{continue;}
        }
        selection.push(key);
    }
}

pub fn markers() -> Value {
    serde_json::from_str(MARKERS).expect("validated marker catalog")
}
pub fn styles() -> Value {
    json!({"shapes":["rounded","rectangle","ellipse","diamond","pill","underline","none","parallelogram","hexagon","cloud","bracket","callout"],
        "lineStyles":["curve","straight","elbow","dashed"],"borderDashes":["solid","dashed","dotted"],
        "textAlignments":["left","center","right"],"fillOpacityRange":[0,1],"borderWidthRange":[0,12],
        "textToggles":["bold","italic","underline","strikethrough"]})
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn native_catalog_materializes_every_seed_with_fresh_ids() -> Result<()> {
        assert_eq!(entries().len(), 65);
        assert_eq!(markers().as_array().unwrap().len(), 8);
        let date = |offset:i64|Some(format!("test-day-{offset}"));
        for t in entries() {
            let (meta, book) = make(&t.id,&date)?;
            assert_eq!(meta["sheetCount"], book.sheets.len() as u64);
            assert_eq!(
                meta["topicCount"],
                t.sheets.iter().map(|s| s.root.count() as u64).sum::<u64>()
            );
            for s in &book.sheets {
                for edge in &s.relationships {
                    assert!(s.find(&edge.source).is_some() && s.find(&edge.target).is_some());
                }
            }
        }
        let (_, a) = make("zh-project-planning",&date)?;
        let (_, b) = make("项目规划与交付",&date)?;
        assert_eq!(a.sheets.len(), 2);
        assert_ne!(a.sheets[0].root.id, b.sheets[0].root.id);
        let schedule = &a.sheets[0].root.children[4].children[0]
            .task
            .as_ref()
            .unwrap();
        assert_eq!(schedule.assignee, "研发");
        assert!(schedule.start.is_some() && schedule.due.is_some());
        assert_eq!(
            list(Some("prójects"), Some("研发 里程碑"), None, None)?.len(),
            1
        );
        assert_eq!(
            list(None, Some("ＳＣＡＭＰＥＲ"), None, None)?[0]["id"],
            "scamper"
        );
        Ok(())
    }
}

// Stable IDs and authored content from the v3.12.1 template library. IDs for canvas
// entities and calendar dates are instantiated on demand; the seeds contain neither.
const SEEDS: &str = r###"[
  {
    "id": "mixed-launch-plan",
    "name": "Mixed-Structure Launch Plan",
    "category": "Projects",
    "subtitle": "Combine planning, team hierarchy, root-cause analysis and a readiness matrix in a single editable map.",
    "sheets": [
      {
        "name": "Launch dashboard",
        "root": {
          "title": "Launch a new local-first product",
          "notes": "This editable example demonstrates genuinely mixed structures in one map. Use a logic chart for evidence, timeline for sequence, org chart for ownership, fishbone for causes and matrix for release readiness.",
          "children": [
            {
              "title": "Discovery",
              "skeleton": "logic",
              "children": [
                {"title":"Audience","children":[{"title":"Independent professionals"},{"title":"Small teams"}]},
                {"title":"Evidence","children":[{"title":"Observe actual workflows"},{"title":"Test a first-run prototype"}]},
                {"title":"Success criteria","markers":["priority-1"],"callout":"Agree before launch","notes":"Replace sample criteria with measured targets."}
              ]
            },
            {
              "title": "Delivery sequence",
              "skeleton": "timelineHorizontalDown",
              "children": [
                {"title":"01 · Design","children":[{"title":"Agree scope"},{"title":"Review interaction"}]},
                {"title":"02 · Build","children":[{"title":"Implement"},{"title":"Test"}]},
                {"title":"03 · Release","children":[{"title":"Package"},{"title":"Verify install"}]}
              ]
            },
            {
              "title": "Delivery team",
              "skeleton": "organization",
              "children": [
                {"title":"Product lead","children":[{"title":"Scope"},{"title":"Priorities"}]},
                {"title":"Engineering lead","children":[{"title":"Implementation"},{"title":"Integration"}]},
                {"title":"Quality lead","children":[{"title":"Acceptance"},{"title":"Regression"}]}
              ]
            },
            {
              "title": "Potential launch delays",
              "skeleton": "fishboneRight",
              "children": [
                {"title":"Process","children":[{"title":"Late approvals"},{"title":"Unclear ownership"}]},
                {"title":"Tools","children":[{"title":"Slow builds"},{"title":"Missing fixtures"}]},
                {"title":"Dependencies","children":[{"title":"Format ambiguity"},{"title":"Packaging changes"}]}
              ]
            },
            {
              "title": "Readiness matrix",
              "skeleton": "matrix",
              "children": [
                {"title":"Ready","children":[{"title":"Core workflow","task":{"assignee":"Product","progress":100}},{"title":"Demo workbook","markers":["task-done"]}]},
                {"title":"At risk","children":[{"title":"Compatibility cases","task":{"assignee":"Engineering","progress":55}},{"title":"Visual regression","markers":["priority-1"]}]},
                {"title":"Blocked","children":[{"title":"External acceptance","task":{"assignee":"QA","progress":0}},{"title":"Release decision","callout":"Do not release until resolved"}]}
              ]
            }
          ]
        },
        "skeleton": "mindmap",
        "theme": "ocean",
        "links": [["Success criteria","Release decision","Gate"],["Compatibility cases","Missing fixtures","Investigate"]]
      },
      {
        "name": "Acceptance playbook",
        "root": {
          "title": "Release acceptance",
          "notes": "Use nested table groups to collect concrete acceptance scenarios and evidence.",
          "children": [
            {"title":"Functionality","children":[{"title":"Scenarios","children":[{"title":"Create a map"},{"title":"Edit branches"}]},{"title":"Evidence","children":[{"title":"Native interaction run"},{"title":"Regression results"}]}]},
            {"title":"Compatibility","children":[{"title":"Scenarios","children":[{"title":"Open real archive"},{"title":"Save and reopen"}]},{"title":"Evidence","children":[{"title":"Fixture set"},{"title":"Round-trip report"}]}]},
            {"title":"Delivery","children":[{"title":"Scenarios","children":[{"title":"Install package"},{"title":"Run CLI"}]},{"title":"Evidence","children":[{"title":"Signed bundle"},{"title":"Usage guide"}]}]}
          ]
        },
        "skeleton": "treeTableVertical",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "zh-project-planning",
    "name": "项目规划与交付",
    "category": "Projects",
    "subtitle": "中文项目模板：目标、里程碑、团队职责、风险分析与交付验收。",
    "sheets": [
      {
        "name": "项目总览",
        "root": {
          "title": "新产品研发计划",
          "notes": "将示例内容替换为真实项目数据。每个里程碑必须有可验证的输出，风险应落实到负责人和缓解措施。",
          "children": [
            {"title":"目标与范围","skeleton":"logic","children":[{"title":"用户价值","children":[{"title":"核心需求"},{"title":"使用场景"}]},{"title":"验收目标","children":[{"title":"可用性"},{"title":"稳定性"}]}]},
            {
              "title": "研发里程碑",
              "skeleton": "timelineHorizontal",
              "children": [{"title":"需求确认","children":[{"title":"调研"},{"title":"范围评审"}]},{"title":"开发迭代","children":[{"title":"功能实现"},{"title":"接口联调"}]},{"title":"发布验收","children":[{"title":"真实场景测试"},{"title":"交付文档"}]}]
            },
            {"title":"团队职责","skeleton":"organization","children":[{"title":"产品与设计","children":[{"title":"需求梳理"},{"title":"体验设计"}]},{"title":"研发与测试","children":[{"title":"实现优化"},{"title":"质量验收"}]}]},
            {
              "title": "延期风险",
              "skeleton": "fishboneLeft",
              "children": [{"title":"需求","children":[{"title":"范围变化"},{"title":"优先级冲突"}]},{"title":"技术","children":[{"title":"兼容问题"},{"title":"性能瓶颈"}]},{"title":"协作","children":[{"title":"接口依赖"},{"title":"联调反馈"}]}]
            },
            {
              "title": "待办事项",
              "skeleton": "tree",
              "children": [{"title":"完成核心功能","task":{"assignee":"研发","progress":60},"schedule":[-2,4]},{"title":"验证真实用户场景","task":{"assignee":"测试","progress":0},"schedule":[5,8]},{"title":"发布决策","markers":["priority-1"],"callout":"必须有真实验收证据"}]
            }
          ]
        },
        "skeleton": "mindmap",
        "theme": "aurora",
        "links": [["真实场景测试","发布决策","验收依据"]]
      },
      {
        "name": "复盘与改进",
        "root": {
          "title": "项目复盘",
          "notes": "复盘的目标是下一轮行动，而不是追责。选择可执行且可衡量的改进。",
          "children": [
            {"title":"保留","children":[{"title":"及时沟通"},{"title":"明确写入边界"},{"title":"阶段验收"}]},
            {"title":"停止","children":[{"title":"未经验证的结论"},{"title":"过度并行修改"}]},
            {"title":"开始","children":[{"title":"真实操作压测"},{"title":"问题复现记录"},{"title":"统一集成检查"}]},
            {"title":"改进任务","children":[{"title":"补充验收标准","task":{"assignee":"负责人","progress":0}},{"title":"优化协作流程","task":{"assignee":"团队","progress":0}}]}
          ]
        },
        "skeleton": "matrix",
        "theme": "morandi"
      }
    ]
  },
  {
    "id": "structure-mindmap",
    "name": "Mind Map",
    "category": "Structures",
    "subtitle": "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
    "sheets": [
      {
        "name": "Mind Map",
        "root": {
          "title": "Plan a creative project",
          "notes": "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
          "children": [
            {"title":"Explore","children":[{"title":"Define the question"},{"title":"Collect examples"}]},
            {"title":"Design","children":[{"title":"Sketch alternatives"},{"title":"Choose direction"}]},
            {"title":"Build","children":[{"title":"Create prototype"},{"title":"Review details"}]},
            {"title":"Share","children":[{"title":"Prepare story"},{"title":"Collect feedback"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "aurora"
      }
    ]
  },
  {
    "id": "structure-clockwise",
    "name": "Mind Map · Clockwise",
    "category": "Structures",
    "subtitle": "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
    "sheets": [
      {
        "name": "Mind Map · Clockwise",
        "root": {
          "title": "Plan a creative project",
          "notes": "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
          "children": [
            {"title":"Explore","children":[{"title":"Define the question"},{"title":"Collect examples"}]},
            {"title":"Design","children":[{"title":"Sketch alternatives"},{"title":"Choose direction"}]},
            {"title":"Build","children":[{"title":"Create prototype"},{"title":"Review details"}]},
            {"title":"Share","children":[{"title":"Prepare story"},{"title":"Collect feedback"}]}
          ]
        },
        "skeleton": "clockwise",
        "theme": "aurora"
      }
    ]
  },
  {
    "id": "structure-left",
    "name": "Mind Map · Left",
    "category": "Structures",
    "subtitle": "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
    "sheets": [
      {
        "name": "Mind Map · Left",
        "root": {
          "title": "Plan a creative project",
          "notes": "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
          "children": [
            {"title":"Explore","children":[{"title":"Define the question"},{"title":"Collect examples"}]},
            {"title":"Design","children":[{"title":"Sketch alternatives"},{"title":"Choose direction"}]},
            {"title":"Build","children":[{"title":"Create prototype"},{"title":"Review details"}]},
            {"title":"Share","children":[{"title":"Prepare story"},{"title":"Collect feedback"}]}
          ]
        },
        "skeleton": "left",
        "theme": "aurora"
      }
    ]
  },
  {
    "id": "structure-right",
    "name": "Mind Map · Right",
    "category": "Structures",
    "subtitle": "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
    "sheets": [
      {
        "name": "Mind Map · Right",
        "root": {
          "title": "Plan a creative project",
          "notes": "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
          "children": [
            {"title":"Explore","children":[{"title":"Define the question"},{"title":"Collect examples"}]},
            {"title":"Design","children":[{"title":"Sketch alternatives"},{"title":"Choose direction"}]},
            {"title":"Build","children":[{"title":"Create prototype"},{"title":"Review details"}]},
            {"title":"Share","children":[{"title":"Prepare story"},{"title":"Collect feedback"}]}
          ]
        },
        "skeleton": "right",
        "theme": "aurora"
      }
    ]
  },
  {
    "id": "structure-logic",
    "name": "Logic Chart · Right",
    "category": "Structures",
    "subtitle": "Use a logical hierarchy to break a conclusion into ordered supporting arguments.",
    "sheets": [
      {
        "name": "Logic Chart · Right",
        "root": {
          "title": "Product positioning",
          "notes": "Use a logical hierarchy to break a conclusion into ordered supporting arguments.",
          "children": [
            {"title":"Audience","children":[{"title":"Primary users"},{"title":"Unmet need"}]},
            {"title":"Value","children":[{"title":"Core promise"},{"title":"Evidence"}]},
            {"title":"Delivery","children":[{"title":"Prototype"},{"title":"Validate"},{"title":"Improve"}]}
          ]
        },
        "skeleton": "logic",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "structure-bracket",
    "name": "Brace Map · Right",
    "category": "Structures",
    "subtitle": "Use brace groups to connect a category with its constituent elements.",
    "sheets": [
      {
        "name": "Brace Map · Right",
        "root": {
          "title": "Research synthesis",
          "notes": "Use brace groups to connect a category with its constituent elements.",
          "children": [
            {"title":"Observations","children":[{"title":"Interview notes"},{"title":"Survey themes"}]},
            {"title":"Patterns","children":[{"title":"Recurring problems"},{"title":"Common goals"}]},
            {"title":"Decisions","children":[{"title":"Opportunity"},{"title":"Next experiment"}]}
          ]
        },
        "skeleton": "bracket",
        "theme": "paper"
      }
    ]
  },
  {
    "id": "structure-organization",
    "name": "Org Chart · Down",
    "category": "Structures",
    "subtitle": "Represent reporting lines and areas of responsibility. Add roles beneath their parent group.",
    "sheets": [
      {
        "name": "Org Chart · Down",
        "root": {
          "title": "Project team",
          "notes": "Represent reporting lines and areas of responsibility. Add roles beneath their parent group.",
          "children": [
            {"title":"Product","children":[{"title":"Research"},{"title":"Design"}]},
            {"title":"Engineering","children":[{"title":"Platform"},{"title":"Applications"}]},
            {"title":"Operations","children":[{"title":"Quality"},{"title":"Support"}]}
          ]
        },
        "skeleton": "organization",
        "theme": "ocean"
      }
    ]
  },
  {
    "id": "structure-tree",
    "name": "Tree Chart · Right",
    "category": "Structures",
    "subtitle": "Use an indented hierarchy to organize nested information such as sections and files.",
    "sheets": [
      {
        "name": "Tree Chart · Right",
        "root": {
          "title": "Knowledge library",
          "notes": "Use an indented hierarchy to organize nested information such as sections and files.",
          "children": [
            {"title":"Foundations","children":[{"title":"Principles"},{"title":"Glossary"}]},
            {"title":"Guides","children":[{"title":"Getting started","children":[{"title":"Install"},{"title":"First project"}]},{"title":"Troubleshooting"}]},
            {"title":"Reference","children":[{"title":"API"},{"title":"Examples"}]}
          ]
        },
        "skeleton": "tree",
        "theme": "forest"
      }
    ]
  },
  {
    "id": "structure-timelineHorizontal",
    "name": "Timeline · Horizontal",
    "category": "Structures",
    "subtitle": "Add chronological milestones with relevant details. Replace the stages and add real dates for your project.",
    "sheets": [
      {
        "name": "Timeline · Horizontal",
        "root": {
          "title": "Launch sequence",
          "notes": "Add chronological milestones with relevant details. Replace the stages and add real dates for your project.",
          "children": [
            {"title":"01 · Discover","children":[{"title":"Interviews"},{"title":"Scope"}]},
            {"title":"02 · Design","children":[{"title":"Prototype"},{"title":"Review"}]},
            {"title":"03 · Build","children":[{"title":"Implementation"},{"title":"Testing"}]},
            {"title":"04 · Launch","children":[{"title":"Release"},{"title":"Feedback"}]}
          ]
        },
        "skeleton": "timelineHorizontal",
        "theme": "lavender"
      }
    ]
  },
  {
    "id": "structure-timelineVertical",
    "name": "Timeline · Vertical",
    "category": "Structures",
    "subtitle": "Add chronological milestones with relevant details. Replace the stages and add real dates for your project.",
    "sheets": [
      {
        "name": "Timeline · Vertical",
        "root": {
          "title": "Launch sequence",
          "notes": "Add chronological milestones with relevant details. Replace the stages and add real dates for your project.",
          "children": [
            {"title":"01 · Discover","children":[{"title":"Interviews"},{"title":"Scope"}]},
            {"title":"02 · Design","children":[{"title":"Prototype"},{"title":"Review"}]},
            {"title":"03 · Build","children":[{"title":"Implementation"},{"title":"Testing"}]},
            {"title":"04 · Launch","children":[{"title":"Release"},{"title":"Feedback"}]}
          ]
        },
        "skeleton": "timelineVertical",
        "theme": "lavender"
      }
    ]
  },
  {
    "id": "structure-fishboneLeft",
    "name": "Fishbone · Left",
    "category": "Structures",
    "subtitle": "Place the effect at the head of the fishbone. Group potential causes on ribs; validate them against evidence.",
    "sheets": [
      {
        "name": "Fishbone · Left",
        "root": {
          "title": "Delivery delays",
          "notes": "Place the effect at the head of the fishbone. Group potential causes on ribs; validate them against evidence.",
          "children": [
            {"title":"People","children":[{"title":"Training"},{"title":"Handoffs"}]},
            {"title":"Methods","children":[{"title":"Approvals"},{"title":"Planning"}]},
            {"title":"Tools","children":[{"title":"Reliability"},{"title":"Automation"}]},
            {"title":"Materials","children":[{"title":"Availability"},{"title":"Quality"}]},
            {"title":"Environment","children":[{"title":"Interruptions"},{"title":"Capacity"}]},
            {"title":"Measurement","children":[{"title":"Metrics"},{"title":"Feedback"}]}
          ]
        },
        "skeleton": "fishboneLeft",
        "theme": "morandi"
      }
    ]
  },
  {
    "id": "structure-fishboneRight",
    "name": "Fishbone · Right",
    "category": "Structures",
    "subtitle": "Place the effect at the head of the fishbone. Group potential causes on ribs; validate them against evidence.",
    "sheets": [
      {
        "name": "Fishbone · Right",
        "root": {
          "title": "Delivery delays",
          "notes": "Place the effect at the head of the fishbone. Group potential causes on ribs; validate them against evidence.",
          "children": [
            {"title":"People","children":[{"title":"Training"},{"title":"Handoffs"}]},
            {"title":"Methods","children":[{"title":"Approvals"},{"title":"Planning"}]},
            {"title":"Tools","children":[{"title":"Reliability"},{"title":"Automation"}]},
            {"title":"Materials","children":[{"title":"Availability"},{"title":"Quality"}]},
            {"title":"Environment","children":[{"title":"Interruptions"},{"title":"Capacity"}]},
            {"title":"Measurement","children":[{"title":"Metrics"},{"title":"Feedback"}]}
          ]
        },
        "skeleton": "fishboneRight",
        "theme": "morandi"
      }
    ]
  },
  {
    "id": "structure-matrix",
    "name": "Matrix · Rows",
    "category": "Structures",
    "subtitle": "Use separate matrix cells for comparison groups. Keep each group's criteria consistent.",
    "sheets": [
      {
        "name": "Matrix · Rows",
        "root": {
          "title": "Impact and effort",
          "notes": "Use separate matrix cells for comparison groups. Keep each group's criteria consistent.",
          "children": [
            {"title":"Quick wins","children":[{"title":"High impact"},{"title":"Low effort"}]},
            {"title":"Strategic bets","children":[{"title":"High impact"},{"title":"High effort"}]},
            {"title":"Fill-ins","children":[{"title":"Low impact"},{"title":"Low effort"}]},
            {"title":"Defer","children":[{"title":"Low impact"},{"title":"High effort"}]}
          ]
        },
        "skeleton": "matrix",
        "theme": "classic"
      }
    ]
  },
  {
    "id": "structure-counterclockwise",
    "name": "Mind Map · Counterclockwise",
    "category": "Structures",
    "subtitle": "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
    "sheets": [
      {
        "name": "Mind Map · Counterclockwise",
        "root": {
          "title": "Plan a creative project",
          "notes": "Start with one main idea. Add related ideas as branches and extend them into specific topics.",
          "children": [
            {"title":"Explore","children":[{"title":"Define the question"},{"title":"Collect examples"}]},
            {"title":"Design","children":[{"title":"Sketch alternatives"},{"title":"Choose direction"}]},
            {"title":"Build","children":[{"title":"Create prototype"},{"title":"Review details"}]},
            {"title":"Share","children":[{"title":"Prepare story"},{"title":"Collect feedback"}]}
          ]
        },
        "skeleton": "counterclockwise",
        "theme": "aurora"
      }
    ]
  },
  {
    "id": "structure-logicLeft",
    "name": "Logic Chart · Left",
    "category": "Structures",
    "subtitle": "Use a logical hierarchy to break a conclusion into ordered supporting arguments.",
    "sheets": [
      {
        "name": "Logic Chart · Left",
        "root": {
          "title": "Product positioning",
          "notes": "Use a logical hierarchy to break a conclusion into ordered supporting arguments.",
          "children": [
            {"title":"Audience","children":[{"title":"Primary users"},{"title":"Unmet need"}]},
            {"title":"Value","children":[{"title":"Core promise"},{"title":"Evidence"}]},
            {"title":"Delivery","children":[{"title":"Prototype"},{"title":"Validate"},{"title":"Improve"}]}
          ]
        },
        "skeleton": "logicLeft",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "structure-bracketLeft",
    "name": "Brace Map · Left",
    "category": "Structures",
    "subtitle": "Use brace groups to connect a category with its constituent elements.",
    "sheets": [
      {
        "name": "Brace Map · Left",
        "root": {
          "title": "Research synthesis",
          "notes": "Use brace groups to connect a category with its constituent elements.",
          "children": [
            {"title":"Observations","children":[{"title":"Interview notes"},{"title":"Survey themes"}]},
            {"title":"Patterns","children":[{"title":"Recurring problems"},{"title":"Common goals"}]},
            {"title":"Decisions","children":[{"title":"Opportunity"},{"title":"Next experiment"}]}
          ]
        },
        "skeleton": "bracketLeft",
        "theme": "paper"
      }
    ]
  },
  {
    "id": "structure-organizationUp",
    "name": "Org Chart · Up",
    "category": "Structures",
    "subtitle": "Represent reporting lines and areas of responsibility. Add roles beneath their parent group.",
    "sheets": [
      {
        "name": "Org Chart · Up",
        "root": {
          "title": "Project team",
          "notes": "Represent reporting lines and areas of responsibility. Add roles beneath their parent group.",
          "children": [
            {"title":"Product","children":[{"title":"Research"},{"title":"Design"}]},
            {"title":"Engineering","children":[{"title":"Platform"},{"title":"Applications"}]},
            {"title":"Operations","children":[{"title":"Quality"},{"title":"Support"}]}
          ]
        },
        "skeleton": "organizationUp",
        "theme": "ocean"
      }
    ]
  },
  {
    "id": "structure-treeLeft",
    "name": "Tree Chart · Left",
    "category": "Structures",
    "subtitle": "Use an indented hierarchy to organize nested information such as sections and files.",
    "sheets": [
      {
        "name": "Tree Chart · Left",
        "root": {
          "title": "Knowledge library",
          "notes": "Use an indented hierarchy to organize nested information such as sections and files.",
          "children": [
            {"title":"Foundations","children":[{"title":"Principles"},{"title":"Glossary"}]},
            {"title":"Guides","children":[{"title":"Getting started","children":[{"title":"Install"},{"title":"First project"}]},{"title":"Troubleshooting"}]},
            {"title":"Reference","children":[{"title":"API"},{"title":"Examples"}]}
          ]
        },
        "skeleton": "treeLeft",
        "theme": "forest"
      }
    ]
  },
  {
    "id": "structure-timelineHorizontalUp",
    "name": "Timeline · Up",
    "category": "Structures",
    "subtitle": "Add chronological milestones with relevant details. Replace the stages and add real dates for your project.",
    "sheets": [
      {
        "name": "Timeline · Up",
        "root": {
          "title": "Launch sequence",
          "notes": "Add chronological milestones with relevant details. Replace the stages and add real dates for your project.",
          "children": [
            {"title":"01 · Discover","children":[{"title":"Interviews"},{"title":"Scope"}]},
            {"title":"02 · Design","children":[{"title":"Prototype"},{"title":"Review"}]},
            {"title":"03 · Build","children":[{"title":"Implementation"},{"title":"Testing"}]},
            {"title":"04 · Launch","children":[{"title":"Release"},{"title":"Feedback"}]}
          ]
        },
        "skeleton": "timelineHorizontalUp",
        "theme": "lavender"
      }
    ]
  },
  {
    "id": "structure-timelineHorizontalDown",
    "name": "Timeline · Down",
    "category": "Structures",
    "subtitle": "Add chronological milestones with relevant details. Replace the stages and add real dates for your project.",
    "sheets": [
      {
        "name": "Timeline · Down",
        "root": {
          "title": "Launch sequence",
          "notes": "Add chronological milestones with relevant details. Replace the stages and add real dates for your project.",
          "children": [
            {"title":"01 · Discover","children":[{"title":"Interviews"},{"title":"Scope"}]},
            {"title":"02 · Design","children":[{"title":"Prototype"},{"title":"Review"}]},
            {"title":"03 · Build","children":[{"title":"Implementation"},{"title":"Testing"}]},
            {"title":"04 · Launch","children":[{"title":"Release"},{"title":"Feedback"}]}
          ]
        },
        "skeleton": "timelineHorizontalDown",
        "theme": "lavender"
      }
    ]
  },
  {
    "id": "structure-matrixColumn",
    "name": "Matrix · Columns",
    "category": "Structures",
    "subtitle": "Use separate matrix cells for comparison groups. Keep each group's criteria consistent.",
    "sheets": [
      {
        "name": "Matrix · Columns",
        "root": {
          "title": "Impact and effort",
          "notes": "Use separate matrix cells for comparison groups. Keep each group's criteria consistent.",
          "children": [
            {"title":"Quick wins","children":[{"title":"High impact"},{"title":"Low effort"}]},
            {"title":"Strategic bets","children":[{"title":"High impact"},{"title":"High effort"}]},
            {"title":"Fill-ins","children":[{"title":"Low impact"},{"title":"Low effort"}]},
            {"title":"Defer","children":[{"title":"Low impact"},{"title":"High effort"}]}
          ]
        },
        "skeleton": "matrixColumn",
        "theme": "classic"
      }
    ]
  },
  {
    "id": "structure-treeTable",
    "name": "Tree Table · Horizontal",
    "category": "Structures",
    "subtitle": "Use nested table blocks to express hierarchical whole-part relationships, not independent matrix quadrants.",
    "sheets": [
      {
        "name": "Tree Table · Horizontal",
        "root": {
          "title": "Operating playbook",
          "notes": "Use nested table blocks to express hierarchical whole-part relationships, not independent matrix quadrants.",
          "children": [
            {"title":"Discover","children":[{"title":"Input","children":[{"title":"Brief"},{"title":"Evidence"}]},{"title":"Output","children":[{"title":"Scope"},{"title":"Criteria"}]}]},
            {"title":"Execute","children":[{"title":"Tasks","children":[{"title":"Implement"},{"title":"Review"}]},{"title":"Checks","children":[{"title":"Quality"},{"title":"Acceptance"}]}]},
            {"title":"Improve","children":[{"title":"Results","children":[{"title":"Outcome"},{"title":"Feedback"}]},{"title":"Actions","children":[{"title":"Retain"},{"title":"Adjust"}]}]}
          ]
        },
        "skeleton": "treeTable",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "structure-treeTableVertical",
    "name": "Tree Table · Vertical",
    "category": "Structures",
    "subtitle": "Use nested table blocks to express hierarchical whole-part relationships, not independent matrix quadrants.",
    "sheets": [
      {
        "name": "Tree Table · Vertical",
        "root": {
          "title": "Operating playbook",
          "notes": "Use nested table blocks to express hierarchical whole-part relationships, not independent matrix quadrants.",
          "children": [
            {"title":"Discover","children":[{"title":"Input","children":[{"title":"Brief"},{"title":"Evidence"}]},{"title":"Output","children":[{"title":"Scope"},{"title":"Criteria"}]}]},
            {"title":"Execute","children":[{"title":"Tasks","children":[{"title":"Implement"},{"title":"Review"}]},{"title":"Checks","children":[{"title":"Quality"},{"title":"Acceptance"}]}]},
            {"title":"Improve","children":[{"title":"Results","children":[{"title":"Outcome"},{"title":"Feedback"}]},{"title":"Actions","children":[{"title":"Retain"},{"title":"Adjust"}]}]}
          ]
        },
        "skeleton": "treeTableVertical",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "brainstorm",
    "name": "Brainstorming",
    "category": "Ideation",
    "subtitle": "Diverge, cluster and decide without losing promising ideas.",
    "sheets": [
      {
        "name": "Idea canvas",
        "root": {
          "title": "How might we improve onboarding?",
          "notes": "Start with a concrete question. Add ideas freely, then group and select a few experiments.",
          "children": [
            {"title":"People","notes":"Who feels the problem most?","children":[{"title":"New customers"},{"title":"Returning users"},{"title":"Support team"}]},
            {"title":"Pain points","children":[{"title":"Too many choices"},{"title":"Unclear next step"},{"title":"Repeated questions"}]},
            {"title":"Wild ideas","children":[{"title":"Interactive checklist"},{"title":"Guided sample project"},{"title":"Personalized welcome"}]},
            {"title":"Constraints","children":[{"title":"No account required"},{"title":"Accessible by default"},{"title":"Works offline"}]},
            {"title":"Quick wins","children":[{"title":"Simplify first screen"},{"title":"Add contextual hints"},{"title":"Show a completed example"}]},
            {"title":"Next experiments","children":[{"title":"Sketch three flows"},{"title":"Test with five people"},{"title":"Compare activation"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "aurora",
        "links": [["Guided sample project","Test with five people","Validate"]],
        "boundaries": [["Diverge","People","Pain points","Wild ideas"]]
      }
    ]
  },
  {
    "id": "scamper",
    "name": "SCAMPER",
    "category": "Ideation",
    "subtitle": "Seven creative prompts for improving an existing product.",
    "sheets": [
      {
        "name": "SCAMPER",
        "root": {
          "title": "Redesign the everyday notebook",
          "notes": "Explore each verb independently before selecting combinations. Keep ideas concrete and testable.",
          "children": [
            {"title":"Substitute","children":[{"title":"Reusable paper"},{"title":"Different binding"}]},
            {"title":"Combine","children":[{"title":"Notebook + planner"},{"title":"Notes + habit tracker"}]},
            {"title":"Adapt","children":[{"title":"Borrow card sorting"},{"title":"Use color-coded sections"}]},
            {"title":"Modify","children":[{"title":"Pocket-size edition"},{"title":"Fold-out reference pages"}]},
            {"title":"Put to another use","children":[{"title":"Travel journal"},{"title":"Meeting log"}]},
            {"title":"Eliminate","children":[{"title":"Remove redundant pages"},{"title":"Reduce setup"}]},
            {"title":"Reverse","children":[{"title":"Start from outcomes"},{"title":"Use back-to-front prompts"}]}
          ]
        },
        "skeleton": "clockwise",
        "theme": "candy"
      }
    ]
  },
  {
    "id": "six-thinking-hats",
    "name": "Six Thinking Hats",
    "category": "Ideation",
    "subtitle": "Separate evidence, feelings, risks, benefits and ideas.",
    "sheets": [
      {
        "name": "Thinking hats",
        "root": {
          "title": "Should we launch a pilot?",
          "notes": "Move through one perspective at a time; the blue hat captures decisions and follow-up.",
          "children": [
            {"title":"White · facts","labels":["Evidence"],"children":[{"title":"Current usage"},{"title":"Known constraints"},{"title":"Missing evidence"}]},
            {"title":"Red · feelings","labels":["Intuition"],"children":[{"title":"Customer frustration"},{"title":"Team confidence"}]},
            {"title":"Black · risks","labels":["Caution"],"children":[{"title":"Support capacity"},{"title":"Reliability concerns"}]},
            {"title":"Yellow · benefits","labels":["Value"],"children":[{"title":"Faster learning"},{"title":"Early feedback"}]},
            {"title":"Green · alternatives","labels":["Ideas"],"children":[{"title":"Limited beta"},{"title":"Partner trial"},{"title":"Prototype only"}]},
            {"title":"Blue · process","labels":["Facilitation"],"children":[{"title":"Agree criteria"},{"title":"Timebox decision"},{"title":"Record next steps"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "classic"
      }
    ]
  },
  {
    "id": "concept-map",
    "name": "Concept Map",
    "category": "Ideation",
    "subtitle": "Show how concepts support or influence one another.",
    "sheets": [
      {
        "name": "Concept network",
        "root": {
          "title": "Sustainable transport",
          "notes": "Use labeled relationships for connections that are not parent–child hierarchies.",
          "children": [
            {"title":"Demand","children":[{"title":"Commuting"},{"title":"Delivery"},{"title":"Leisure"}]},
            {"title":"Modes","children":[{"title":"Walking"},{"title":"Cycling"},{"title":"Public transit"}]},
            {"title":"Infrastructure","children":[{"title":"Protected lanes"},{"title":"Transit hubs"},{"title":"Charging points"}]},
            {"title":"Outcomes","children":[{"title":"Lower emissions"},{"title":"Better access"},{"title":"Safer streets"}]},
            {"title":"Policies","children":[{"title":"Parking reform"},{"title":"Integrated fares"},{"title":"Street design"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "forest",
        "links": [["Protected lanes","Cycling","Enable"],["Public transit","Lower emissions","Supports"],["Integrated fares","Better access","Improves"]]
      }
    ]
  },
  {
    "id": "decision-map",
    "name": "Decision Map",
    "category": "Ideation",
    "subtitle": "Break a decision into options, criteria and validation.",
    "sheets": [
      {
        "name": "Decision",
        "root": {
          "title": "Choose a prototyping approach",
          "notes": "Document what is being decided, which evidence matters and why the chosen option wins.",
          "children": [
            {"title":"Define the goal","children":[{"title":"Test core assumptions"},{"title":"Minimize build time"}]},
            {
              "title": "Options",
              "skeleton": "organization",
              "children": [
                {"title":"Paper sketch","children":[{"title":"Fastest iteration"},{"title":"Low interaction fidelity"}]},
                {"title":"Clickable mockup","children":[{"title":"Test navigation"},{"title":"Moderate setup"}]},
                {"title":"Native prototype","children":[{"title":"Real performance"},{"title":"Higher effort"}]}
              ]
            },
            {"title":"Criteria","children":[{"title":"Learning value"},{"title":"Time required"},{"title":"Reversibility"}]},
            {"title":"Decision record","children":[{"title":"Selected option"},{"title":"Reason"},{"title":"Review date"}]}
          ]
        },
        "skeleton": "logic",
        "theme": "academic",
        "summaries": [["Compare","Paper sketch","Clickable mockup","Native prototype"]]
      }
    ]
  },
  {
    "id": "product-discovery",
    "name": "Product Discovery",
    "category": "Product",
    "subtitle": "Turn customer problems into hypotheses and experiments.",
    "sheets": [
      {
        "name": "Discovery",
        "root": {
          "title": "Improve first-run experience",
          "notes": "Capture observations before proposing solutions. Link each experiment to a hypothesis.",
          "children": [
            {"title":"Audience","children":[{"title":"New users"},{"title":"Power users"},{"title":"Support agents"}]},
            {"title":"Research","children":[{"title":"Interview recent signups"},{"title":"Observe task completion"},{"title":"Review support themes"}]},
            {"title":"Problems","children":[{"title":"Unclear starting point"},{"title":"Fear of losing work"},{"title":"Hidden shortcuts"}]},
            {"title":"Hypotheses","children":[{"title":"Sample map reduces friction"},{"title":"Visible autosave builds trust"},{"title":"Inline hints improve speed"}]},
            {
              "title": "Experiments",
              "skeleton": "right",
              "children": [
                {"title":"Prototype sample flow","task":{"assignee":"Design","progress":25}},
                {"title":"Run usability sessions","task":{"assignee":"Research","progress":0}},
                {"title":"Measure completion","task":{"assignee":"Product","progress":0}}
              ]
            },
            {"title":"Success signals","children":[{"title":"First map created"},{"title":"Time to first edit"},{"title":"Return within a week"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "ocean",
        "links": [["Sample map reduces friction","Prototype sample flow","Test"]]
      },
      {
        "name": "Interview guide",
        "root": {
          "title": "Customer interview",
          "notes": "Ask about actual past behavior; avoid leading participants toward the proposed feature.",
          "children": [
            {"title":"Context","children":[{"title":"Tell me about your last project"},{"title":"What tools did you use?"}]},
            {"title":"Current workflow","children":[{"title":"What happened first?"},{"title":"Where did you pause?"},{"title":"What did you do next?"}]},
            {"title":"Pain & workarounds","children":[{"title":"What was frustrating?"},{"title":"How did you solve it?"}]},
            {"title":"Wrap-up","children":[{"title":"What would you change?"},{"title":"May we follow up?"}]}
          ]
        },
        "skeleton": "right",
        "theme": "paper"
      }
    ]
  },
  {
    "id": "user-journey",
    "name": "User Journey Map",
    "category": "Product",
    "subtitle": "Map the sequence from discovery to ongoing use.",
    "sheets": [
      {
        "name": "Journey",
        "root": {
          "title": "First week with a new app",
          "notes": "Add evidence, user goals and friction under each stage. Replace the example journey with observed behavior.",
          "children": [
            {"title":"Discover","labels":["Awareness"],"children":[{"title":"Sees recommendation"},{"title":"Checks trust signals"},{"title":"Needs clear benefits"}]},
            {"title":"Evaluate","children":[{"title":"Compares alternatives"},{"title":"Checks price and privacy"},{"title":"Needs quick demo"}]},
            {"title":"Start","children":[{"title":"Opens sample"},{"title":"Creates first map"},{"title":"Needs guidance"}]},
            {"title":"Use","children":[{"title":"Adds real content"},{"title":"Learns shortcuts"},{"title":"Needs predictable editing"}]},
            {"title":"Return","children":[{"title":"Reopens recent work"},{"title":"Shares export"},{"title":"Needs continuity"}]}
          ]
        },
        "skeleton": "timelineHorizontal",
        "theme": "morandi"
      }
    ]
  },
  {
    "id": "feature-prioritization",
    "name": "Feature Prioritization",
    "category": "Product",
    "subtitle": "Compare high/low impact against implementation effort.",
    "sheets": [
      {
        "name": "Impact × effort",
        "root": {
          "title": "Feature priority matrix",
          "notes": "Estimate user impact and implementation effort consistently. Revisit assumptions when evidence changes.",
          "children": [
            {"title":"High impact · Low effort","labels":["Do first"],"children":[{"title":"Keyboard hints"},{"title":"Recent documents"},{"title":"Export presets"}]},
            {"title":"High impact · High effort","labels":["Plan"],"children":[{"title":"Rich editor"},{"title":"Advanced layout"},{"title":"Import fidelity"}]},
            {"title":"Low impact · Low effort","labels":["Optional"],"children":[{"title":"Minor icon polish"},{"title":"Extra color presets"}]},
            {"title":"Low impact · High effort","labels":["Defer"],"children":[{"title":"Rare transitions"},{"title":"Complex customization"}]}
          ]
        },
        "skeleton": "matrix",
        "theme": "aurora"
      }
    ]
  },
  {
    "id": "product-roadmap",
    "name": "Product Roadmap",
    "category": "Product",
    "subtitle": "Communicate outcome-driven horizons, not just feature lists.",
    "sheets": [
      {
        "name": "Roadmap",
        "root": {
          "title": "Product direction",
          "notes": "Now/Next/Later horizons express relative confidence, not promised dates.",
          "children": [
            {"title":"Now","labels":["Committed"],"children":[{"title":"Reliable editing"},{"title":"Import compatibility"},{"title":"Reduce first-run friction"}]},
            {"title":"Next","labels":["Planned"],"children":[{"title":"Reusable templates"},{"title":"Advanced structures"},{"title":"Better export controls"}]},
            {"title":"Later","labels":["Explore"],"children":[{"title":"Large-map performance"},{"title":"Presentation polish"},{"title":"Extensible workflow"}]},
            {"title":"Success","children":[{"title":"Task completion"},{"title":"Crash-free sessions"},{"title":"File round-trip accuracy"}]}
          ]
        },
        "skeleton": "timelineHorizontal",
        "theme": "midnight"
      },
      {
        "name": "Release readiness",
        "root": {
          "title": "Quality gates",
          "notes": "Define exit criteria before marking a release ready.",
          "children": [
            {"title":"Functionality","children":[{"title":"Acceptance scenarios"},{"title":"Regression checklist"},{"title":"Compatibility fixtures"}]},
            {"title":"Experience","children":[{"title":"Keyboard navigation"},{"title":"Accessibility"},{"title":"Visual consistency"}]},
            {"title":"Operations","children":[{"title":"Packaging"},{"title":"Documentation"},{"title":"Rollback plan"}]}
          ]
        },
        "skeleton": "bracket",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "product-requirements",
    "name": "Product Requirements",
    "category": "Product",
    "subtitle": "Connect scope, behavior and acceptance criteria.",
    "sheets": [
      {
        "name": "PRD",
        "root": {
          "title": "Offline template gallery",
          "notes": "Replace the example with your feature; make each acceptance criterion observable.",
          "children": [
            {"title":"Problem","children":[{"title":"Blank canvas anxiety"},{"title":"Repeated setup effort"}]},
            {"title":"Goals","children":[{"title":"Faster start"},{"title":"Editable examples"},{"title":"Works offline"}]},
            {"title":"Non-goals","children":[{"title":"Cloud marketplace"},{"title":"Account requirement"}]},
            {
              "title": "Requirements",
              "skeleton": "tree",
              "children": [
                {"title":"Discover","children":[{"title":"Search"},{"title":"Category filter"},{"title":"Preview"}]},
                {"title":"Create","children":[{"title":"Open editable copy"},{"title":"Fresh identifiers"},{"title":"Preserve template original"}]},
                {"title":"Manage","children":[{"title":"Recent use"},{"title":"Clear empty state"}]}
              ]
            },
            {"title":"Acceptance","children":[{"title":"New copy is independent"},{"title":"All cards preview real geometry"},{"title":"Keyboard selection works"}]},
            {"title":"Open questions","children":[{"title":"Localization"},{"title":"Preview cache"}]}
          ]
        },
        "skeleton": "logic",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "swot",
    "name": "SWOT Analysis",
    "category": "Strategy",
    "subtitle": "Compare internal capabilities with external conditions.",
    "sheets": [
      {
        "name": "SWOT",
        "root": {
          "title": "Independent software business",
          "notes": "Separate internal from external factors. Rank by impact and likelihood, then turn findings into actions.",
          "children": [
            {"title":"Strengths","labels":["Internal"],"children":[{"title":"Fast native experience"},{"title":"Local-first privacy"},{"title":"Focused team"}]},
            {"title":"Weaknesses","labels":["Internal"],"children":[{"title":"Limited awareness"},{"title":"Incomplete compatibility"},{"title":"Small support capacity"}]},
            {"title":"Opportunities","labels":["External"],"children":[{"title":"Demand for offline tools"},{"title":"Education partnerships"},{"title":"Automation workflows"}]},
            {"title":"Threats","labels":["External"],"children":[{"title":"Established competitors"},{"title":"Format changes"},{"title":"Rising expectations"}]}
          ]
        },
        "skeleton": "matrix",
        "theme": "forest"
      },
      {
        "name": "Response strategy",
        "root": {
          "title": "Convert insight into action",
          "notes": "For each major factor define an action, owner and evidence of progress.",
          "children": [
            {"title":"Build on strengths","children":[{"title":"Demonstrate speed"},{"title":"Publish clear privacy commitments"}]},
            {"title":"Improve weaknesses","children":[{"title":"Prioritize format fixtures"},{"title":"Build onboarding resources"}]},
            {"title":"Capture opportunities","children":[{"title":"Create educator examples"},{"title":"Document automation"}]},
            {"title":"Mitigate threats","children":[{"title":"Monitor compatibility"},{"title":"Set clear quality gates"}]}
          ]
        },
        "skeleton": "logic",
        "theme": "forest"
      }
    ]
  },
  {
    "id": "business-model",
    "name": "Business Model Canvas",
    "category": "Strategy",
    "subtitle": "Explore customer value, delivery and financial viability.",
    "sheets": [
      {
        "name": "Business model",
        "root": {
          "title": "Neighborhood repair studio",
          "notes": "Use the nine blocks as hypotheses. Validate the riskiest assumptions first.",
          "children": [
            {"title":"Customer segments","children":[{"title":"Households"},{"title":"Small businesses"},{"title":"Students"}]},
            {"title":"Value propositions","children":[{"title":"Affordable repair"},{"title":"Transparent estimates"},{"title":"Less waste"}]},
            {"title":"Channels","children":[{"title":"Walk-in studio"},{"title":"Referral partners"},{"title":"Local directory"}]},
            {"title":"Customer relationships","children":[{"title":"Repair updates"},{"title":"Maintenance guidance"}]},
            {"title":"Revenue streams","children":[{"title":"Service fees"},{"title":"Maintenance plans"}]},
            {"title":"Key resources","children":[{"title":"Experienced technicians"},{"title":"Tools and parts"}]},
            {"title":"Key activities","children":[{"title":"Diagnosis"},{"title":"Repair"},{"title":"Quality checks"}]},
            {"title":"Key partners","children":[{"title":"Parts suppliers"},{"title":"Community groups"}]},
            {"title":"Cost structure","children":[{"title":"Labor"},{"title":"Rent"},{"title":"Inventory"}]}
          ]
        },
        "skeleton": "matrix",
        "theme": "paper"
      }
    ]
  },
  {
    "id": "okr",
    "name": "Objectives & Key Results",
    "category": "Strategy",
    "subtitle": "Translate ambitious objectives into measurable outcomes.",
    "sheets": [
      {
        "name": "Quarterly OKRs",
        "root": {
          "title": "Make onboarding effortless",
          "notes": "Example targets are illustrative. Replace with your baseline, target, owner and review cadence.",
          "children": [
            {"title":"Objective 1 · Activation","children":[{"title":"First map completion ≥ 80%","task":{"assignee":"Product","progress":35}},{"title":"Median start time < 2 minutes","task":{"assignee":"Design","progress":20}}]},
            {"title":"Objective 2 · Reliability","children":[{"title":"Import success ≥ 99%","task":{"assignee":"Engineering","progress":55}},{"title":"Reduce critical bugs to zero","task":{"assignee":"QA","progress":40}}]},
            {"title":"Objective 3 · Adoption","children":[{"title":"Publish 20 usable examples","task":{"assignee":"Content","progress":15}},{"title":"Increase return visits by 15%","task":{"assignee":"Research","progress":0}}]}
          ]
        },
        "skeleton": "organization",
        "theme": "ocean"
      }
    ]
  },
  {
    "id": "competitive-analysis",
    "name": "Competitive Analysis",
    "category": "Strategy",
    "subtitle": "Compare alternatives consistently across decision criteria.",
    "sheets": [
      {
        "name": "Comparison",
        "root": {
          "title": "Landscape of note-taking tools",
          "notes": "Describe observable strengths and trade-offs; do not use invented market-share or performance figures.",
          "children": [
            {"title":"Native maps","children":[{"title":"Structured thinking"},{"title":"Rich diagram editing"},{"title":"Local files"}]},
            {"title":"Document editors","children":[{"title":"Long-form writing"},{"title":"Simple collaboration"},{"title":"Linear organization"}]},
            {"title":"Whiteboards","children":[{"title":"Spatial exploration"},{"title":"Flexible canvas"},{"title":"Facilitation"}]},
            {"title":"Paper workflows","children":[{"title":"No setup"},{"title":"Tactile capture"},{"title":"Manual sharing"}]}
          ]
        },
        "skeleton": "matrix",
        "theme": "graphite"
      },
      {
        "name": "Differentiation",
        "root": {
          "title": "Where we can win",
          "notes": "Support every positioning claim with a specific validation method.",
          "children": [
            {"title":"Customer need","children":[{"title":"Quick idea capture"},{"title":"Trust in file ownership"}]},
            {"title":"Unique value","children":[{"title":"Native editing"},{"title":"Portable artifacts"}]},
            {"title":"Evidence needed","children":[{"title":"Workflow interviews"},{"title":"Usability benchmark"}]},
            {"title":"Positioning","children":[{"title":"Audience"},{"title":"Promise"},{"title":"Proof"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "graphite"
      }
    ]
  },
  {
    "id": "risk-register",
    "name": "Risk Register",
    "category": "Strategy",
    "subtitle": "Identify, assess, mitigate and monitor project risks.",
    "sheets": [
      {
        "name": "Risks",
        "root": {
          "title": "Release risk review",
          "notes": "Record likelihood, impact, mitigation and owner. Reassess at each review rather than treating this as a static list.",
          "children": [
            {"title":"Compatibility","labels":["High impact"],"children":[{"title":"Unknown format extensions","task":{"assignee":"Codec","progress":50}},{"title":"Mitigation: test real archives"}]},
            {"title":"Performance","labels":["High impact"],"children":[{"title":"Dense map redraw","task":{"assignee":"Canvas","progress":25}},{"title":"Mitigation: benchmark 5,000 nodes"}]},
            {"title":"Schedule","labels":["Medium impact"],"children":[{"title":"Integration bottleneck","task":{"assignee":"Lead","progress":0}},{"title":"Mitigation: reserve regression window"}]},
            {"title":"Adoption","labels":["Medium impact"],"children":[{"title":"Unfamiliar shortcuts","task":{"assignee":"Design","progress":10}},{"title":"Mitigation: onboarding examples"}]}
          ]
        },
        "skeleton": "left",
        "theme": "sunset"
      }
    ]
  },
  {
    "id": "project-plan",
    "name": "Project Plan",
    "category": "Projects",
    "subtitle": "Create a practical work breakdown with owners and milestones.",
    "sheets": [
      {
        "name": "Work breakdown",
        "root": {
          "title": "Launch a small website",
          "notes": "Assign owners and progress to deliverables. The sample dates are relative to today; drag bars in the Tasks timeline to reschedule.",
          "children": [
            {"title":"Discovery","children":[{"title":"Define audience","task":{"assignee":"Product","progress":100},"schedule":[-6,-4]},{"title":"Agree goals","task":{"assignee":"Lead","progress":80},"schedule":[-4,-1]}]},
            {"title":"Design","children":[{"title":"Draft page structure","task":{"assignee":"Design","progress":60},"schedule":[-1,3]},{"title":"Review prototype","task":{"assignee":"Design","progress":0},"schedule":[3,5]}]},
            {"title":"Build","children":[{"title":"Implement pages","task":{"assignee":"Engineering","progress":0},"schedule":[5,11]},{"title":"Add accessible navigation","task":{"assignee":"Engineering","progress":0},"schedule":[8,12]}]},
            {"title":"Launch","children":[{"title":"Run regression checks","task":{"assignee":"QA","progress":0},"schedule":[12,15]},{"title":"Publish and announce","task":{"assignee":"Lead","progress":0},"schedule":[16,17]}]}
          ]
        },
        "skeleton": "tree",
        "theme": "academic",
        "links": [["Review prototype","Implement pages","Depends on"]]
      },
      {
        "name": "Milestones",
        "root": {
          "title": "Delivery sequence",
          "notes": "Add actual dates when the schedule is agreed.",
          "children": [
            {"title":"Kickoff","children":[{"title":"Agree scope"},{"title":"Confirm roles"}]},
            {"title":"Design approved","children":[{"title":"Prototype reviewed"},{"title":"Content ready"}]},
            {"title":"Feature complete","children":[{"title":"Core pages working"},{"title":"Responsive checks"}]},
            {"title":"Launch","children":[{"title":"Quality gate passed"},{"title":"Support plan ready"}]},
            {"title":"Review","children":[{"title":"Review feedback"},{"title":"Prioritize improvements"}]}
          ]
        },
        "skeleton": "timelineHorizontal",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "sprint-planning",
    "name": "Sprint Planning",
    "category": "Projects",
    "subtitle": "Focus a sprint on a goal and a realistic work queue.",
    "sheets": [
      {
        "name": "Sprint",
        "root": {
          "title": "Improve map editing",
          "notes": "Limit work in progress. Keep acceptance criteria in task notes and move topics as work changes.",
          "children": [
            {
              "title": "Backlog",
              "children": [{"title":"Keyboard accessibility","task":{"assignee":"","progress":0}},{"title":"Reduce repaint cost","task":{"assignee":"","progress":0}},{"title":"Improve empty state","task":{"assignee":"","progress":0}}]
            },
            {"title":"Ready","children":[{"title":"Review drag preview","task":{"assignee":"Design","progress":0}},{"title":"Add fixture coverage","task":{"assignee":"QA","progress":0}}]},
            {"title":"In progress","children":[{"title":"Refine node hit testing","task":{"assignee":"Engineering","progress":60}},{"title":"Update quick-start guide","task":{"assignee":"Content","progress":30}}]},
            {"title":"Done","children":[{"title":"Confirm sprint goal","task":{"assignee":"Lead","progress":100}},{"title":"Review feedback","task":{"assignee":"Product","progress":100}}]}
          ]
        },
        "skeleton": "matrix",
        "theme": "aurora"
      }
    ]
  },
  {
    "id": "meeting-agenda",
    "name": "Meeting Agenda",
    "category": "Projects",
    "subtitle": "Plan a meeting with purpose, timeboxes and decisions.",
    "sheets": [
      {
        "name": "Agenda",
        "root": {
          "title": "Weekly project review",
          "notes": "Share context beforehand. Record decisions separately from discussion; give every action an owner.",
          "children": [
            {"title":"00–05 min · Open","children":[{"title":"Confirm purpose"},{"title":"Review prior decisions"}]},
            {"title":"05–15 min · Progress","children":[{"title":"Completed deliverables"},{"title":"Changes since last review"}]},
            {"title":"15–30 min · Blockers","children":[{"title":"Clarify dependencies"},{"title":"Decide escalation"}]},
            {"title":"30–40 min · Decisions","children":[{"title":"Select next priority"},{"title":"Confirm trade-offs"}]},
            {"title":"40–45 min · Close","children":[{"title":"Assign actions"},{"title":"Confirm follow-up"}]}
          ]
        },
        "skeleton": "timelineVertical",
        "theme": "paper"
      }
    ]
  },
  {
    "id": "event-planning",
    "name": "Event Planning",
    "category": "Projects",
    "subtitle": "Coordinate program, venue, communications and contingency.",
    "sheets": [
      {
        "name": "Event plan",
        "root": {
          "title": "Community design workshop",
          "notes": "Use confirmed dates and budgets when available. Test the attendee journey end to end.",
          "children": [
            {"title":"Purpose","children":[{"title":"Hands-on learning"},{"title":"Meet local peers"},{"title":"Collect feedback"}]},
            {"title":"Program","children":[{"title":"Welcome"},{"title":"Design activity"},{"title":"Group share"},{"title":"Wrap-up"}]},
            {"title":"Logistics","children":[{"title":"Venue access"},{"title":"Materials"},{"title":"Registration"},{"title":"Accessibility"}]},
            {"title":"Communications","children":[{"title":"Invitation"},{"title":"Reminder"},{"title":"Directions"},{"title":"Thank-you note"}]},
            {
              "title": "Operations",
              "children": [{"title":"Confirm room","task":{"assignee":"Organizer","progress":50}},{"title":"Prepare activity kits","task":{"assignee":"Facilitator","progress":0}},{"title":"Brief volunteers","task":{"assignee":"Coordinator","progress":0}}]
            },
            {"title":"Contingency","children":[{"title":"Backup materials"},{"title":"Alternate room"},{"title":"Contact list"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "candy"
      }
    ]
  },
  {
    "id": "release-checklist",
    "name": "Release Checklist",
    "category": "Projects",
    "subtitle": "Make quality gates and go/no-go decisions explicit.",
    "sheets": [
      {
        "name": "Go / no-go",
        "root": {
          "title": "Ship version 1.0",
          "notes": "All mandatory gates must pass. Attach actual evidence and record exceptions rather than hiding failures.",
          "children": [
            {"title":"Build","children":[{"title":"Reproducible release build","task":{"assignee":"","progress":100}},{"title":"Verify signature","task":{"assignee":"","progress":0}}]},
            {
              "title": "Test",
              "children": [{"title":"Core regression suite","task":{"assignee":"","progress":70}},{"title":"Native interaction acceptance","task":{"assignee":"","progress":0}},{"title":"Real file import/export","task":{"assignee":"","progress":0}}]
            },
            {"title":"Package","children":[{"title":"Verify version and icon","task":{"assignee":"","progress":0}},{"title":"Install on clean environment","task":{"assignee":"","progress":0}}]},
            {"title":"Communicate","children":[{"title":"Write release notes","task":{"assignee":"","progress":0}},{"title":"Update help and known limitations","task":{"assignee":"","progress":0}}]},
            {"title":"Decide","children":[{"title":"Confirm no critical issues","task":{"assignee":"","progress":0}},{"title":"Record rollback instructions","task":{"assignee":"","progress":0}}]}
          ]
        },
        "skeleton": "bracket",
        "theme": "forest",
        "summaries": [["Release evidence","Build","Test","Package"]]
      }
    ]
  },
  {
    "id": "study-plan",
    "name": "Study Plan",
    "category": "Learning",
    "subtitle": "Plan a learning cycle from baseline to practice and review.",
    "sheets": [
      {
        "name": "Learning plan",
        "root": {
          "title": "Learn Swift fundamentals",
          "notes": "Set realistic weekly practice time. Test recall rather than only rereading material.",
          "children": [
            {"title":"Week 1 · Foundations","children":[{"title":"Variables and types"},{"title":"Control flow"},{"title":"Simple functions"}]},
            {"title":"Week 2 · Data models","children":[{"title":"Structs and enums"},{"title":"Optionals"},{"title":"Collections"}]},
            {"title":"Week 3 · Application","children":[{"title":"Build a small CLI"},{"title":"Parse a JSON file"}]},
            {"title":"Week 4 · Review","children":[{"title":"Refactor exercise"},{"title":"Explain trade-offs"},{"title":"Retest weak areas"}]}
          ]
        },
        "skeleton": "timelineHorizontal",
        "theme": "academic"
      },
      {
        "name": "Practice log",
        "root": {
          "title": "What I can explain",
          "notes": "Replace the example topics with concepts you actually find easy or difficult.",
          "children": [
            {"title":"Know well","children":[{"title":"Value vs reference semantics"},{"title":"Pattern matching"}]},
            {"title":"Needs practice","children":[{"title":"Concurrency"},{"title":"Error handling"}]},
            {"title":"Next exercises","children":[{"title":"Implement Codable model"},{"title":"Write a small async operation"}]},
            {"title":"Review prompts","children":[{"title":"Why use a struct?"},{"title":"What makes a value Sendable?"}]}
          ]
        },
        "skeleton": "right",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "cornell-notes",
    "name": "Cornell Notes",
    "category": "Learning",
    "subtitle": "Capture cues, detailed notes and a concise summary.",
    "sheets": [
      {
        "name": "Lecture notes",
        "root": {
          "title": "Introduction to databases",
          "notes": "After class, write cues and a summary from memory. Cover the detailed notes while testing yourself.",
          "children": [
            {"title":"Cue questions","children":[{"title":"What is a primary key?"},{"title":"Why normalize?"},{"title":"When use an index?"}]},
            {"title":"Detailed notes","children":[{"title":"Tables contain rows and columns"},{"title":"Keys identify records"},{"title":"Indexes speed selected lookups"},{"title":"Transactions group changes"}]},
            {"title":"Examples","children":[{"title":"Student table"},{"title":"Course enrollment"},{"title":"Unique student ID"}]},
            {"title":"Summary","children":[{"title":"Organize data consistently"},{"title":"Choose keys and relationships carefully"}]},
            {"title":"Recall practice","children":[{"title":"Explain a foreign key"},{"title":"Sketch a two-table schema"}]}
          ]
        },
        "skeleton": "bracket",
        "theme": "paper"
      }
    ]
  },
  {
    "id": "lesson-plan",
    "name": "Lesson Plan",
    "category": "Learning",
    "subtitle": "Align learning objectives, activities and assessment.",
    "sheets": [
      {
        "name": "Lesson",
        "root": {
          "title": "Understand the water cycle",
          "notes": "Match assessment to objectives and adapt activities to the learner's needs.",
          "children": [
            {"title":"Learning objectives","children":[{"title":"Name the major stages"},{"title":"Explain why evaporation occurs"},{"title":"Draw the cycle"}]},
            {"title":"Warm-up","children":[{"title":"Observe a glass of water"},{"title":"Predict what happens"}]},
            {"title":"Explain","children":[{"title":"Evaporation"},{"title":"Condensation"},{"title":"Precipitation"},{"title":"Collection"}]},
            {"title":"Activity","children":[{"title":"Sketch a model"},{"title":"Label arrows"},{"title":"Explain to a partner"}]},
            {"title":"Assessment","children":[{"title":"Exit ticket"},{"title":"One misconception check"}]},
            {"title":"Extension","children":[{"title":"Compare local weather"},{"title":"Investigate groundwater"}]}
          ]
        },
        "skeleton": "clockwise",
        "theme": "ocean"
      }
    ]
  },
  {
    "id": "research-paper",
    "name": "Research Paper Outline",
    "category": "Learning",
    "subtitle": "Organize a question, evidence, argument and limitations.",
    "sheets": [
      {
        "name": "Research outline",
        "root": {
          "title": "How green spaces affect urban life",
          "notes": "Use placeholders for results until the research is conducted. Cite actual sources and report limitations.",
          "children": [
            {"title":"Introduction","children":[{"title":"Context"},{"title":"Research gap"},{"title":"Research question"}]},
            {"title":"Literature review","children":[{"title":"Health outcomes"},{"title":"Urban planning"},{"title":"Environmental equity"}]},
            {"title":"Methods","children":[{"title":"Sample"},{"title":"Data collection"},{"title":"Analysis plan"}]},
            {"title":"Results","children":[{"title":"Main finding"},{"title":"Secondary patterns"},{"title":"Uncertainty"}]},
            {"title":"Discussion","children":[{"title":"Interpretation"},{"title":"Alternative explanations"},{"title":"Limitations"}]},
            {"title":"Conclusion","children":[{"title":"Answer to question"},{"title":"Practical implications"},{"title":"Future work"}]}
          ]
        },
        "skeleton": "tree",
        "theme": "academic"
      },
      {
        "name": "Evidence map",
        "root": {
          "title": "Claims and supporting evidence",
          "notes": "Replace generic claims with testable claims and link them to verified evidence.",
          "children": [
            {"title":"Claim 1","children":[{"title":"Source and method"},{"title":"Relevant finding"},{"title":"Confidence"}]},
            {"title":"Claim 2","children":[{"title":"Source and method"},{"title":"Relevant finding"},{"title":"Confidence"}]},
            {"title":"Counterarguments","children":[{"title":"Confounding factors"},{"title":"Contradictory evidence"}]},
            {"title":"Open questions","children":[{"title":"Missing populations"},{"title":"Longitudinal evidence"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "morandi"
      }
    ]
  },
  {
    "id": "book-notes",
    "name": "Book Notes",
    "category": "Learning",
    "subtitle": "Record ideas, arguments and applications from a reading.",
    "sheets": [
      {
        "name": "Reading map",
        "root": {
          "title": "A book worth revisiting",
          "notes": "Capture your own paraphrases and observations. Separate quoted material from interpretation.",
          "children": [
            {"title":"Core thesis","children":[{"title":"Author's central claim"},{"title":"Why it matters"}]},
            {"title":"Key concepts","children":[{"title":"Concept A"},{"title":"Concept B"},{"title":"Concept C"}]},
            {"title":"Evidence","children":[{"title":"Examples"},{"title":"Sources"},{"title":"Reasoning"}]},
            {"title":"Questions","children":[{"title":"What is unclear?"},{"title":"What might contradict it?"}]},
            {"title":"Applications","children":[{"title":"Personal workflow"},{"title":"Team practice"},{"title":"Further reading"}]},
            {"title":"Review","children":[{"title":"One-sentence summary"},{"title":"Three remembered ideas"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "lavender"
      }
    ]
  },
  {
    "id": "weekly-planner",
    "name": "Weekly Planner",
    "category": "Personal",
    "subtitle": "Balance focus, commitments, errands and recovery.",
    "sheets": [
      {
        "name": "Week",
        "root": {
          "title": "Design a purposeful week",
          "notes": "Start with the three most meaningful outcomes. Leave spare capacity for unexpected commitments.",
          "children": [
            {
              "title": "Top priorities",
              "children": [{"title":"Finish one meaningful deliverable","task":{"assignee":"","progress":0}},{"title":"Schedule two focus blocks","task":{"assignee":"","progress":0}},{"title":"Review commitments","task":{"assignee":"","progress":0}}]
            },
            {"title":"Work","children":[{"title":"Project milestones"},{"title":"Meetings"},{"title":"Email batch"}]},
            {"title":"Home","children":[{"title":"Groceries"},{"title":"Household maintenance"},{"title":"Budget check"}]},
            {"title":"Health & energy","children":[{"title":"Movement"},{"title":"Sleep routine"},{"title":"Rest"}]},
            {"title":"Relationships","children":[{"title":"Family time"},{"title":"Catch up with a friend"}]},
            {"title":"Reflection","children":[{"title":"What worked?"},{"title":"What to change next week?"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "lavender"
      }
    ]
  },
  {
    "id": "personal-goals",
    "name": "Personal Goals",
    "category": "Personal",
    "subtitle": "Turn a long-term intention into manageable habits.",
    "sheets": [
      {
        "name": "Goals",
        "root": {
          "title": "Build a more intentional year",
          "notes": "Write goals as actions you control. Review monthly and adjust based on your circumstances.",
          "children": [
            {"title":"Learning","children":[{"title":"Choose a skill"},{"title":"Practice weekly"},{"title":"Create a small project"}]},
            {"title":"Career","children":[{"title":"Identify strengths"},{"title":"Build a portfolio"},{"title":"Ask for feedback"}]},
            {"title":"Well-being","children":[{"title":"Protect sleep"},{"title":"Make time outdoors"},{"title":"Schedule breaks"}]},
            {"title":"Finances","children":[{"title":"Track spending"},{"title":"Review savings goal"},{"title":"Plan purchases"}]},
            {"title":"Relationships","children":[{"title":"Make regular contact"},{"title":"Plan shared activities"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "morandi"
      },
      {
        "name": "Monthly reflection",
        "root": {
          "title": "Progress review",
          "notes": "Choose a few small changes instead of adding more commitments.",
          "children": [
            {"title":"Wins","children":[{"title":"What improved?"},{"title":"What did I enjoy?"}]},
            {"title":"Challenges","children":[{"title":"What got in the way?"},{"title":"What can I simplify?"}]},
            {"title":"Next month","children":[{"title":"One priority"},{"title":"One habit"},{"title":"One thing to stop"}]}
          ]
        },
        "skeleton": "right",
        "theme": "morandi"
      }
    ]
  },
  {
    "id": "travel-plan",
    "name": "Travel Plan",
    "category": "Personal",
    "subtitle": "Plan an itinerary and practical preparations.",
    "sheets": [
      {
        "name": "Trip itinerary",
        "root": {
          "title": "Weekend city exploration",
          "notes": "Replace examples with your actual reservations, opening hours and transportation details.",
          "children": [
            {"title":"Before departure","children":[{"title":"Confirm accommodation"},{"title":"Pack essentials"},{"title":"Download offline maps"}]},
            {"title":"Day 1 · Arrive","children":[{"title":"Check in"},{"title":"Explore nearby streets"},{"title":"Early dinner"}]},
            {"title":"Day 2 · Explore","children":[{"title":"Visit museum"},{"title":"Walk through park"},{"title":"Try local food"}]},
            {"title":"Day 3 · Return","children":[{"title":"Breakfast"},{"title":"Check out"},{"title":"Allow travel buffer"}]}
          ]
        },
        "skeleton": "timelineVertical",
        "theme": "ocean"
      },
      {
        "name": "Packing & budget",
        "root": {
          "title": "Travel preparation",
          "notes": "Keep sensitive document numbers out of a shared copy.",
          "children": [
            {"title":"Documents","children":[{"title":"Identification"},{"title":"Reservation confirmations"},{"title":"Emergency contacts"}]},
            {"title":"Packing","children":[{"title":"Weather-appropriate clothing"},{"title":"Charger"},{"title":"Reusable bottle"}]},
            {"title":"Budget","children":[{"title":"Transport"},{"title":"Accommodation"},{"title":"Meals"},{"title":"Activities"},{"title":"Contingency"}]}
          ]
        },
        "skeleton": "tree",
        "theme": "paper"
      }
    ]
  },
  {
    "id": "habit-review",
    "name": "Habit Review",
    "category": "Personal",
    "subtitle": "Identify cues, routines, rewards and small adjustments.",
    "sheets": [
      {
        "name": "Habit loop",
        "root": {
          "title": "Read consistently",
          "notes": "Make the habit easy enough to repeat. Use missed days as feedback, not as a reason to quit.",
          "children": [
            {"title":"Cue","children":[{"title":"After breakfast"},{"title":"Book visible on desk"}]},
            {"title":"Routine","children":[{"title":"Read ten pages"},{"title":"Capture one idea"}]},
            {"title":"Reward","children":[{"title":"Mark completion"},{"title":"Enjoy a quiet break"}]},
            {"title":"Friction","children":[{"title":"Phone distractions"},{"title":"Unclear reading choice"}]},
            {"title":"Adjust","children":[{"title":"Set phone aside"},{"title":"Choose book in advance"},{"title":"Reduce minimum on busy days"}]}
          ]
        },
        "skeleton": "clockwise",
        "theme": "forest"
      }
    ]
  },
  {
    "id": "home-project",
    "name": "Home Project",
    "category": "Personal",
    "subtitle": "Organize a home improvement from idea to finish.",
    "sheets": [
      {
        "name": "Home project",
        "root": {
          "title": "Create a comfortable reading corner",
          "notes": "Measure first, then choose items within your budget and space constraints.",
          "children": [
            {"title":"Requirements","children":[{"title":"Good lighting"},{"title":"Comfortable seating"},{"title":"Space for books"}]},
            {"title":"Measure","children":[{"title":"Room dimensions"},{"title":"Outlet locations"},{"title":"Clearances"}]},
            {"title":"Materials","children":[{"title":"Lamp"},{"title":"Chair"},{"title":"Shelving"}]},
            {"title":"Actions","children":[{"title":"Sketch layout","task":{"assignee":"","progress":40}},{"title":"Compare options","task":{"assignee":"","progress":0}},{"title":"Assemble and arrange","task":{"assignee":"","progress":0}}]},
            {"title":"Review","children":[{"title":"Comfort"},{"title":"Lighting at night"},{"title":"Storage access"}]}
          ]
        },
        "skeleton": "treeLeft",
        "theme": "paper"
      }
    ]
  },
  {
    "id": "root-cause",
    "name": "Root Cause Analysis",
    "category": "Operations",
    "subtitle": "Use a real fishbone diagram to investigate a recurring problem.",
    "sheets": [
      {
        "name": "Fishbone",
        "root": {
          "title": "Repeated delivery delays",
          "notes": "Treat causes as hypotheses, not facts. Validate with evidence and avoid blaming individuals.",
          "children": [
            {"title":"People","children":[{"title":"Unclear ownership"},{"title":"Training gaps"},{"title":"Staff availability"}]},
            {"title":"Methods","children":[{"title":"Approval queue"},{"title":"Handoff ambiguity"},{"title":"Rework"}]},
            {"title":"Equipment","children":[{"title":"Unreliable tools"},{"title":"Slow builds"},{"title":"Manual steps"}]},
            {"title":"Materials","children":[{"title":"Missing inputs"},{"title":"Late dependencies"},{"title":"Quality issues"}]},
            {"title":"Measurement","children":[{"title":"No lead-time baseline"},{"title":"Incomplete status tracking"}]},
            {"title":"Environment","children":[{"title":"Interruptions"},{"title":"Competing priorities"},{"title":"Time zone gaps"}]}
          ]
        },
        "skeleton": "fishboneRight",
        "theme": "morandi"
      },
      {
        "name": "Countermeasures",
        "root": {
          "title": "Test the strongest causes",
          "notes": "Choose a measurable countermeasure for each validated root cause.",
          "children": [
            {"title":"Evidence","children":[{"title":"Measure queue time","task":{"assignee":"Operations","progress":0}},{"title":"Review recent handoffs","task":{"assignee":"Team lead","progress":0}}]},
            {"title":"Experiments","children":[{"title":"Clarify decision owner","task":{"assignee":"","progress":0}},{"title":"Automate repeated check","task":{"assignee":"","progress":0}}]},
            {"title":"Evaluation","children":[{"title":"Compare lead time"},{"title":"Check unintended effects"},{"title":"Keep or revise"}]}
          ]
        },
        "skeleton": "logic",
        "theme": "morandi"
      }
    ]
  },
  {
    "id": "five-whys",
    "name": "Five Whys",
    "category": "Operations",
    "subtitle": "Trace an observed issue toward a testable root cause.",
    "sheets": [
      {
        "name": "Why chain",
        "root": {
          "title": "Late customer response",
          "notes": "Do not force exactly five causes. Stop at a plausible, actionable cause supported by evidence.",
          "children": [
            {
              "title": "Why 1 · Request waited",
              "children": [
                {
                  "title": "Why 2 · Ownership unclear",
                  "children": [{"title":"Why 3 · No triage rule","children":[{"title":"Why 4 · Process changed","children":[{"title":"Why 5 · Review missed","labels":["Hypothesis"],"notes":"Check whether this explanation fits actual evidence."}]}]}]
                }
              ]
            },
            {"title":"Evidence","children":[{"title":"Request timestamps"},{"title":"Assignment records"},{"title":"Process change notes"}]},
            {"title":"Countermeasure","children":[{"title":"Assign triage owner"},{"title":"Document routing rule"},{"title":"Review response time"}]}
          ]
        },
        "skeleton": "logicLeft",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "incident-retrospective",
    "name": "Incident Retrospective",
    "category": "Operations",
    "subtitle": "Review impact, response, evidence and corrective action.",
    "sheets": [
      {
        "name": "Incident timeline",
        "root": {
          "title": "Service interruption review",
          "notes": "Use actual timestamps and verified observations. Keep uncertainty visible.",
          "children": [
            {"title":"Detection","children":[{"title":"Monitoring signal"},{"title":"Initial report"}]},
            {"title":"Assessment","children":[{"title":"Scope affected"},{"title":"Confirm severity"}]},
            {"title":"Response","children":[{"title":"Assign coordinator"},{"title":"Apply mitigation"}]},
            {"title":"Recovery","children":[{"title":"Validate service"},{"title":"Communicate restoration"}]},
            {"title":"Follow-up","children":[{"title":"Collect evidence"},{"title":"Document decisions"}]}
          ]
        },
        "skeleton": "timelineHorizontalUp",
        "theme": "graphite"
      },
      {
        "name": "Learning review",
        "root": {
          "title": "Make recurrence less likely",
          "notes": "Create action items with owners and success criteria. Focus on system conditions rather than blame.",
          "children": [
            {"title":"Detection","children":[{"title":"Alert quality"},{"title":"Visibility gaps"}]},
            {"title":"Response","children":[{"title":"Role clarity"},{"title":"Runbook accuracy"}]},
            {"title":"Dependencies","children":[{"title":"Change coordination"},{"title":"External assumptions"}]},
            {"title":"Validation","children":[{"title":"Test coverage"},{"title":"Rollback readiness"}]},
            {"title":"Actions","children":[{"title":"Improve detection","task":{"assignee":"Operations","progress":0}},{"title":"Practice recovery","task":{"assignee":"Team","progress":0}}]}
          ]
        },
        "skeleton": "fishboneLeft",
        "theme": "graphite"
      }
    ]
  },
  {
    "id": "process-map",
    "name": "Process Map",
    "category": "Operations",
    "subtitle": "Document a repeatable workflow with inputs and quality checks.",
    "sheets": [
      {
        "name": "Workflow",
        "root": {
          "title": "Handle a customer request",
          "notes": "Add decision rules, responsibilities and expected outputs at each stage.",
          "children": [
            {"title":"Receive","children":[{"title":"Capture request"},{"title":"Confirm contact"}]},
            {"title":"Triage","children":[{"title":"Classify need"},{"title":"Set priority"}]},
            {"title":"Investigate","children":[{"title":"Collect context"},{"title":"Reproduce issue"}]},
            {"title":"Resolve","children":[{"title":"Apply solution"},{"title":"Verify result"}]},
            {"title":"Close","children":[{"title":"Confirm outcome"},{"title":"Record learning"}]}
          ]
        },
        "skeleton": "timelineHorizontalDown",
        "theme": "ocean"
      },
      {
        "name": "Standard operating procedure",
        "root": {
          "title": "Customer request playbook",
          "notes": "Use this hierarchical table to keep inputs and outputs visible under each activity.",
          "children": [
            {"title":"Receive","children":[{"title":"Input","children":[{"title":"Customer message"},{"title":"Context"}]},{"title":"Output","children":[{"title":"Tracked request"},{"title":"Acknowledgement"}]}]},
            {"title":"Triage","children":[{"title":"Input","children":[{"title":"Request details"}]},{"title":"Output","children":[{"title":"Priority"},{"title":"Assigned owner"}]}]},
            {"title":"Resolve","children":[{"title":"Input","children":[{"title":"Reproduction steps"}]},{"title":"Output","children":[{"title":"Solution"},{"title":"Validation"}]}]},
            {"title":"Close","children":[{"title":"Input","children":[{"title":"Confirmed outcome"}]},{"title":"Output","children":[{"title":"Record"},{"title":"Follow-up action"}]}]}
          ]
        },
        "skeleton": "treeTable",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "quality-checklist",
    "name": "Quality Checklist",
    "category": "Operations",
    "subtitle": "Define inspection criteria and corrective actions.",
    "sheets": [
      {
        "name": "Quality controls",
        "root": {
          "title": "Document quality review",
          "notes": "Mark a check complete only when its evidence is available. Add corrective actions for failed criteria.",
          "children": [
            {"title":"Content","children":[{"title":"Check","children":[{"title":"Complete sections"},{"title":"Accurate claims"}]},{"title":"Evidence","children":[{"title":"Reviewed source notes"},{"title":"Approved outline"}]}]},
            {"title":"Presentation","children":[{"title":"Check","children":[{"title":"Readable text"},{"title":"Consistent formatting"}]},{"title":"Evidence","children":[{"title":"Visual inspection"},{"title":"Export preview"}]}]},
            {"title":"Delivery","children":[{"title":"Check","children":[{"title":"Correct file format"},{"title":"Working links"}]},{"title":"Evidence","children":[{"title":"Open exported file"},{"title":"Confirm recipient needs"}]}]}
          ]
        },
        "skeleton": "treeTableVertical",
        "theme": "forest"
      }
    ]
  },
  {
    "id": "organization-chart",
    "name": "Organization Chart",
    "category": "Teams",
    "subtitle": "Show responsibility and reporting lines across functions.",
    "sheets": [
      {
        "name": "Organization",
        "root": {
          "title": "Studio leadership",
          "notes": "Replace role names with actual responsibilities. Avoid listing sensitive personal information.",
          "children": [
            {"title":"Product","children":[{"title":"Research","children":[{"title":"Customer insight"}]},{"title":"Design","children":[{"title":"Experience design"}]}]},
            {"title":"Engineering","children":[{"title":"Platform","children":[{"title":"Infrastructure"}]},{"title":"Applications","children":[{"title":"Native products"}]}]},
            {"title":"Operations","children":[{"title":"Finance","children":[{"title":"Budget"}]},{"title":"People","children":[{"title":"Hiring and support"}]}]}
          ]
        },
        "skeleton": "organization",
        "theme": "ocean"
      }
    ]
  },
  {
    "id": "stakeholder-map",
    "name": "Stakeholder Map",
    "category": "Teams",
    "subtitle": "Plan engagement based on interest and influence.",
    "sheets": [
      {
        "name": "Stakeholders",
        "root": {
          "title": "New internal tool rollout",
          "notes": "Assess stakeholder needs, not personal worth. Update the map as priorities change.",
          "children": [
            {"title":"High influence · High interest","labels":["Manage closely"],"children":[{"title":"Sponsor"},{"title":"Team leads"}]},
            {"title":"High influence · Low interest","labels":["Keep satisfied"],"children":[{"title":"Department head"},{"title":"Budget owner"}]},
            {"title":"Low influence · High interest","labels":["Keep informed"],"children":[{"title":"Early adopters"},{"title":"Support agents"}]},
            {"title":"Low influence · Low interest","labels":["Monitor"],"children":[{"title":"Adjacent teams"},{"title":"Occasional users"}]}
          ]
        },
        "skeleton": "matrixColumn",
        "theme": "lavender"
      }
    ]
  },
  {
    "id": "team-charter",
    "name": "Team Charter",
    "category": "Teams",
    "subtitle": "Make purpose, working agreements and decision rights clear.",
    "sheets": [
      {
        "name": "Charter",
        "root": {
          "title": "Cross-functional project team",
          "notes": "Discuss each agreement together; revisit it as the team learns.",
          "children": [
            {"title":"Purpose","children":[{"title":"Deliver useful outcomes"},{"title":"Share learning"}]},
            {"title":"Roles","children":[{"title":"Product owns priorities"},{"title":"Design owns experience"},{"title":"Engineering owns implementation"}]},
            {"title":"Working agreements","children":[{"title":"Write down decisions"},{"title":"Respect focus time"},{"title":"Surface blockers early"}]},
            {"title":"Decision rules","children":[{"title":"Seek relevant input"},{"title":"Assign a clear owner"},{"title":"Record rationale"}]},
            {"title":"Cadence","children":[{"title":"Weekly planning"},{"title":"Regular review"},{"title":"Monthly retrospective"}]},
            {"title":"Success","children":[{"title":"Customer value"},{"title":"Quality"},{"title":"Healthy collaboration"}]}
          ]
        },
        "skeleton": "mindmap",
        "theme": "aurora"
      }
    ]
  },
  {
    "id": "raci",
    "name": "Responsibility Matrix",
    "category": "Teams",
    "subtitle": "Clarify who is responsible, accountable, consulted and informed.",
    "sheets": [
      {
        "name": "Responsibility matrix",
        "root": {
          "title": "Website launch ownership",
          "notes": "Each deliverable should have one accountable owner. Adapt the roles to your organization.",
          "children": [
            {
              "title": "Requirements",
              "children": [
                {"title":"Responsible","children":[{"title":"Product"}]},
                {"title":"Accountable","children":[{"title":"Project lead"}]},
                {"title":"Consulted","children":[{"title":"Design"},{"title":"Engineering"}]},
                {"title":"Informed","children":[{"title":"Support"}]}
              ]
            },
            {
              "title": "Implementation",
              "children": [
                {"title":"Responsible","children":[{"title":"Engineering"}]},
                {"title":"Accountable","children":[{"title":"Technical lead"}]},
                {"title":"Consulted","children":[{"title":"Design"}]},
                {"title":"Informed","children":[{"title":"Product"}]}
              ]
            },
            {
              "title": "Acceptance",
              "children": [
                {"title":"Responsible","children":[{"title":"QA"}]},
                {"title":"Accountable","children":[{"title":"Project lead"}]},
                {"title":"Consulted","children":[{"title":"Product"},{"title":"Engineering"}]},
                {"title":"Informed","children":[{"title":"Support"}]}
              ]
            }
          ]
        },
        "skeleton": "treeTable",
        "theme": "academic"
      }
    ]
  },
  {
    "id": "retrospective",
    "name": "Team Retrospective",
    "category": "Teams",
    "subtitle": "Reflect on outcomes and choose concrete changes.",
    "sheets": [
      {
        "name": "Retrospective",
        "root": {
          "title": "Improve our next sprint",
          "notes": "Invite each person to contribute. Pick one or two experiments and agree how to evaluate them.",
          "children": [
            {"title":"Keep","children":[{"title":"Early feedback"},{"title":"Small review batches"},{"title":"Clear daily goals"}]},
            {"title":"Stop","children":[{"title":"Unclear handoffs"},{"title":"Last-minute scope changes"}]},
            {"title":"Start","children":[{"title":"Shared decision log"},{"title":"Earlier validation"}]},
            {"title":"Experiments","children":[{"title":"Try a shorter planning meeting","task":{"assignee":"Facilitator","progress":0}},{"title":"Review handoff checklist","task":{"assignee":"Team lead","progress":0}}]}
          ]
        },
        "skeleton": "matrix",
        "theme": "candy"
      }
    ]
  }
]"###;

const MARKERS: &str = r###"[
  {
    "id": "priority",
    "name": "Priority",
    "markers": [
      {"id":"priority-1","name":"Priority 1"},
      {"id":"priority-2","name":"Priority 2"},
      {"id":"priority-3","name":"Priority 3"},
      {"id":"priority-4","name":"Priority 4"},
      {"id":"priority-5","name":"Priority 5"},
      {"id":"priority-6","name":"Priority 6"},
      {"id":"priority-7","name":"Priority 7"}
    ]
  },
  {
    "id": "task",
    "name": "Task Progress",
    "markers": [
      {"id":"task-start","name":"Not started"},
      {"id":"task-1oct","name":"12.5%"},
      {"id":"task-quarter","name":"25%"},
      {"id":"task-3oct","name":"37.5%"},
      {"id":"task-half","name":"50%"},
      {"id":"task-5oct","name":"62.5%"},
      {"id":"task-3quar","name":"75%"},
      {"id":"task-7oct","name":"87.5%"},
      {"id":"task-done","name":"Completed"}
    ]
  },
  {
    "id": "flag",
    "name": "Flag",
    "markers": [
      {"id":"flag-red","name":"Red flag"},
      {"id":"flag-orange","name":"Orange flag"},
      {"id":"flag-yellow","name":"Yellow flag"},
      {"id":"flag-green","name":"Green flag"},
      {"id":"flag-blue","name":"Blue flag"},
      {"id":"flag-purple","name":"Purple flag"}
    ]
  },
  {
    "id": "star",
    "name": "Star",
    "markers": [{"id":"star","name":"Yellow star"},{"id":"star-red","name":"Red star"},{"id":"star-blue","name":"Blue star"},{"id":"star-green","name":"Green star"},{"id":"star-purple","name":"Purple star"}]
  },
  {
    "id": "arrow",
    "name": "Arrow",
    "markers": [{"id":"arrow-up","name":"Up"},{"id":"arrow-right","name":"Right"},{"id":"arrow-down","name":"Down"},{"id":"arrow-left","name":"Left"},{"id":"arrow-up-right","name":"Up right"},{"id":"arrow-down-right","name":"Down right"}]
  },
  {
    "id": "smiley",
    "name": "Smiley",
    "markers": [
      {"id":"smiley-smile","name":"Happy"},
      {"id":"smiley-laugh","name":"Laughing"},
      {"id":"smiley-neutral","name":"Neutral"},
      {"id":"smiley-sad","name":"Sad"},
      {"id":"smiley-angry","name":"Angry"},
      {"id":"smiley-surprise","name":"Surprised"}
    ]
  },
  {
    "id": "symbol",
    "name": "Symbol",
    "markers": [
      {"id":"symbol-check","name":"Check"},
      {"id":"symbol-cross","name":"Cross"},
      {"id":"symbol-question","name":"Question"},
      {"id":"symbol-warning","name":"Warning"},
      {"id":"symbol-info","name":"Information"},
      {"id":"important","name":"Important"}
    ]
  },
  {
    "id": "misc",
    "name": "Miscellaneous",
    "markers": [{"id":"idea","name":"Idea"},{"id":"people","name":"People"},{"id":"heart","name":"Heart"},{"id":"clock","name":"Clock"},{"id":"lock","name":"Lock"},{"id":"lightning","name":"Lightning"}]
  }
]"###;
