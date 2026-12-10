use super::*;
use aexus_core::db::categories::CategoryEdit;
pub(super) use aexus_core::db::categories::register_all_categories as register;

#[derive(Subcommand)]
pub(super) enum Action {
    List,
    Create {
        name: String,
        #[arg(long)]
        parent: Option<String>,
    },
    Rename {
        name: String,
        #[arg(long = "name")]
        new_name: String,
    },
    Move {
        name: String,
        #[arg(long, conflicts_with = "root", required_unless_present = "root")]
        parent: Option<String>,
        #[arg(long)]
        root: bool,
    },
    Delete {
        name: String,
        #[arg(long)]
        recursive: bool,
    },
}

pub(super) fn run(db: &AexusDatabase, output: &Output, action: Action) -> Result<()> {
    let result = match action {
        Action::List => {
            let entries = db.list_library_categories()?;
            return output.emit(&entries, || entries.iter().map(|c| c.name.as_str()).collect::<Vec<_>>().join("\n"));
        }
        Action::Create { name, parent } => {
            let category = db.create_library_category(&name, parent.as_deref())?;
            let value = json!({"operation":"create","id":category.name,"name":category.name,"parentName":category.parent_name,"category":category,"deletedNames":[]});
            return output.emit(&value, || value["id"].as_str().unwrap_or_default().to_owned());
        }
        Action::Rename { name, new_name } => db.edit_library_category(&name, CategoryEdit::Rename(&new_name))?,
        Action::Move { name, parent, .. } => db.edit_library_category(&name, CategoryEdit::Move(parent.as_deref()))?,
        Action::Delete { name, recursive } => db.edit_library_category(&name, CategoryEdit::Delete { recursive })?,
    };
    output.emit(&result, || result.to_string())
}
