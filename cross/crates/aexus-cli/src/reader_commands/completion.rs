use super::{Cli, Output};
use anyhow::{bail, Result};
use clap::{Arg, Command, CommandFactory};
use std::collections::BTreeSet;
use std::ffi::OsString;
use std::io::{self, Write};

pub(super) fn script(out: &Output, shell: &str) -> Result<()> {
    let script = match shell {
        "bash" => {
            r#"_aexus_reader_complete() {
    local cur candidate
    local -a prior
    cur="${COMP_WORDS[COMP_CWORD]}"
    prior=()
    if (( COMP_CWORD > 1 )); then prior=("${COMP_WORDS[@]:1:COMP_CWORD-1}"); fi
    COMPREPLY=()
    while IFS= read -r candidate; do
        COMPREPLY+=("$candidate")
    done < <(command aexus-reader __complete -- "$cur" "${prior[@]}")
}
complete -o bashdefault -o default -F _aexus_reader_complete aexus-reader
"#
        }
        "zsh" => {
            r#"#compdef aexus-reader
_aexus_reader_complete() {
    local -a prior candidates
    prior=()
    if (( CURRENT > 2 )); then prior=("${(@)words[2,CURRENT-1]}"); fi
    candidates=("${(@f)$(command aexus-reader __complete -- "${words[CURRENT]}" "${prior[@]}")}")
    if (( ${#candidates} )) && [[ -n "${candidates[1]}" ]]; then
        compadd -Q -- "${candidates[@]}"
    else
        _files
    fi
}
if [[ "${funcstack[1]}" == _aexus-reader ]]; then
    _aexus_reader_complete "$@"
else
    compdef _aexus_reader_complete aexus-reader
fi
"#
        }
        "fish" => {
            r#"function __aexus_reader_complete
    set -l previous (commandline -opc)
    set -e previous[1]
    set -l current (commandline -ct)
    if not set -q current[1]
        set current ''
    end
    command aexus-reader __complete -- "$current" $previous
end
complete -c aexus-reader -a '(__aexus_reader_complete)'
"#
        }
        _ => bail!("select bash, zsh or fish"),
    };
    if out.json || out.jsonl {
        out.emit(
            &serde_json::json!({"shell":shell, "script":script}),
            String::new,
        )
    } else {
        io::stdout().lock().write_all(script.as_bytes())?;
        Ok(())
    }
}

fn option<'a>(command: &'a Command, raw: &str) -> Option<&'a Arg> {
    if let Some(name) = raw.strip_prefix("--") {
        return command.get_arguments().find(|a| {
            a.get_long() == Some(name)
                || a.get_all_aliases()
                    .is_some_and(|aliases| aliases.contains(&name))
        });
    }
    let mut chars = raw.strip_prefix('-')?.chars();
    let short = chars.next()?;
    if chars.next().is_some() {
        return None;
    }
    command.get_arguments().find(|a| {
        a.get_short() == Some(short)
            || a.get_all_short_aliases()
                .is_some_and(|aliases| aliases.contains(&short))
    })
}

fn enum_values(arg: &Arg, word: &str, name: &str, out: &mut BTreeSet<String>) {
    for value in arg.get_possible_values() {
        if !value.is_hide_set() && value.get_name().starts_with(word) {
            out.insert(format!("{name}{}", value.get_name()));
        }
    }
}

/// Only command grammar is inspected. Completion never opens the library, connects to a host,
/// or executes a partially entered command. Unknown values fall back to the shell's file matcher.
pub(super) fn candidates(words: &[OsString]) -> Result<()> {
    let Some((current, previous)) = words.split_first() else {
        return Ok(());
    };
    let current = current.to_string_lossy();
    let mut root = Cli::command();
    root.build();
    let mut cmd = &root;
    let mut pending = None;
    let mut positional_only = false;
    let mut position = 0;
    for word in previous {
        let word = word.to_string_lossy();
        if pending.take().is_some() {
            continue;
        }
        if word == "--" {
            positional_only = true;
            continue;
        }
        if !positional_only {
            if word.starts_with('-') {
                let (name, attached) = word
                    .split_once('=')
                    .map_or((word.as_ref(), false), |(name, _)| (name, true));
                pending =
                    option(cmd, name).filter(|arg| !attached && arg.get_action().takes_values());
                continue;
            }
            if let Some(child) = cmd.get_subcommands().find(|child| {
                child.get_name() == word.as_ref()
                    || child.get_all_aliases().any(|alias| alias == word.as_ref())
            }) {
                cmd = child;
                position = 0;
                continue;
            }
        }
        position += 1;
    }
    let mut matches = BTreeSet::new();
    if let Some(arg) = pending {
        enum_values(arg, &current, "", &mut matches);
    } else if let Some((name, value)) = current
        .split_once('=')
        .filter(|(name, _)| name.starts_with("--") && !positional_only)
    {
        if let Some(arg) = option(cmd, name) {
            enum_values(arg, value, &format!("{name}="), &mut matches);
        }
    } else {
        if !positional_only {
            if !current.starts_with('-') {
                for child in cmd.get_subcommands().filter(|child| !child.is_hide_set()) {
                    for name in std::iter::once(child.get_name()).chain(child.get_all_aliases()) {
                        if name.starts_with(current.as_ref()) {
                            matches.insert(name.to_owned());
                        }
                    }
                }
            }
            if current.starts_with('-') || current.is_empty() {
                for arg in cmd.get_arguments().filter(|arg| !arg.is_hide_set()) {
                    let longs = arg
                        .get_long()
                        .into_iter()
                        .chain(arg.get_all_aliases().unwrap_or_default());
                    let shorts = arg
                        .get_short()
                        .into_iter()
                        .chain(arg.get_all_short_aliases().unwrap_or_default());
                    for flag in longs
                        .map(|long| format!("--{long}"))
                        .chain(shorts.map(|short| format!("-{short}")))
                    {
                        if flag.starts_with(current.as_ref()) {
                            matches.insert(flag);
                        }
                    }
                }
            }
        }
        if !current.starts_with('-') || positional_only {
            if let Some(arg) = cmd.get_positionals().nth(position) {
                enum_values(arg, &current, "", &mut matches);
            }
        }
    }
    let mut writer = io::stdout().lock();
    for candidate in matches {
        writeln!(writer, "{candidate}")?;
    }
    Ok(())
}
