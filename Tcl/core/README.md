# Hog core framework — developer guide

`Tcl/core` is the new (experimental) Hog launcher. It replaces the monolithic
`Tcl/launch.tcl` with a small core that **discovers tools, commands and flows
at start-up** and dispatches the command line through a single command tree.
Tools (Vivado, Quartus, Sigasi, ...) plug in by registering themselves; the core
knows nothing about any specific IDE.

It is enabled from `Hog/Do` with:

```sh
USE_EXPERIMENTAL=1 ./Hog/Do <directive> [<project>] [options]
```

Without that variable `Hog/Do` still runs the legacy `Tcl/launch.tcl`.

---

## 1. Files at a glance

| File | Purpose |
|------|---------|
| `launch.tcl`    | Process entry point: init, parse argv, load project, dispatch, map the result to an exit code. |
| `hog.tcl`       | `InitHog` (loads modules, discovers plug-ins, fills the DataStores), `Hog::SourceFile`, `Hog::Do`. |
| `tobj.tcl`      | Typed values (`tobj`, `tlist`, `tdict`) that serialize to JSON. |
| `datastore.tcl` | `DataStore::create` — global key/value namespaces (`Repo`, `Launcher`, `CurrentProject`). |
| `commands.tcl`  | The command tree: nodes, aliases, registration, argv parsing, dispatch, lint. |
| `tools.tcl`     | Tool registration, `Tools::Launch`, `ActiveTool`, procs injected into every tool namespace. |
| `flow.tcl`      | Flows and stages: `Flow::RegisterFlow`, `FlowControl` (stage runner, tokens), `Artifact` (on-disk tokens). |
| `project.tcl`   | `HogProjectObj` and `Projects::*` (read `hog.conf`, parse list files, query files). |
| `listfile.tcl`  | `ListFile::HogFileObj` and the per-extension list-file codecs. |
| `context.tcl`   | **Legacy**, not loaded by `InitHog`. Superseded by `datastore.tcl`. |

Plug-ins live outside `core`:

| Location | Loaded by | Custom? |
|----------|-----------|---------|
| `Hog/Tcl/tools/<tool>/<tool>.tcl` (or `main.tcl`) | `Tools::RegisterFromDir` | no |
| `<repo>/hog-tools/<tool>/<tool>.tcl`               | `Tools::RegisterFromDir -custom` | yes |
| `<repo>/hog-flows/*.tcl`                           | `Flow::RegisterCustomFlows` | yes |
| `Hog/Tcl/commands/*.tcl` and `commands/<dir>/<dir>.tcl` | `Commands::RegisterCommandsDir` | no |
| `<repo>/hog-commands/...` (same layout)            | `Commands::RegisterCommandsDir -custom` | yes |

Load order matters: **tools → custom flows → commands**. Custom flows attach to
tool groups, so tools must exist first.

---

## 2. Life of a call

```
./Hog/Do vivado flow synth example -njobs 8
   │
   ▼  tclsh launch.tcl ...                          (process 1: "tclsh")
   InitHog            source core, register tools/flows/commands, fill Repo/Launcher, Commands::Lint
   Commands::Resolve  argv -> {node, typed_path, args, project, options}  (mirrored to Launcher::)
   Projects::GetInfo + LoadListFiles  -> CurrentProject::Load
   Commands::RunRequest
       ├─ --help?                 -> Help::RenderPath, verdict "help"
       ├─ parse options (cmdline) -> Launcher::Set options <tdict>, apply presets
       └─ Dispatch
            ├─ node.ide is this process  -> _RunInContext -> Node::Run   verdict "ran"
            └─ otherwise                 -> verdict "boot" -> Tools::Launch <ide>
                                                │
                                                ▼  vivado -mode batch -source launch.tcl -tclargs <argv>
                                             (process 2: HOG_ACTIVE_TOOL=vivado)
                                             same steps; now the node is in context and runs inline
```

Key points:

- **The same `launch.tcl` runs in both processes.** The parent sets
  `HOG_ACTIVE_TOOL` before exec'ing the IDE; `Tools::Init` reads it in the
  child and calls `ActiveTool::Set`. The child re-parses the same argv.
- A tool with **no real IDE binary** (no `Launch` proc, e.g. Sigasi) gets the
  injected default `Launch`, which flips `ActiveTool` in the current process.
  `RunRequest` notices it is now in context and re-dispatches inline.
- Verdicts (`ran`/`help`/`usage`/`boot`) are mapped to exit codes **only** in
  `launch.tcl`. Nothing below it should call `exit`. A failed IDE child surfaces
  as errorcode `{HOG_TOOL_FAILED <exit>}` and the parent exits with the child's
  code.
- `Hog::Do <args...>` runs another Hog command as a sub-process
  (`./Hog/Do <args...>`), e.g. to let one tool trigger another tool's flow.
  On failure it throws `{HOG_SPAWN_FAILED <exit>}`.

---

## 3. Typed objects (`tobj.tcl`)

All framework state is stored as typed values so it can be dumped as JSON.
A typed value is a Tcl dict `{__t__ <type> __v__ <value>}` with type one of
`String Number Bool Null Dict List`.

```tcl
set s [tstr "hello"]          ;# String     (also tnum, tbool, tnull)
set x [tinf 42]               ;# infer: Number / Bool / Null / String
tval $s                       ;# -> hello
tnative $obj                  ;# -> plain Tcl value, recursive (Bool -> 1/0)

set l [tlist create a 1 true] ;# elements inferred with tinf
set l [tlist createstr 9 x]   ;# force every element to String ("9" stays a string)
tlist append l [tstr c]       ;# by variable name
tlist foreachval v $l { puts $v }   ;# plain values; `tlist foreach` gives tobjs
tlist length $l ; tlist getval $l 0 ; tlist index $l x ; tlist elemExists $l x

set d [tdict create name [tstr foo]]
tdict set d a b c [tnum 1]    ;# nested path, creates intermediate Dicts
tdict get    $d a b c         ;# -> tobj
tdict getval $d a b c         ;# -> plain value
tdict getor  $d a missing 0   ;# plain value or default
tdict exists $d a b
tdict lappend d items [tstr x]
set d [tdict remove $d a b]   ;# returns the new dict (by value)
tdict for {k v} $d { ... }    ;# v is a tobj

tobj tojson $d -pretty
```

Rules of thumb:

- **Setters take typed values; getters named `get*val`/`Get` return plain Tcl.**
  Passing a plain value to `tdict set`/`tlist create` runs it through `tinf`,
  so `"007"` becomes the Number `007`. Use `tstr`/`createstr` for raw text.
- `tdict for`/`tlist foreach` support `break`, `continue` and `return` from
  the body like the built-ins do.

---

## 4. DataStores (`datastore.tcl`)

`DataStore::create Name` creates a global namespace `::Name` holding one
`tdict`. `InitHog` creates three:

| Store | Holds |
|-------|-------|
| `Repo`           | `repo_path`, `tcl_path`, `top_path`, `projects_dir`, `projects` (all `HogProjectObj`s), `config` (`Top/repo.conf`), `Tag`, paths of the integrated pre/post scripts. |
| `Launcher`       | Launcher metadata, and the parsed request: `directive`, `cmd` (canon), `full_cmd`, `args`, `project`, `project_name`, `options` (parsed tdict), `ide`, `script`. |
| `CurrentProject` | The loaded `HogProjectObj` (see §8) plus anything tools add (`project_file`, `simlib_path`, `ide`, ...). |

API (same for every store):

```tcl
Repo::Get repo_path                   ;# plain value, error CTX_NOT_FOUND if missing
Launcher::GetOr options njobs 4       ;# plain value or default
CurrentProject::Exists project_name
CurrentProject::Set simlib_path $p    ;# value inferred with tinf
CurrentProject::SetStr / SetNum / SetBool / SetNull ...   ;# explicit type
CurrentProject::GetObj ... / GetObjOr ...                 ;# typed object
CurrentProject::Lappend key [tstr x] ; Remove key ; Keys ?path? ; Size
CurrentProject::ToJson -pretty ; SaveJsonToFile f ; SaveToFile f ; LoadFromFile f
```

On `exit`, a trace dumps every store plus exit code and error info as JSON to
`<repo>/.hog_context_launcher_exit.json` (top-level process) or
`.hog_context_ide_exit.json` (inside an IDE). Look there first when debugging.

---

## 5. The command tree (`commands.tcl`)

Everything the user can type is a **node** in one tree, addressed by a dotted
**canon** path (upper case):

| Canon | Kind | Typed as |
|-------|------|----------|
| `HELP`, `LIST`, `HELP.FLOWS`           | command | `help`, `list`, `help flows` |
| `TOOL.VIVADO`                          | tool    | `vivado` (alias added automatically) |
| `TOOL.VIVADO.FLOW.SYNTHESIS`           | flow    | `vivado flow synth <proj>`, or shorthand `synth <proj>` |
| `TOOL.VIVADO.STAGE.Implement`          | stage   | `vivado stage implement <proj>` |
| `TOOL.SIGASI.LINT`                     | tool command | `sigasi lint <proj>` |

Resolution walks the tree one token at a time, resolving aliases at each
level (aliases are scoped to their parent). Tokens are case-insensitive.

**Flow shorthand:** if the first word is not a known command and the second is
a project, the core reads the IDE from that project's `hog.conf` and rewrites
`<flow> <proj>` to `<tool> flow <flow> <proj>`. That is how
`./Hog/Do W example` keeps working. To protect this, top-level commands may not
use the reserved flow names (`CREATE CREATEWORKFLOW WORKFLOW SYNTHESIS SYNTH
IMPLEMENTATION IMPL IMPLEMENT SIMULATION SIMULATE BITSTREAM`).

**Positionals and options:** options may appear anywhere on the command line.
Leftover positional words are available as `Commands::Args` /
`Commands::Arg <i> ?default?`; index 0 is the project (with any `Top/`
prefix stripped). Read these, not `$::argv`.

### Node fields

| Field | Type | Default | Meaning |
|-------|------|---------|---------|
| `name`          | str  | key | Bare name, no dots. |
| `aliases`       | list | — | Alternative names, scoped to the parent. Conflicts are dropped with a warning. |
| `description`   | str  | — | One line for `HELP`. |
| `help`          | str  | — | Longer help text. |
| `script`        | str  | — | Tcl body run at global level (commands) or stage proc name (stages). |
| `stages`        | list | — | Flow stages; `@NAME` splices a sibling flow. Wins over `script`. |
| `options`       | list | — | `cmdline` specs, e.g. `{njobs.arg 4 "Number of jobs."}`. |
| `presets`       | list | — | `{key value ...}` forced into the parsed options; the user cannot override them. |
| `produces` / `requires` | list | — | Artifact contract of a stage (see §7). |
| `ide`           | str  | `tclsh` | Process the node must run in. |
| `requires_proj` | bool | 0 | Error out if no project is given; checks `Top/<proj>/hog.conf` exists. |
| `passthrough`   | bool | 0 | Following tokens are positionals, not sub-command names (e.g. `HELP`). |
| `api`           | bool | 0 | Sets `::HOG_API_MODE` before the banner. |

Parsed options are in `Launcher::Get options <name>` (use `GetOr` for
optional ones). A node with stages inherits the options of every flow it
`@references` and of every stage it names; the **first** spec for a name wins.

### Registering a command

```tcl
# Hog/Tcl/commands/mything.tcl  or  <repo>/hog-commands/mything.tcl
Commands::RegisterCommand MYTHING {
  aliases       {MT}
  description   "Does my thing on a project."
  requires_proj true
  options {
    {verbose          "Be verbose."}
    {out.arg  "build" "Output directory."}
  }
  script {
    set proj [CurrentProject::Get project_name]
    set out  [Launcher::GetOr options out build]
    Msg Info "Doing my thing on $proj into $out"
  }
}

# Sub-command: dotted key, the parent must already exist
Commands::RegisterCommand MYTHING.CLEAN { description "Clean up." script { ... } }
```

Other registration helpers: `Commands::UpdateCommand key dict` (replace in
place), `Commands::RemoveCommand key` (top-level, recursive),
`Commands::AddAlias alias canon`, `Commands::AddNameGuard name reason`.

Introspection: `Commands::GetCommand`, `GetChildren`, `GetCommands ?depth?`,
`GetCommandOptions`, `ProducersOf <artifact>`, `ToolsWithFlow <flow>`,
`CurrentNode`, `CurrentPath`, `ToJson -pretty`.

### Lint

`Commands::Lint` runs at the end of `InitHog` and warns about contradictory
declarations: `script` + `stages`, flows without stages, unknown `@refs`,
circular `@refs`, stages naming procs that do not exist, `requires_proj` nodes
with children but no `passthrough`, and so on. Set `HOG_STRICT=1` to turn the
warnings into a failure — do this in CI and when developing a tool.

---

## 6. Writing a tool (`tools.tcl`)

A tool is a namespace under `::Tools` that calls `Tools::RegisterTool` while
it is being sourced. Minimal example, `<repo>/hog-tools/mysim/mysim.tcl`:

```tcl
namespace eval Tools::Mysim {
  Tools::RegisterTool [namespace current] {
    name        "MySim"
    vendor      "ACME"
    description "ACME command-line simulator."
    ref_name    {mysim}
  }
  # ref_name: names matched against the IDE in hog.conf, also used as aliases.
  # The manifest is a dict, not a script: no comments inside it.

  RegisterFlow SIMULATION {
    aliases     {sim s}
    description "Compile and run the simulation."
    stages      {Compile Run}
    options     {{simset.arg "" "Simulation sets to run."}}
  }

  RegisterStage Compile { description "Compile sources." produces {MYSIM_COMPILED} } {
    set files [Projects::GetProjectFiles [CurrentProject::GetProjectObj] -fileset sources_1 -as paths]
    ...
    FlowControl::Produce MYSIM_COMPILED
  }

  RegisterStage Run { description "Run." requires {MYSIM_COMPILED} } {
    FlowControl::Require MYSIM_COMPILED
    ...
  }

  RegisterCommand version { description "Print version." script { puts [exec mysim --version] } }

  proc Initialize {} {
    if {[auto_execok mysim] eq ""} { Msg Error "mysim not in PATH" }
  }
}
```

Manifest fields: `name` (required), `ref_name`, `vendor`, `description`,
`version`, `features`. The core adds `custom`, `_source_path` and `_git`
(commit/tag of the file the tool came from).

Registration creates `TOOL.<NAME>` with aliases `<NAME>` and every `ref_name`,
and **injects** these procs into the tool namespace (only if not already
defined):

| Proc | Default behaviour |
|------|-------------------|
| `Launch`     | Stay in this process: `ActiveTool::Set` and return `no_ide`. Define it to exec the IDE. |
| `Initialize` | No-op. Called before any node with `ide` = this tool runs. |
| `RegisterCommand key dict` | Registers `TOOL.<NAME>.<key>` with `ide` = this tool. |
| `RegisterFlow key dict`    | → `Flow::RegisterFlow` (§7). |
| `RegisterStage name spec ?body?` | → `Tools::RegisterStage` (§7). |
| `GetManifest`, `Has <proc>` | Introspection. |

### Running inside an IDE

To run in a real IDE, define `Launch` to re-run the launcher script inside it
with the same argv:

```tcl
proc Launch {} {
  exec -ignorestderr vivado -mode batch -notrace \
       -source [Launcher::Get script] -tclargs {*}$::argv >@ stdout
}
```

The child re-runs `InitHog` and the dispatch, finds the node in context, calls
`Initialize` and runs it. `Tools::Launch` sets/restores `HOG_ACTIVE_TOOL` and
converts a non-zero child exit into `{HOG_TOOL_FAILED <exit>}`. Quartus gets its
argv via `$quartus(args)`; `launch.tcl` already handles that.

Inside the IDE, `$DataStore::inIDE` is 1 and `CurrentProject::Get ide` /
`Launcher::Get ide` hold the tool namespace.

---

## 7. Flows, stages and tokens (`flow.tcl`)

- A **stage** is a proc in the tool namespace. Registering it with
  `RegisterStage` is optional but gives it a node
  (`TOOL.<T>.STAGE.<name>`), so it can be run alone, carry options, and declare
  `produces`/`requires`.
  - `RegisterStage Name {spec}` — the proc must already exist (Lint checks it).
  - `RegisterStage Name {spec} {body}` — also defines the proc.
- A **flow** is a node with a `stages` list, registered as
  `TOOL.<T>.FLOW.<NAME>`. `@OTHER` splices the stages of a sibling flow,
  resolved lazily at run time, so order of registration does not matter:

  ```tcl
  RegisterFlow SYNTHESIS      { stages {@CREATE Synthesize} }
  RegisterFlow IMPLEMENTATION { stages {@SYNTHESIS Implement} }
  RegisterFlow CREATEWORKFLOW { stages {@WORKFLOW} presets {recreate 1} }
  ```

  Flows always get `requires_proj true` and `ide` = the tool.
- **Custom flows** for an existing tool go in `<repo>/hog-flows/*.tcl`:

  ```tcl
  Flow::RegisterFlow vivado MYFLOW {
    description "Synth, then my own check."
    stages {@SYNTHESIS ::MyChecks::Run}   ;# "::"-qualified = any proc
  }
  ```

### Running: `FlowControl::Run`

Stages are run in order from a mutable list. For each stage the proc is
resolved (`FlowControl::StageProc`): `::Fully::Qualified` names are used as
they are; bare names go through the `STAGE` node, otherwise
`<active tool ns>::<name>`. If they exist, `<ns>::@PRE_<stage>` and
`<ns>::@POST_<stage>` run around it.

A stage can steer the flow it is in:

| Call | Effect |
|------|--------|
| `FlowControl::Exit ?reason?`            | Stop the flow successfully, return from the stage. |
| `FlowControl::Require TOKEN ...`        | If missing, abort the flow (error naming the producers) and return from the stage. |
| `FlowControl::RequireOr TOKEN {script}` | If missing, run script in the caller's scope; a `return` in it ends the stage. |
| `FlowControl::InsertStages {a b}`       | Insert right after the current stage. |
| `InsertStagesAfter` / `InsertStagesBefore anchor {..}`, `AppendStages`, `RemoveStages`, `ReplaceStage old {..}`, `ClearRemaining` | Edit the remaining list. |

An abort becomes a Tcl error from the flow, hence a non-zero exit.

### Tokens and artifacts

- `FlowControl::Produce NAME` — in-memory token, lives only in this process
  (for example `VIVADO_INITIALIZED`).
- `FlowControl::Produce NAME <path>` — also **persisted** to
  `Projects/<proj>/.hog/tokens/NAME.tcl` with producer, `git describe`, time,
  path and the file's mtime.
- `FlowControl::ProducePersistent NAME` — persist a token without a file.
- `FlowControl::Has NAME` — checks memory first, then disk. A persisted record
  whose file is missing or was modified outside Hog is dropped. A record older
  than something it `requires` (following the `produces`/`requires` graph)
  gives a warning only.
- `FlowControl::ArtifactPath NAME` — the recorded path.

Tokens are only persisted while a stage is running and a project is loaded.
Declare `produces`/`requires` on the stage node so that `ProducersOf`, error
messages and freshness checks can find the producer.

---

## 8. Projects and list files

`launch.tcl` loads the project given on the command line into
`CurrentProject`. A `HogProjectObj` (`project.tcl`) has:

`project_name` (path under `Top/`), `project`, `group_name`, `project_path`,
`conf_path`, `list_path`, `build_dir` (`Projects/<name>`), `top_name`,
`synth_top_module`, `config` (`hog.conf` sections), `list_files`, `libraries`,
`filesets`, `project_files` (path → `HogFileObj`), `user` (free for tools;
Hog never writes it).

```tcl
set p [Projects::GetInfo example [Repo::Get repo_path]]   ;# reads hog.conf only
Projects::LoadListFiles p ?ext_path? ?tool?               ;# parse list/*.src|.sim|.con|.ipb|.ext (by var name)
Projects::GetProjectFiles $p -library {^lib\.src$} -fileset sources_1 -as paths
#   -as objects (default) | tdict | dict | paths ; -file <regex> ; -symlinks 0|1
Projects::SHAFiles $p                                     ;# everything that goes into the version SHA
```

A `HogFileObj` (`listfile.tcl`) has `path filename ext symlink_target libraries
filesets props user`. List-file lines are decoded by **codecs** registered per
extension regex, optionally for one tool only:

```tcl
ListFile::Codec::RegisterCodec {\.mydsl$} {
  library_rule {${file_lib}${list_ext}}
  decoder { post { tdict set hog_file props flavour [tstr dsl] } }
  encoder { pre  { lappend tokens custom; set _done 1 } }
}
```

Decoder/encoder scripts run in the caller's scope with `hog_file`,
`raw_tokens`, `file_lib`, `list_ext` (decode) or `tokens` (encode) available.
`set _done 1` in `pre` skips the built-in step. The last codec registered wins;
a tool-specific codec wins over a global one. Built-in codecs cover VHDL (the
standard keyword becomes `props.std`, default 2008), Verilog/SV, IP/BD, IPbus
XML, constraints, Tcl, `.udo`, C/C++ and HLS `.cfg`.

---

## 9. Conventions and gotchas

- **Never `exit`** from a stage or tool proc; return or throw an error and let
  `launch.tcl` set the exit code. Some existing commands (`LIST`,
  `CHECKPROJVER`) still call `exit 0`; avoid copying that.
- Read options with `Launcher::GetOr options <name> <default>`: an option that
  was not declared on the node is not in the dict.
- Read positionals with `Commands::Arg`, never `$::argv`.
- A tool-scoped command needs `ide` set to the tool to run inside the IDE;
  `RegisterCommand` inside a tool namespace does that for you.
- Option specs shared by several stages should be defined once (see
  `_run_opts` in `tools/vivado/vivado.tcl`): when flattening, the first spec for
  a name wins, so two different copies hide each other.
- Run with `HOG_STRICT=1` while developing so Lint problems fail the run.
- After a run, `.hog_context_*_exit.json` in the repo root contains the
  whole state.

---

## 10. Known loose ends (as of this branch)

- `Tcl/tools/ghdl/ghdl.tcl` still uses the old `variable Manifest { Flows ... }`
  format and never calls `Tools::RegisterTool`, so GHDL is **not registered**.
  It also calls `FlowControl::ExitFlow`, which does not exist (use `FlowControl::Exit`).
- `Tcl/tools/vivado.tcl` (the file directly in `tools/`) and `core/context.tcl`
  are prototypes from before the DataStore. `RegisterFromDir` only loads
  sub-directories, so the file is never loaded. It can be deleted.
- `HELP FLOWS` without a tool prints a TODO placeholder.
- `DataStore::LoadFromFile` cannot import JSON yet.
