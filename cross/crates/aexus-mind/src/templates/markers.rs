//! Native marker catalog, aliases, and mutually exclusive marker groups.

use serde_json::{json, Value};
use std::{collections::HashMap, sync::OnceLock};

/// Apply native marker aliases and exclusive groups without rewriting unknown IDs.
pub fn edit_markers(selection:&mut Vec<String>, ids:&[String],add:bool){
    static GROUPS:OnceLock<HashMap<String,String>>=OnceLock::new();
    let groups=GROUPS.get_or_init(||{
        let mut map=HashMap::new();
        for group in MARKER_GROUPS {
            for &(id, _) in group.markers {
                map.insert(id.to_owned(), group.id.to_owned());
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
    Value::Array(
        MARKER_GROUPS
            .iter()
            .map(|group| {
                json!({
                    "id": group.id,
                    "name": group.name,
                    "markers": group.markers.iter().map(|&(id, name)| {
                        json!({"id": id, "name": name})
                    }).collect::<Vec<_>>(),
                })
            })
            .collect(),
    )
}

struct MarkerGroup {
    id: &'static str,
    name: &'static str,
    markers: &'static [(&'static str, &'static str)],
}

const MARKER_GROUPS: &[MarkerGroup] = &[
    MarkerGroup {
        id: "priority",
        name: "Priority",
        markers: &[
            ("priority-1", "Priority 1"),
            ("priority-2", "Priority 2"),
            ("priority-3", "Priority 3"),
            ("priority-4", "Priority 4"),
            ("priority-5", "Priority 5"),
            ("priority-6", "Priority 6"),
            ("priority-7", "Priority 7"),
        ],
    },
    MarkerGroup {
        id: "task",
        name: "Task Progress",
        markers: &[
            ("task-start", "Not started"),
            ("task-1oct", "12.5%"),
            ("task-quarter", "25%"),
            ("task-3oct", "37.5%"),
            ("task-half", "50%"),
            ("task-5oct", "62.5%"),
            ("task-3quar", "75%"),
            ("task-7oct", "87.5%"),
            ("task-done", "Completed"),
        ],
    },
    MarkerGroup {
        id: "flag",
        name: "Flag",
        markers: &[
            ("flag-red", "Red flag"),
            ("flag-orange", "Orange flag"),
            ("flag-yellow", "Yellow flag"),
            ("flag-green", "Green flag"),
            ("flag-blue", "Blue flag"),
            ("flag-purple", "Purple flag"),
        ],
    },
    MarkerGroup {
        id: "star",
        name: "Star",
        markers: &[
            ("star", "Yellow star"),
            ("star-red", "Red star"),
            ("star-blue", "Blue star"),
            ("star-green", "Green star"),
            ("star-purple", "Purple star"),
        ],
    },
    MarkerGroup {
        id: "arrow",
        name: "Arrow",
        markers: &[
            ("arrow-up", "Up"),
            ("arrow-right", "Right"),
            ("arrow-down", "Down"),
            ("arrow-left", "Left"),
            ("arrow-up-right", "Up right"),
            ("arrow-down-right", "Down right"),
        ],
    },
    MarkerGroup {
        id: "smiley",
        name: "Smiley",
        markers: &[
            ("smiley-smile", "Happy"),
            ("smiley-laugh", "Laughing"),
            ("smiley-neutral", "Neutral"),
            ("smiley-sad", "Sad"),
            ("smiley-angry", "Angry"),
            ("smiley-surprise", "Surprised"),
        ],
    },
    MarkerGroup {
        id: "symbol",
        name: "Symbol",
        markers: &[
            ("symbol-check", "Check"),
            ("symbol-cross", "Cross"),
            ("symbol-question", "Question"),
            ("symbol-warning", "Warning"),
            ("symbol-info", "Information"),
            ("important", "Important"),
        ],
    },
    MarkerGroup {
        id: "misc",
        name: "Miscellaneous",
        markers: &[
            ("idea", "Idea"),
            ("people", "People"),
            ("heart", "Heart"),
            ("clock", "Clock"),
            ("lock", "Lock"),
            ("lightning", "Lightning"),
        ],
    },
];
