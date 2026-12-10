//! Catalog expansion, lookup, and Unicode-insensitive search.

use super::{seeds::seeds, CatalogEntry, Template, TopicSeed};
use crate::Skeleton;
use anyhow::Result;
use serde_json::{json, Value};
use std::sync::OnceLock;

impl TopicSeed {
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
    let (title, family) = skeleton.catalog_label();
    words.extend([skeleton.as_key(), title, family]);
}

impl Template {
    pub(super) fn metadata(&self) -> Value {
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

pub(super) fn entries() -> &'static [Template] {
    static STORE: OnceLock<Vec<Template>> = OnceLock::new();
    STORE.get_or_init(|| {
        let catalog = seeds();
        let mut templates: Vec<Template> = Vec::with_capacity(catalog.len());
        for entry in catalog {
            let template = match entry {
                CatalogEntry::Authored(template) => template,
                CatalogEntry::Variant { variant, sample } => {
                    let sample_id = format!("structure-{}", sample.as_key());
                    let mut template = templates.iter().find(|t| t.id == sample_id)
                        .expect("structure example must precede its variants").clone();
                    let name = variant.catalog_label().0;
                    template.id = format!("structure-{}", variant.as_key());
                    template.name = name.to_owned();
                    let sheet = &mut template.sheets[0];
                    sheet.name = name.to_owned();
                    sheet.skeleton = variant;
                    template
                }
            };
            templates.push(template);
        }
        templates
    })
}
pub(super) fn find(key: &str) -> Option<&'static Template> {
    let key = key.trim();
    entries()
        .iter()
        .find(|t| t.id.eq_ignore_ascii_case(key))
        .or_else(|| entries().iter().find(|t| t.name.eq_ignore_ascii_case(key)))
}
pub fn canonical_id(value:&str)->Option<&'static str> {find(value).map(|t|t.id.as_str())}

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
