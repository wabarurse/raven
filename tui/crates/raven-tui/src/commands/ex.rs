//! `:` commands (v2 §1.2, §1.3): the parser and the registry, by name. A phase that adds
//! commands adds a table next to [`CORE`] and lists it in [`TABLES`] — V5 brings the editor's
//! (`:e`, `:s`, `:set`, `:attach` …).
//!
//! A line is `[count] name[!] [args]`: `:q`, `:settings check`, `:rename new title`, `:12`. A
//! name may be shortened to any prefix at least [`ExSpec::min`] long, as vim's `:q` for `:quit`.

use crate::app::App;
use crate::event::{Command, StoreRequest};
use crate::screens::list::{self, ListMode};
use crate::shell::{self, Page, toast};

pub struct ExSpec {
    pub name: &'static str,
    /// The shortest prefix that names it.
    pub min: usize,
    /// As `:help` lists it.
    pub title: &'static str,
    /// Runs with the rest of the line after the name, and whether `!` followed it.
    pub run: fn(&mut App, &str, bool) -> Vec<Command>,
}

const TABLES: &[&[ExSpec]] = &[CORE, EDITOR];

pub fn all() -> impl Iterator<Item = &'static ExSpec> {
    TABLES.iter().flat_map(|table| table.iter())
}

/// The command a typed name means: an exact name, else the first whose prefix it is.
pub fn find(name: &str) -> Option<&'static ExSpec> {
    all().find(|spec| spec.name == name).or_else(|| {
        all().find(|spec| {
            name.len() >= spec.min && name.len() <= spec.name.len() && spec.name.starts_with(name)
        })
    })
}

/// Tab on the command row: the first command name that starts with what is typed.
pub fn complete(typed: &str) -> Option<&'static str> {
    if typed.is_empty() {
        return None;
    }
    all().map(|spec| spec.name).find(|name| name.starts_with(typed) && *name != typed)
}

/// A command line split into its name, `!` and arguments. A line of digits is a row number.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Parsed<'a> {
    Line(usize),
    Named { name: &'a str, bang: bool, args: &'a str },
}

pub fn parse(line: &str) -> Option<Parsed<'_>> {
    let line = line.trim().trim_start_matches(':').trim_start();
    if line.is_empty() {
        return None;
    }
    if line.bytes().all(|b| b.is_ascii_digit()) {
        return line.parse().ok().map(Parsed::Line);
    }
    let end = line.find(|c: char| !c.is_ascii_alphabetic()).unwrap_or(line.len());
    let (name, rest) = line.split_at(end);
    if name.is_empty() {
        return Some(Parsed::Named { name: rest.trim(), bang: false, args: "" });
    }
    let (bang, rest) = match rest.strip_prefix('!') {
        Some(rest) => (true, rest),
        None => (false, rest),
    };
    Some(Parsed::Named { name, bang, args: rest.trim() })
}

/// Runs a command line from the command row.
pub fn run(app: &mut App, line: &str) -> Vec<Command> {
    match parse(line) {
        None => Vec::new(),
        Some(Parsed::Line(n)) => {
            if *shell::top(app) == Page::List {
                list::go_to(app, n.saturating_sub(1));
            }
            Vec::new()
        }
        Some(Parsed::Named { name, bang, args }) => match find(name) {
            Some(spec) => (spec.run)(app, args, bang),
            None => {
                toast::error(app, &format!("not a command: {name}"));
                Vec::new()
            }
        },
    }
}

/// Tab on a `:` line: the line completed, or `None` when nothing fits. After a command name
/// and a blank: a note title (`:e`, `:rename`), an option (`:set`), a table operation
/// (`:table`), a path (`:attach`, `:export`).
pub fn complete_line(app: &App, typed: &str) -> Option<String> {
    let Some((name, rest)) = typed.split_once(' ') else {
        return complete(typed).map(str::to_owned);
    };
    let spec = find(name)?;
    let rest = rest.trim_start();
    let pick = |options: Vec<String>| -> Option<String> {
        let lower = rest.to_lowercase();
        options.into_iter().find(|option| option.to_lowercase().starts_with(&lower) && *option != rest)
    };
    let done = match spec.name {
        "edit" => pick(app.notes.iter().map(|note| note.title.clone()).collect()),
        "set" => pick(SET_OPTIONS.iter().map(|option| (*option).to_owned()).collect()),
        "table" => pick(raven_core::editor::TABLE_MENU.iter().map(|label| (*label).to_owned()).collect()),
        "attach" | "export" => complete_path(rest),
        _ => None,
    }?;
    Some(format!("{name} {done}"))
}

/// The first entry of the directory typed so far that continues the path.
fn complete_path(typed: &str) -> Option<String> {
    let home = std::env::var("HOME").unwrap_or_default();
    let expanded = match typed.strip_prefix("~/") {
        Some(rest) => format!("{home}/{rest}"),
        None => typed.to_owned(),
    };
    let (dir, stem) = match expanded.rfind('/') {
        Some(at) => (&expanded[..=at], &expanded[at + 1..]),
        None => ("./", expanded.as_str()),
    };
    let mut names: Vec<(String, bool)> = std::fs::read_dir(dir)
        .ok()?
        .flatten()
        .filter_map(|entry| {
            let name = entry.file_name().to_string_lossy().into_owned();
            (name.starts_with(stem) && !name.starts_with('.')).then(|| (name, entry.path().is_dir()))
        })
        .collect();
    names.sort();
    let (name, is_dir) = names.into_iter().next()?;
    let typed_dir = match typed.rfind('/') {
        Some(at) => &typed[..=at],
        None => "",
    };
    Some(format!("{typed_dir}{name}{}", if is_dir { "/" } else { "" }))
}

/// What `:set` takes (§1.3).
pub const SET_OPTIONS: &[&str] = &[
    "raw",
    "noraw",
    "number",
    "nonumber",
    "nu",
    "nonu",
    "relativenumber",
    "norelativenumber",
    "rnu",
    "nornu",
    "wrap",
    "nowrap",
    "scrolloff=",
    "so=",
];

// --- the commands -------------------------------------------------------------------------------

const CORE: &[ExSpec] = &[
    ExSpec { name: "quit", min: 1, title: "back a page; on the list, quit", run: quit },
    ExSpec { name: "qall", min: 2, title: "quit raven", run: |app, _, _| app.quit() },
    ExSpec { name: "wq", min: 2, title: "save and go back (on the list, quit)", run: quit },
    ExSpec { name: "xit", min: 1, title: "save and go back (on the list, quit)", run: quit },
    ExSpec { name: "write", min: 1, title: "save the note now", run: |app, _, _| app.flush_draft() },
    ExSpec { name: "sync", min: 2, title: "sync now", run: |app, _, _| app.run_command("sync.now") },
    ExSpec { name: "settings", min: 5, title: "edit settings.toml (`check`: what is in use)", run: settings },
    ExSpec { name: "trash", min: 2, title: "the notes in the trash; in a note, trash it", run: trash },
    ExSpec {
        name: "help",
        min: 1,
        title: "the keys of this page",
        run: |app, _, _| app.run_command("help.open"),
    },
    ExSpec {
        name: "refine",
        min: 3,
        title: "refine the note (or the selection)",
        run: |app, _, _| on_note(app, "note.refine"),
    },
    ExSpec { name: "export", min: 3, title: "export the note as pdf (`:export path` at once)", run: export },
    ExSpec {
        name: "share",
        min: 2,
        title: "the share settings: public / private, open in browser, export pdf",
        run: |app, _, _| app.run_command("note.share"),
    },
    ExSpec { name: "unshare", min: 3, title: "make the note private", run: |app, _, _| share(app, false) },
    ExSpec {
        name: "link",
        min: 2,
        title: "copy the note's public link",
        run: |app, _, _| on_note(app, "note.copy_link"),
    },
    ExSpec {
        name: "open",
        min: 2,
        title: "open the note's public page in the browser",
        run: |app, _, _| on_note(app, "note.open_in_browser"),
    },
    ExSpec { name: "rename", min: 3, title: "rename the note (links to it follow)", run: rename },
    ExSpec {
        name: "table",
        min: 2,
        title: "a table cell's operations: insert / delete / move a row or column, align",
        run: table,
    },
    ExSpec {
        name: "attach",
        min: 2,
        title: "attach files to the note (a path prompt)",
        run: |app, _, _| on_note(app, "note.attach"),
    },
    ExSpec {
        name: "reuse",
        min: 3,
        title: "put an attachment already stored in the note",
        run: |app, _, _| on_note(app, "note.reuse_attachment"),
    },
];

/// The editor page's commands (v2 §1.3, V5). The engine runs the editing ones itself (`:s`,
/// `:d`, `:m`, `:t`, `:j`, `:>`, `:noh`, `:u`, `:red`, `:{n}`); these are the rest.
const EDITOR: &[ExSpec] = &[
    ExSpec { name: "edit", min: 1, title: "open or make a note by title (Tab completes)", run: edit },
    ExSpec { name: "set", min: 2, title: "raw / noraw, nu / rnu (line numbers)", run: set },
    ExSpec { name: "suspend", min: 3, title: "suspend raven (job control; fg comes back)", run: suspend },
];

/// `:e title`: the note of that title (or the closest), else a new one with it.
fn edit(app: &mut App, args: &str, _: bool) -> Vec<Command> {
    let wanted = args.trim();
    if wanted.is_empty() {
        toast::error(app, ":e takes a note title");
        return Vec::new();
    }
    let lower = wanted.to_lowercase();
    let found = app
        .notes
        .iter()
        .find(|note| note.title.to_lowercase() == lower)
        .or_else(|| app.notes.iter().find(|note| note.title.to_lowercase().starts_with(&lower)))
        .or_else(|| app.notes.iter().find(|note| note.title.to_lowercase().contains(&lower)))
        .map(|note| note.id.clone());
    match found {
        Some(id) => app.open_note(&id),
        None => {
            let mut commands = app.flush_draft();
            commands.push(Command::Store(StoreRequest::CreateTitled { title: wanted.to_owned() }));
            commands
        }
    }
}

/// `:set raw` / `noraw` (every line as source / live preview), `nu`, `rnu`, `nonu`, `nornu`,
/// `so=N` / `scrolloff=N` (rows kept under and over the cursor; `so?` says it).
fn set(app: &mut App, args: &str, _: bool) -> Vec<Command> {
    use raven_core::editor::Mode;
    let mut commands = Vec::new();
    for option in args.split_whitespace() {
        match option {
            "raw" => commands.extend(crate::screens::note::set_mode(app, Mode::Source)),
            "noraw" => commands.extend(crate::screens::note::set_mode(app, Mode::Live)),
            "nu" | "number" => app.vim.numbers = true,
            "nonu" | "nonumber" => {
                app.vim.numbers = false;
                app.vim.relative = false;
            }
            "rnu" | "relativenumber" => {
                app.vim.numbers = true;
                app.vim.relative = true;
            }
            "nornu" | "norelativenumber" => app.vim.relative = false,
            "so?" | "scrolloff?" => {
                toast::info(app, &format!("scrolloff={}", app.vim.scrolloff));
            }
            _ if option.starts_with("so=") || option.starts_with("scrolloff=") => {
                let value = option.split_once('=').map(|(_, value)| value).unwrap_or_default();
                match value.parse::<u16>() {
                    Ok(rows) => {
                        app.vim.scrolloff = rows;
                        app.vim.engine.options.scrolloff = usize::from(rows);
                    }
                    Err(_) => toast::error(app, &format!("scrolloff takes a number of lines: {option}")),
                }
            }
            "wrap" => {}
            "nowrap" => toast::error(app, "nowrap is not available: notes always wrap"),
            other => toast::error(app, &format!("unknown option: {other}")),
        }
    }
    if args.trim().is_empty() {
        let mode = app.note.as_ref().map(|open| open.editor.mode());
        let raw = if mode == Some(Mode::Source) { "raw" } else { "noraw" };
        let nu = match (app.vim.numbers, app.vim.relative) {
            (true, true) => "rnu",
            (true, false) => "nu",
            _ => "nonu",
        };
        toast::info(app, &format!("{raw} {nu} wrap scrolloff={}", app.vim.scrolloff));
    }
    app.sync_viewport();
    commands
}

fn suspend(_: &mut App, _: &str, _: bool) -> Vec<Command> {
    vec![Command::Suspend]
}

/// `:q` — back a page; the list is the root, so there it quits (in `:trash`, back to notes).
/// `:q!` in the editor first undoes what was changed since the note was opened (§1.3).
fn quit(app: &mut App, _: &str, bang: bool) -> Vec<Command> {
    if bang && *shell::top(app) == Page::Editor {
        return crate::vim_editor::discard(app);
    }
    match shell::top(app) {
        Page::List if app.list.backlinks.is_some() => list::leave_backlinks(app),
        Page::List if app.list.mode == ListMode::Trash => {
            list::set_mode(app, ListMode::Notes);
            Vec::new()
        }
        Page::List => app.quit(),
        Page::Viewer => app.run_command("viewer.close"),
        _ => shell::back(app),
    }
}

/// A command that acts on the note in the editor; elsewhere it says so.
fn on_note(app: &mut App, id: &str) -> Vec<Command> {
    if app.note.is_none() {
        toast::error(app, "open a note first");
        return Vec::new();
    }
    app.set_focus(crate::screens::NOTE);
    app.run_command(id)
}

/// `:settings` opens settings.toml in `$VISUAL` / `$EDITOR` / `vi` and applies it on return;
/// `:settings check` says what is in use and syncs once to try the server and token.
fn settings(app: &mut App, args: &str, _: bool) -> Vec<Command> {
    match args {
        "" => vec![Command::EditSettings],
        "check" => {
            let file = match &app.notice {
                Some(notice) if notice.starts_with("settings.toml") => notice.clone(),
                _ => "settings.toml ok".to_owned(),
            };
            let server =
                if app.sync.server.is_empty() { "no server".to_owned() } else { app.sync.server.clone() };
            let token = if app.sync.token.is_empty() { "no api_token" } else { "api_token set" };
            let sync = if app.sync.enabled { app.sync.label(app.now) } else { "sync off".to_owned() };
            toast::info(app, &format!("{file} · {server} · {token} · {sync}"));
            app.run_command("sync.now")
        }
        other => {
            toast::error(app, &format!(":settings takes nothing or `check`, not “{other}”"));
            Vec::new()
        }
    }
}

/// `:trash` — on the list, the trashed notes (Enter restores, `dd` deletes forever); in a note,
/// the note goes to the trash and the editor closes.
fn trash(app: &mut App, _: &str, _: bool) -> Vec<Command> {
    match app.note.as_ref().map(|open| open.id.clone()) {
        Some(id) if shell::has(app, &Page::Editor) => {
            let commands = shell::trash(app, &id);
            list::trashed(app, &id);
            commands
        }
        _ => {
            while *shell::top(app) != Page::List {
                let _ = shell::back(app);
            }
            list::set_mode(app, ListMode::Trash);
            Vec::new()
        }
    }
}

/// `:export` opens the path prompt; `:export path` exports there straight away.
fn export(app: &mut App, args: &str, _: bool) -> Vec<Command> {
    let mut commands = on_note(app, "note.export_pdf");
    if !args.is_empty()
        && let Some(prompt) = &mut app.export.prompt
    {
        prompt.path = args.to_owned();
        prompt.selected = false;
        commands.extend(crate::export::confirm(app));
    }
    commands
}

/// `:share` / `:unshare`: the note's public link on or off (P1).
fn share(app: &mut App, on: bool) -> Vec<Command> {
    let Some(id) = app.note.as_ref().map(|open| open.id.clone()) else {
        toast::error(app, "open a note first");
        return Vec::new();
    };
    crate::share::set_public(app, &id, on)
}

/// `:table {action}` (E14): the operation on the cell last right-clicked, else the cell the
/// cursor is in. Alone, it says which operations the cell allows.
fn table(app: &mut App, args: &str, _: bool) -> Vec<Command> {
    use raven_core::editor::TABLE_MENU;
    let Some(open) = app.note.as_mut() else {
        toast::error(app, "open a note first");
        return Vec::new();
    };
    let menu = match open.table_menu.take() {
        Some(menu) => Some(menu),
        None => crate::screens::note::table_menu_at_cursor(app),
    };
    let Some(menu) = menu else {
        toast::error(app, "the cursor is not in a table");
        return Vec::new();
    };
    if args.is_empty() {
        let allowed: Vec<&str> = menu.items.iter().filter(|(_, on)| *on).map(|(label, _)| *label).collect();
        toast::info(app, &format!("table: {}", allowed.join(" · ")));
        return Vec::new();
    }
    let Some(item) = TABLE_MENU.iter().position(|label| *label == args) else {
        toast::error(app, &format!("not a table operation: {args}"));
        return Vec::new();
    };
    if !menu.items.get(item).is_some_and(|(_, on)| *on) {
        toast::error(app, &format!("{args} is not possible here"));
        return Vec::new();
    }
    app.set_focus(crate::screens::NOTE);
    crate::screens::note::table_menu(app, &menu, item)
}

/// `:rename title` renames the note (the store rewrites links to it, K4); `:rename` alone edits
/// the title in place.
fn rename(app: &mut App, args: &str, _: bool) -> Vec<Command> {
    let Some(open) = app.note.as_mut() else {
        toast::error(app, "open a note first");
        return Vec::new();
    };
    if args.is_empty() {
        app.set_focus(crate::screens::NOTE);
        return app.run_command("note.rename");
    }
    open.title = args.to_owned();
    let id = open.id.clone();
    let mut commands = app.flush_draft();
    commands.push(Command::Store(StoreRequest::Rename { id, title: args.to_owned() }));
    commands
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_line_is_a_name_a_bang_and_arguments() {
        assert_eq!(parse(":q"), Some(Parsed::Named { name: "q", bang: false, args: "" }));
        assert_eq!(parse("q!"), Some(Parsed::Named { name: "q", bang: true, args: "" }));
        assert_eq!(
            parse("settings check"),
            Some(Parsed::Named { name: "settings", bang: false, args: "check" })
        );
        assert_eq!(parse("rename  a b "), Some(Parsed::Named { name: "rename", bang: false, args: "a b" }));
        assert_eq!(parse(":12"), Some(Parsed::Line(12)));
        assert_eq!(parse("   "), None);
    }

    #[test]
    fn names_shorten_to_their_prefix() {
        assert_eq!(find("q").map(|spec| spec.name), Some("quit"));
        assert_eq!(find("qa").map(|spec| spec.name), Some("qall"));
        assert_eq!(find("tr").map(|spec| spec.name), Some("trash"));
        assert_eq!(find("sett").map(|spec| spec.name), None, "too short: V5's :set must stay free");
        assert_eq!(find("settings").map(|spec| spec.name), Some("settings"));
        assert_eq!(find("x").map(|spec| spec.name), Some("xit"));
        assert_eq!(find("nope").map(|spec| spec.name), None);
        assert_eq!(complete("se"), Some("settings"));
        assert_eq!(complete("settings"), None);
    }

    #[test]
    fn names_are_unique_lowercase_and_their_prefixes_do_not_collide() {
        let mut seen = std::collections::HashSet::new();
        for spec in all() {
            assert!(seen.insert(spec.name), "{} twice", spec.name);
            assert_eq!(spec.name, spec.name.to_lowercase());
            assert!(spec.min >= 1 && spec.min <= spec.name.len(), "{}", spec.name);
            // Its shortest form finds it.
            assert_eq!(find(&spec.name[..spec.min]).map(|found| found.name), Some(spec.name));
        }
    }
}
