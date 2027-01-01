# dartograph

<img src="editors/vscode/icon.png" alt="Scout, dartograph's bird mascot" width="112" height="112" align="right">

**Before you change Dart or Flutter code, see everything the change reaches — with the evidence, in output short enough for a coding agent to read.**

[한국어 README](README.ko.md)

dartograph builds one dependency graph of your package with `package:analyzer`,
the Dart team's own analyzer, and answers questions from it: what a change
reaches, which tests depend on it, what is unreachable, and where the cycles and
layer violations are.

**MIT licensed, and permanently free — commercial use included.** There will
never be paid tiers, license keys, seat or line-of-code limits, telemetry, or
account sign-in.

## 30-second quick start

You need the Dart SDK 3.11 or later; the Flutter SDK is not required. In an
empty directory, this creates a two-function package and asks what depends on
`price`.

```bash
dart pub global activate dartograph 0.19.0

mkdir -p demo/lib && cd demo
printf 'name: demo\nenvironment:\n  sdk: ^3.11.0\n' > pubspec.yaml
printf 'int price() => 10;\nint total() => price() * 2;\n' > lib/shop.dart
dart pub get

dartograph impact --symbol 'package:demo/shop.dart::price' --format agent .
```

```text
[IMPACT] price (lib/shop.dart:1) | reached:1 | depth:1
  d1 lib/shop.dart:2 total [direct] | int total() => price() * 2;
unknown: 4 repo-wide limitation(s) (see --format json)
```

- Each line is one dependent. `d1` is one hop from `price`, and `[direct]`
  means the analyzer resolved every edge on the path.
- The last line counts the limitations of this analysis; `--format json` prints
  them. A short or empty result never proves that a change is safe.
- Run `dart pub get` before you analyze. Without it, this query answers
  `not-found`.

In your own package, start from a branch or from a name:

```bash
cd your_package && dart pub get
dartograph impact --since origin/main --format agent .   # what do the changes since origin/main reach?
dartograph query ApiClient .                              # look a symbol up by name; its `usr` is the ID for --symbol
```

## When to use `grep` or LSP, and when `dartograph`

| Task | Best tool | Why |
|---|---|---|
| Find text, comments, strings, or a uniquely named symbol | **`grep`** | No setup, and done in milliseconds. dartograph took about 5 s for its first query on this repository and about 0.6 s from its cache¹ |
| Go to definition, direct references, and rename while you edit | **LSP** (the Dart analysis server) | Already in your editor and live as you type. Where `grep` or a direct lookup answers the question, dartograph only adds overhead² |
| Everything a change reaches through calls, overrides, and imports, and the tests that depend on it | **`dartograph impact`** | Follows the graph to the end and marks each path `[direct]` or `[candidate]` |
| Unused code and files, dependency cycles, and layer rules as a CI gate | **`dartograph dead`** / **`cycles`** / **`rules`** | Needs whole-project reachability and a record of why each declaration is kept |
| The native handler behind a `MethodChannel`, the server route behind an HTTP call, the SQL table behind a query | **[`isthmus`](https://github.com/ictechgy/isthmus)** | The link is a string, which Dart analysis alone cannot follow |

dartograph sees only the source it analyzed and reports what the graph shows. It
does not decide what is safe to delete and never deletes code: the evidence and
limitations attached to every finding need human review. It is a whole-project
reachability tool, not a reimplementation of `dart analyze`'s library-local
`unused_element`. What it cannot see is listed under [Analysis limitations and
guarantees](#analysis-limitations-and-guarantees).

**Crossing a language boundary? Start at [isthmus](https://github.com/ictechgy/isthmus).**
It is the front door of this tool family, and dartograph is its
**Dart / Flutter engine**: `bridges`, `routes`, and `schema` export the facts
that isthmus joins to native handlers, server routes, and SQL tables.

¹ One measurement with an AOT-compiled build on Dart 3.13.3, macOS arm64; this
repository has about 250 Dart files under `lib/`, `bin/`, and `test/`. It is not
a benchmark.

² In our [agent benchmark](doc/AGENT-BENCHMARK.md) (Korean), most tasks came out
even with and without dartograph, and where `grep` was enough the tool only
added turns and cost. The measurements do not show that dartograph makes an
agent faster.

## Reading `--format agent`

`impact --format agent` prints a compact packet for coding agents. It works
with `--since`, `--changed`, and `--symbol`; the default format is still `text`.

```text
[IMPACT] <seed> (<file>:<line>) | reached:<n> | depth:<d>
  d<hops> <file>:<line> <name> [direct|candidate] | <source line>
  ... +<n> more (re-run with --format json for full list)
not-found: <ids or paths>
unknown: <n> repo-wide limitation(s) (see --format json)
```

| Part | Meaning |
|---|---|
| First line | The seed (one symbol, or the changed files), how many symbols the change reaches in total, and the deepest hop. `truncated:depth` is added when `--depth` cut the traversal |
| `d1`, `d2`, … | Hops from the seed, nearest first. The location and the source line belong to the dependent's **declaration**, not to the call expression; for a documented declaration the line is the first doc comment line |
| `[direct]` | The analyzer resolved every edge on the path |
| `[candidate]` | The path needs an implementation-to-contract step, so it is a dynamic-dispatch candidate |
| `... +N more` | Lines beyond the cap: 20 by default, or `--limit <n>`. `reached` still counts everything |
| `not-found:` | A requested symbol or changed file that is not in the graph. An unknown `--symbol` exits 64 |
| `unknown:` | How many limitations apply. Their text is in `--format json` |

`--format agent` cannot be combined with `--before`. For the full evidence and
every limitation, run the same command with `--format json`.

To let an agent reach for these commands by itself, see `skill`, `setup`, and
`mcp` under [Commands](#commands).

## Demo

The checked-in demo runs the real `dead`, `impact`, and `query` commands on the
`fixtures/closed_app` fixture. The preview summarizes actual CLI output; the
[asciinema v2 cast](doc/assets/demo/dartograph-demo.cast) has the full output
plus script-added exit labels and a parsed query summary, with playback pacing
adjusted for readability. Reproduce it from a source checkout with the
[recording
script](https://github.com/ictechgy/dartograph/blob/main/tool/record_demo.py).

[![dartograph dead, impact, and evidence query demo](doc/assets/demo/preview.svg)](doc/assets/demo/dartograph-demo.cast)

## Install

This checkout targets **0.19.0**. Confirm the matching package on
[pub.dev](https://pub.dev/packages/dartograph); what changed in each release is
in the [changelog](CHANGELOG.md).

```bash
dart pub global activate dartograph 0.19.0
# or, on Dart 3.11+, an AOT-compiled install:
dart install dartograph
dartograph --version
```

dartograph is a pure Dart CLI and does not require the Flutter SDK. It runs on
Dart SDK 3.11 or later. From a source checkout, use `dart run dartograph` in
place of `dartograph` (for example, `dart run dartograph graph --format dot .`).

<details>
<summary>How an AOT install finds the Dart SDK</summary>

An AOT install (`dart install`, or a binary from `dart compile exe`) is not
itself a Dart VM, so dartograph locates the Dart SDK that it analyzes with, in
this order:

1. the SDK two levels above the running executable (the VM's own SDK when
   dartograph runs on the Dart VM),
2. the `DART_SDK` variable,
3. `$FLUTTER_ROOT/bin/cache/dart-sdk`,
4. the `dart` on `PATH` (Flutter's `bin/dart` is a wrapper script, so for it the
   SDK under `bin/cache/dart-sdk` is used),
5. a `dart-sdk` directory next to the executable,
6. the executable's own directory.

`DART_SDK` and `FLUTTER_ROOT` take precedence over the `dart` on `PATH`;
0.17.0 looked only at `PATH`. When no SDK is found, analysis commands exit 2
with `Analysis failed: the Dart SDK could not be located.`; put the SDK's `bin`
directory on `PATH` or set `DART_SDK`. A `dart pub global activate` install runs
on the Dart VM and uses its SDK. An SDK older than the analyzed package's
`environment.sdk` lower bound is still used, and analysis commands report it as
an `sdk-below-minimum:` limitation (see
[Analysis limitations](#analysis-limitations-and-guarantees)).

</details>

Releases are published on [pub.dev](https://pub.dev/packages/dartograph) and
[GitHub Releases](https://github.com/ictechgy/dartograph/releases) after the
full test suite, the line-coverage gate, and a package dry-run. Earlier
real-project dogfooding and its SDK/version limits are recorded in the [analyzer
validation notes](doc/DECISION-analyzer.md) (Korean); those measurements are not
repeated for every patch release.

## Commands

Most commands take the root of the Dart package to analyze as the last argument.

| Command | What it answers |
|---|---|
| `impact` | What does a change reach, which tests depend on it, and how risky is it? Seeds: `--since <ref>`, `--changed <file>`, or `--symbol <id>`; `--before <checkout>` compares a real patch |
| `affected <git-ref>` | Which libraries changed since a revision, and which libraries depend on them? |
| `compare <before> <after>` | What did a change add, remove, or make unreachable between two checkouts? |
| `query <id-or-name>` | For one symbol: neighbors in both directions, members, retention path, and limitations |
| `dead` | Which declarations and files are unreachable from every retention root? `--explain <id>` shows why one is kept |
| `deps` | Which pubspec dependencies are unused, misplaced, or undeclared? |
| `dup` | Which code blocks are structural duplicates? |
| `cycles` / `rules` / `metrics` | Dependency cycles, layer-rule violations, and coupling and complexity metrics; `--strict` turns findings into exit code 1 |
| `graph` | The graph itself as DOT, JSON, Mermaid, or HTML |
| `runtime` | Which inputs appear only at run time: environment, dart-define, dynamic loads, config paths, assets, URLs? |
| `bridges` / `routes` / `schema` | Cross-language facts for isthmus: platform channels, HTTP client calls, and SQL relations |
| `baseline` / `init` / `history` | Record known findings, write a `dartograph.yaml` template, and read the run ledger |
| `skill` / `setup` / `mcp` | Teach a coding agent, wire MCP and hooks, and serve MCP over stdio |

Full arguments, output formats, exit codes, and CI examples live in
[`doc/USAGE.md`](doc/USAGE.md) (Korean). The folded notes below say what each
group of commands reports and where it stops.

<details>
<summary>Example invocations</summary>

```bash
# initialize configuration template
dartograph init .

# graph & dead code
dartograph graph --format dot .
dartograph graph --format html .
dartograph dead --format text .

# baseline & narrowed CI reporting
dartograph baseline --write .dartograph-baseline.json .
dartograph dead --format github-actions \
  --baseline .dartograph-baseline.json --since origin/main .

# standalone apps: drop public-API retention; audit pubspec hygiene
dartograph dead --closed-app --format text .
dartograph deps .

# symbol queries
dartograph query ApiClient --baseline .dartograph-baseline.json .
dartograph query --batch requests.json .

# change impact
dartograph compare ../before-checkout ../after-checkout
dartograph affected origin/main .

# change impact pre-check & runtime-only dependencies
printf '["lib/api.dart"]\n' > changes.json
dartograph impact --changed changes.json .
dartograph runtime .

# duplicate code, cycles, layer rules, metrics
dartograph dup .
dartograph cycles --strict .
dartograph rules --config layers.yaml --strict .
dartograph metrics .

# Flutter bridge facts, agent skill & setup, MCP server
dartograph bridges --format json .
dartograph bridges --messages --format json .
dartograph bridges --events --format json .
dartograph schema --format json .
dartograph routes --role client --wrappers http-wrappers.json .
dartograph impact --format language-traversal --roots-from dart.http.json .
dartograph skill
dartograph setup --install .
dartograph mcp
```

</details>

<details>
<summary>Change impact: <code>impact</code>, <code>affected</code>, <code>compare</code>, <code>--since</code>, <code>runtime</code></summary>

- `impact` reports which declarations and tests a change touches before it
  lands — from `--changed <file>`/`--symbol <id>`/`--since <ref>` — with the
  dependency paths as evidence. These modes query the current graph, and an
  empty result never proves safety.
- For an actual patch, use
  `dartograph impact --before <prepared-base-checkout> --format json <current-checkout>`.
  Prepare dependencies and generated sources in both checkouts first; the
  current checkout may include working-tree edits. Historical and current paths
  remain separate, including deleted and renamed symbols. Source and
  configuration content hashes, depth and output limits, unresolved paths, and
  connected static test candidates accompany the result. See the
  [capture workflow and migration notes (Korean)](doc/USAGE.md#실제-변경의-이전현재-영향).
- `--since` builds the whole project graph first, then narrows reporting to the
  changed locations. It covers commits after the base ref, staged and unstaged
  edits, and untracked files; CI therefore needs the full Git history.
- `affected <git-ref>` reports which libraries changed since a Git revision and
  which libraries transitively depend on them — each dependent backed by its
  shortest dependency path to a changed library as evidence.
- `compare <before> <after>` diffs two checkouts of the same package: added and
  removed vertices, edges, and retention roots, plus what became newly
  unreachable or newly reachable (a newly-unreachable declaration carries its
  before-path, removed edges, and removed roots as evidence). Unlike `--since`,
  it compares two whole graphs rather than filtering report locations.
- `runtime` finds inputs that only appear at run time (environment/dart-define
  reads, dynamic loads, config paths, assets, external URLs) and judges them
  against the current environment; `--execute` runs an entrypoint and records
  exit code and stderr as execution evidence.

</details>

<details>
<summary>Unused code, dependencies, and duplicates: <code>dead</code>, <code>query</code>, <code>deps</code>, <code>dup</code>, <code>baseline</code></summary>

- `dead` reports declarations and files that no retention root reaches, as
  `text`, `json`, `markdown`, `codeowners`, `github-actions`, or `sarif`.
- `query` answers questions about a single symbol — neighbors in both
  directions, members, retention paths, baseline status, and limitations — using
  the same field names as cartograph, instead of dumping the whole graph.
- `--baseline <file>` suppresses the exact findings recorded by
  `baseline --write`, so known dead code does not fail CI and only new findings
  surface.
- `dead --closed-app` turns off public-API retention for standalone apps
  (Flutter apps, CLI executables) — declarations unreachable from `main` are
  reported even when `lib/<package>.dart` exports them. Pair it with
  `baseline --write --closed-app`, and never run it on a published library.
- A `// dartograph:ignore` line comment suppresses dead reporting for the
  declaration it heads (retained as `retentionReason: inlineIgnore`) — a
  decision by the repository author, recorded in the graph itself.
- `deps` audits pubspec hygiene: dependencies declared but never imported,
  dev dependencies used from `lib/` or never imported, and `package:` imports
  with no declaration. Tool-contract dependencies — `executables`,
  `build.yaml` builders, `analysis_options` includes/plugins, and packages
  whose pubspec ships Flutter `fonts` or `assets` (such as `cupertino_icons`) —
  count as used, and runtime/generated/asset references stay explicit
  limitations. Findings are a review list, never a deletion instruction.
- `dup` reports duplicated code blocks as token-structural review candidates,
  and `dead`/`deps`/`dup` accept `--kinds <csv>` to narrow reported finding
  kinds.
- `init` writes a commented `dartograph.yaml` configuration template to the
  project root (pass `--force` to overwrite an existing configuration).

</details>

<details>
<summary>Architecture gates: <code>cycles</code>, <code>rules</code>, <code>metrics</code></summary>

- `cycles`, `rules`, and `metrics` only report by default; findings become exit
  code 1 with `--strict`.
- `cycles --level file` reports only cycles between libraries, leaving out
  recursion inside one file (the default `symbol` level reports it).
- `metrics` reports per-library Ca, Ce, instability, abstractness, and distance
  from the main sequence. Each entry also carries its zone (`main-sequence`,
  `zone-of-pain`, `zone-of-uselessness`, or `isolated` for entries with no
  couplings at all) at the reported tolerance. It also reports function-level
  cyclomatic complexity and hot-spot rankings.

</details>

<details>
<summary>Cross-language facts for isthmus: <code>bridges</code>, <code>schema</code>, <code>routes</code>, <code>impact --format language-traversal</code></summary>

- `bridges` emits Flutter `MethodChannel` creation and
  `invokeMethod`/`invokeListMethod`/`invokeMapMethod` facts in
  [`GRAPH-EXCHANGE`](https://github.com/ictechgy/isthmus/blob/main/docs/GRAPH-EXCHANGE.md)
  v1 — the bridge-fact format that
  [isthmus](https://github.com/ictechgy/isthmus) joins across platform
  boundaries; cartograph produces it too. Each fact carries MethodChannel
  provenance, lexical scope, UTF-8 positions, and UTC millisecond timestamps.
  Dynamic channel names remain facts; unattributed or malformed invocations,
  partial parses, and EventChannel/BasicMessageChannel are counted as
  limitations rather than read as facts in the default command.
- `bridges --messages` and `bridges --events` are opt-in development-source
  producers for BasicMessageChannel `send` calls and EventChannel
  `receiveBroadcastStream` calls (bridge-facts v2, `transport:
  "basic-message-channel"`/`"event-channel"`). They never turn a channel
  construction into a send or invent a MethodChannel method, and dynamic names
  retain their source expression. A `channelPrefix` is a candidate prefix that
  the AST proved, not proof of a complete runtime address or instance identity.
  The two flags are mutually exclusive. The format is specified in
  [`doc/GRAPH-EXCHANGE.md`](doc/GRAPH-EXCHANGE.md) (Korean).
- `schema` emits persistence `relation-use` facts (bridge-facts v1,
  `target: "persistence"`) so isthmus can join Dart code to a SQL catalog
  exported by [schemagraph](https://github.com/ictechgy/schemagraph):
  sqflite SQL/table/column arguments, sqlite3 and postgres SQL arguments,
  drift `Table` classes, custom queries and `.drift` files, floor
  `@Entity`/`@DatabaseView`/`@Query`, and uppercase SQL string literals.
  Receiver types are not resolved: common method names such as `query` count
  only in files that import the package. Non-literal SQL stays a dynamic fact;
  Isar/Hive-style stores and unsupported SQL packages are reported as
  limitations, not facts. The SQL reader is a port of the kartograph/cartograph
  extractor so every producer reads the same SQL the same way.
- `routes --role client` emits isthmus http `route-call` facts (bridge-facts v1,
  `target: "http"`, `roles: ["client"]`) for package:http, dio, retrofit.dart
  and chopper calls and for wrappers declared in an isthmus `http-wrappers` v1
  file. Base URLs are joined the way each library's own source joins them.
  `symbol.usr` is the enclosing declaration's dartograph id, the same id space
  as `impact`. Unproven paths, verbs and identities stay dynamic facts or
  limitations. The templates agree with the requests the real libraries sent to
  a local mock server, and the shared isthmus http conformance vectors pass
  101/101 (115/115 with the 14 `sql-relations` cases that `schema` runs) — see
  [HTTP routes](doc/HTTP-ROUTES.md) (Korean).
- `impact --format language-traversal` emits an isthmus
  `language-traversal` v1 document for `trace`: one pass over many roots
  (for example every `route-call` usr via `--roots-from`), with every root that
  reaches each declaration, a shortest-path witness and per-root lower-bound
  evidence (`direct`, or `candidate` through overriding-member dispatch).
  `unresolvedCalls` is not reported. An unknown root is listed with
  `root-not-found` and exits 64.

</details>

<details>
<summary>Agents, MCP, and editors: <code>skill</code>, <code>setup</code>, <code>mcp</code>, VS Code, analysis plugin</summary>

- `skill` prints a ready-to-paste skill — or installs it into a directory with
  `--install <dir>` — that teaches a coding agent how to drive dartograph for
  evidence-backed answers.
- `setup` prints — or installs with `--install [<root>]` — agent MCP
  integration for `claude` (default), `cursor`, `codex`, or `opencode`
  (`--target <agent>`). For Claude it also writes a PostToolUse hook that runs
  an impact pre-check after Dart edits (no MCP call needed) and a managed
  `CLAUDE.md`/`AGENTS.md` block that routes graph questions to dartograph
  commands. Existing settings are merged, never overwritten, and
  `--uninstall` removes only the dartograph entries.
- `dartograph mcp` serves five read-only tools over stdio —
  `dartograph_explore` (the single entry point), `impact_query`,
  `dependency_query`, `verify_run`, and `runtime_query` — alongside MCP
  resources (`dartograph://usage`, `skill`, `config`) and prompts
  (`impact-precheck`, `dead-code-review`, `dependency-audit`,
  `duplication-review`). See [`doc/MCP.md`](doc/MCP.md) (Korean).
- A zero-build VS Code extension is on the
  [marketplace](https://marketplace.visualstudio.com/items?itemName=ictechgy.dartograph)
  (source: `editors/vscode/`): it runs the CLI and surfaces
  `dead`/`deps`/`dup`/`impact` JSON findings as Problems diagnostics —
  evidence and limitations included, never a deletion verdict.
- The
  [`dartograph_analysis_plugin`](https://pub.dev/packages/dartograph_analysis_plugin)
  package brings `dead`/`dup` findings into `dart analyze` and IDE analysis
  servers as `dartograph_dead_code`/`dartograph_duplicate_block` diagnostics
  with a `dartograph:ignore` quick fix.

</details>

<details>
<summary>CI and large repositories: the GitHub Action, <code>--incremental</code>, <code>--workspace</code>, <code>--record</code></summary>

- A reusable composite action ([`action.yml`](action.yml)) wraps the CLI for
  GitHub Actions: it activates a published release (or a checked-out source
  path), analyzes a package, and writes one report file (snippet below).
  [`.github/workflows/impact-precheck.yml`](.github/workflows/impact-precheck.yml)
  is a fuller example that runs the CLI directly instead of the action: a PR
  comment, SARIF upload, and a `--fail-on high` gate on default-branch pushes.
  Pin both the action and the CLI release: the commit SHA (of the release tag)
  fixes the action itself, and `version` fixes the dartograph release it
  installs. With an empty `version`, every run installs the latest release on
  pub.dev and the action prints a notice.
  ```yaml
  - uses: ictechgy/dartograph@<commit-sha> # v0.19.0
    with:
      version: 0.19.0
      command: dead
      args: --format sarif
      output-file: dead.sarif
  ```
- `--incremental <dir>` reuses cached analysis facts for CI-speed reruns.
  `--incremental-user-cache` keeps them in the per-user cache outside the
  project instead; use it for repositories you do not trust.
- `--workspace` opts into pub workspace aggregation: members listed in the
  root pubspec's `workspace:` are analyzed together, and `deps` audits each
  package against its own pubspec. Nested members that a member's own
  `workspace:` declares are not aggregated and are named or counted as
  `workspace-members-not-indexed:`.
- `--record <dir>` and `history` keep an append-only ledger of run inputs,
  versions, and results.

</details>

## Why dartograph

DCM (formerly dart_code_metrics) detects unused code and files in Flutter
projects — and went paid in 2023. Its free tier covers **one seat and up to 50k
lines of code**, and the declaration-level unused-code and dependency checks
closest to this tool's scope sit behind paid plans — so teams and larger
projects have to pay.

dartograph fills that gap: **permanently free (MIT), commercial use included** —
just as its Swift sibling [cartograph](https://github.com/ictechgy/cartograph)
does after Periphery went commercial. The name blends **Dart** and cartograph.
Free alternatives now cover individual pieces — reference searches, lint rules,
file-level graphs — but none combines symbol-level reachability *with its
evidence*, pre-change impact analysis, runtime input verification, and an
agent-queryable MCP surface in one tool.

- The source of truth is `package:analyzer`, the Dart team's official analyzer
  package — not text search.
- Unused code, unused files, dependency cycles, layer rules, and architecture
  metrics all come from one graph.
- Every answer carries its evidence. dartograph never renders a deletion
  verdict.
- `query` and `skill` are built in from day one, designed to be consumed by
  coding agents.

## Analysis limitations and guarantees

Every command prints the limitations that apply to its own result. Each note
below names the limitation a command prints (`some-key:`) and what to do about
it; the edge cases behind each rule are recorded release by release in the
[changelog](CHANGELOG.md).

<details>
<summary>Limitations: which files are analyzed</summary>

- **Source directories.** Only `lib/`, `bin/`, `example/`, `integration_test/`,
  and `test/` are analyzed. Code used only from `web/`, `tool/`, `hook/`,
  `benchmark/`, or `test_driver/` is reported as unreachable; when those
  directories hold Dart files of the package (or of a `--workspace` member), an
  `unanalyzed-directories:` limitation counts them. Keep such code with
  `retained_names` or `retained_files`.
- **`analyzer: exclude:`.** Files that `analysis_options.yaml` (or a file it
  includes) excludes are not analyzed, except generated files, which are
  analyzed and retained anyway. A declaration used only from an excluded file
  is reported as unreachable, so an `options-excluded-files:` limitation counts
  the excluded non-generated Dart files and lists the first three paths. Which
  patterns of an included file apply depends on the analyzer version: analyzer
  14.6 and later (Dart 3.13 or later) apply all of them relative to the
  `analysis_options.yaml` that includes them, while analyzer 14.3–14.5 resolved
  them relative to the included file and applied only some. A package without
  its own `analysis_options.yaml` uses the nearest one in a parent directory.
- **Paths the analyzer cannot resolve.** A file under a package's `lib/` whose
  path has a valid percent escape (such as `lib/src/a%20b.dart`), a `#`, a `?`,
  or a backslash is not in the graph: the analyzer builds the `package:` URI
  without escaping the path, and the URI no longer maps back to the file. A
  declaration used only from such a file is reported as unreachable; an
  `unresolved-files:` limitation counts the files and lists the first three
  paths.
- **SDK version.** `dart:` libraries are resolved from the Dart SDK that
  dartograph located (see Install). When that SDK is older than the
  `environment.sdk` lower bound of the analyzed package (or of a `--workspace`
  member), SDK libraries and language features newer than it may not resolve,
  so reachability can be incomplete. An `sdk-below-minimum:` limitation counts
  those packages and names each pubspec with its lower bound; findings and exit
  codes are unchanged. A package without `environment.sdk`, or with a
  constraint that has no lower bound, is not compared.
- **Local path dependencies** are opt-in graph inputs through `source_packages`
  in `dartograph.yaml`; each declared package root must be inside the project
  and contain `pubspec.yaml` and `lib/`. This is useful for generated
  Pigeon/Dart source vendored under a project without crawling the whole pub
  cache.
- **Conditional imports/exports.** The analyzer resolves one configuration. The
  libraries of the other configurations, and every library they import, are
  retained as `conditionalConfiguration` roots, so code reachable only from an
  unselected branch is not reported. This also keeps unrelated declarations of
  a library that such a branch imports.
- **Entry points.** A package can contain several `main` functions. By default
  every `main` under `lib/`, `bin/`, and `example/` is retained. Declaring the
  real build targets under `entry_points` in `dartograph.yaml` narrows
  retention to the `main` functions of those files (`dartograph init` writes a
  template). An invalid `dartograph.yaml` fails analysis commands with exit
  code 2 and a diagnostic that names the problem, such as
  `Analysis failed: invalid dartograph.yaml: entry_points file does not exist: bin/cli.dart`.
- **Symbolic links** inside the project are followed like the analyzer does,
  but a directory reached through links is read only once. When several link
  paths resolve to the same directory, only the first in name order is
  analyzed; a directory's real location and one link to it are both analyzed,
  and link cycles are not entered. The analysis commands, `runtime`, `routes`,
  `bridges`, and `schema` count the skipped paths in a
  `symlink-duplicate-directories:` limitation, and declarations under those
  paths are not in the graph.
- **Unreadable directories** (for example, permission denied) are skipped
  instead of failing the whole run, and files under them are not analyzed. An
  `unreadable-directories:` limitation counts the skipped paths. `bridges` and
  `schema` scan the whole package root, so they also count locked directories
  that the graph commands never open, such as `android/` or `ios/Pods`. If the
  package root itself cannot be listed, the run fails with `Analysis failed: a
  file or directory could not be read (permission denied).`

</details>

<details>
<summary>Limitations: how declarations are modeled and retained</summary>

- **Doc comments count as references.** A declaration mentioned only in a
  documentation comment (`/// Replaces [LegacyParser].`) is not reported, and
  the mention appears in `impact`, `query`, and `cycles`.
- **String routes** not connected to a route table are reported as limitations
  and never used as deletion evidence.
- **Generated code.** Generated code older than its source is reported as a
  limitation; generated declarations themselves are conservatively retained.
  Because they are roots, the hand-written declarations they use are retained
  too, such as a model class that a generated `_$UserFromJson` constructs even
  when nothing else uses that model. Generated files are recognized by suffix:
  `.g.dart`, `.freezed.dart`, `.chopper.dart`, `.gr.dart`, `.mocks.dart`,
  `.mapper.dart`, `.gen.dart`, and protobuf `.pb*.dart`. Suffixes that
  hand-written files also use, such as injectable's `.config.dart`, are not
  guessed; keep such outputs with `retained_files`.
- **Constructors** (default, named, and factory) are modeled as their enclosing
  class, not as separate nodes. A `Parser.fromJson(...)` call is a `call` edge
  to `Parser`, and uses inside constructor bodies are attributed to the class.
  Querying a constructor ID reports `notFound`, unused constructors are not
  reported by `dead`, and `impact` works at class granularity for constructor
  changes. For the same reason a redirecting factory (`factory S() = C;`) is a
  `call` edge from `S` to `C`, like the `C()` in a factory body, so `C` stays
  reachable whenever `S` is reached at all, even when `S` is only used as a
  type and the factory is never called.
- **Typedefs** are not graph nodes. A use of a typedef references the
  declarations in its aliased type, so `typedef Models = List<Model>` keeps
  `Model` reachable wherever `Models` is used. Querying a typedef reports
  `notFound`, unused typedefs are not reported, and a declaration referenced
  only from the body of an unused typedef is reported as unreachable. A typedef
  exported from the entry library keeps its target as public API.
- **Public API.** Public declarations and public members exported by
  `lib/<package-name>.dart` are retained as the external consumer API, and so
  is that entry library itself when it exports at least one public name: an
  entry library that only re-exports `src/` files is not a file finding, and
  the libraries it imports or exports count as reached (`dead --explain` shows
  the path from the entry library). An exported declaration also retains the
  same-package declarations a consumer reaches through it — its supertypes and
  their public members, and the types in its public signatures — to a fixed
  point. `--closed-app` drops all of this retention; retention from
  `dartograph.yaml`, an analyzer plugin class, or a builder factory is applied
  first and survives `--closed-app`.
- **Other public libraries.** Other top-level `lib/*.dart` libraries of a
  package that can be published (no `publish_to: none`), such as
  `lib/testing.dart`, are counted by a `public-libraries:` limitation when some
  public declaration or public member in them is not a retention root and can
  therefore be reported. Export them from the entry library or keep them with
  `retained_files`; an annotation, `// dartograph:ignore`, or `retained_names`
  retains only the declaration it names, not its members. With `--workspace`,
  each member is counted against its own pubspec and entry library.
- **Overrides.** Members that override an inherited member (with or without
  `@override`), including instance fields that implement an inherited getter
  or setter (`@override final String message;`), are retained as roots,
  because calls dispatched through a supertype or a framework are not graph
  edges. A member that fulfils a supertype contract only through inheritance
  (`class Both extends BaseImpl implements Contract {}` taking `perform()` from
  `BaseImpl`) is retained the same way. A class kept alive only by such
  members, such as an unused widget that overrides `build()`, is not reported
  by `dead`; `dead --report-override-only` lists these declarations at info
  severity. It also lists a class that only its own `toJson()` keeps alive,
  which `dead` retains because the SDK's JSON encoder calls it.
- **Dynamic calls and native behavior** cannot be fully proven by a static
  graph. A method call, property access, index, operator or function call on a
  `dynamic` or unresolved receiver marks the file with
  `source-unresolved-invocations`; the member it uses may still be reported.

</details>

<details>
<summary>Limitations: bridge facts</summary>

- `bridges` accepts only direct imports of `package:flutter/services.dart` as
  provenance. Usage through barrels that re-export Flutter services is excluded
  from facts and reported as the `flutter-services-reexports` limitation.
- `bridges --events` records a statically identified EventChannel
  `receiveBroadcastStream()` call as a `stream-listen` fact, even if the
  returned stream is never consumed. It does not prove that the call executes,
  a listener is attached, a subscription is active, or an event is received.

</details>

<details>
<summary>Limitations: Git queries</summary>

- Git queries run none of the commands a repository configures (see
  Guarantees), so git reads raw work-tree content and leaves its stat cache
  alone. `--since` and `affected` therefore count a file as changed when only
  its timestamps changed, and also a file that a filter normally normalizes
  (Git LFS and the like) when git's stat cache is stale for it. In a checkout
  you trust, run `git status` first to refresh the stat cache.
- In a partial clone (a repository with a promisor remote), git queries do not
  fetch missing objects. `--since` and `affected` exit 2 when the history they
  compare is not present locally, so fetch that history first.
- `impact --format language-traversal` records `revision` only when it can
  confirm a clean HEAD without running repository commands. A stale filtered
  file reads as an edit, so `revision` is omitted. A package root with git
  submodules gets no automatic `revision` either, because git is not run
  inside them; the document carries a `revision-unverified:` limitation. Pass
  `--revision` to record the analyzed revision.

</details>

<details>
<summary>Limitations: what the analysis cache key covers</summary>

- The key covers the standard source directories, including a nested `build/`
  such as `lib/build/`. Only the package-root `build/`, and the `build/` of a
  package nested in a source directory, is skipped as build output.
- Reading a file from outside the key keeps the result out of the cache, and a
  `cache-external-imports:` limitation counts those files. That is a file
  reached through a relative import or `part` from outside the package root, a
  file in a hidden or root `build` directory, or a `file:` library that a
  dependency re-exports.
- The key follows the paths that were actually read, links included, so a link
  inside a skipped directory is outside the key even when it points at a covered
  file. [Troubleshooting](doc/TROUBLESHOOTING.md) (Korean) lists the link and
  cache cases.

</details>

<details>
<summary>Guarantees: cache safety, bounded evidence, and Git isolation</summary>

- **A cache never changes results.** The analysis cache lives outside the
  analyzed project, in the OS user cache (`~/Library/Caches`,
  `$XDG_CACHE_HOME`/`~/.cache`, `%LOCALAPPDATA%`) under
  `dartograph/<project-root-hash>`. It is invalidated when project or dependency
  contents, mtimes, package resolution, the analysis options that apply
  (including every file they reach through `include:`), the Dart SDK, the
  `analyzer` version, or the analysis revision change. Two inputs are not keyed:
  the default options of Blaze workspaces, and `include:` lines inside an
  options file larger than 1 MiB. A missing or corrupted cache only costs
  analysis time.
- **Fact caches are opened carefully.** `--incremental-user-cache` keeps the
  per-file fact cache in the same directory (`incremental/`, or
  `incremental-workspace/` with `--workspace`). An explicit `--incremental
  <dir>` inside the analyzed project is for trusted repositories only, because a
  repository could commit forged facts there. dartograph never opens a fact
  cache file that is a symbolic link, a FIFO, or a socket, or that exceeds 1
  GiB; it resolves the facts again and reports `incremental-cache-not-read:`.
- **Truncated evidence is never hidden.** For findings with more than 20
  retention roots, dartograph records the total count, the first 20 as a
  sample, and `retentionRootsTruncated: true` to keep output bounded.
- **Git queries never run configured commands.** `--since`, `affected` (and MCP
  `since`), the clean-HEAD `revision` of `impact --format language-traversal`,
  and the `--record` ledger commit never run a command named by the analyzed
  repository or your git configuration: no filter drivers (`clean`, `smudge`,
  `process`), no `core.fsmonitor`, no index rewrite (and so no
  `post-index-change` hook), no external diff or textconv, no git inside
  submodules, and no fetch from a promisor remote in a partial clone. Two
  settings that git cannot be told to skip stop the query instead: a filter
  driver whose name contains `=` or is not valid UTF-8, and a promisor remote
  when git is older than 2.45. Then `--since` and `affected` exit 2 naming the
  cause, the traversal document omits `revision` with a `revision-unverified:`
  limitation, and the ledger entry has no commit. [`SECURITY.md`](SECURITY.md)
  (Korean) has the full list.

</details>

## Documents

Repository design documents are written in Korean.

| Document | Contents |
|---|---|
| [`doc/PRD.md`](doc/PRD.md) | What, for whom, how far — and what it will never do |
| [`doc/PLAN.md`](doc/PLAN.md) | Phase-by-phase plan |
| [`doc/RESEARCH.md`](doc/RESEARCH.md) | Confirmed facts, unconfirmed claims, sources |
| [`doc/DECISION-analyzer.md`](doc/DECISION-analyzer.md) | Analyzer version, vertex IDs, generated code, caching decisions |
| [`doc/USAGE.md`](doc/USAGE.md) | Install, commands, exit codes, CI usage |
| [`doc/GRAPH-EXCHANGE.md`](doc/GRAPH-EXCHANGE.md) | `bridges` bridge-facts JSON producer spec — fields, join key, limitations |
| [`doc/MCP.md`](doc/MCP.md) | MCP tools, resources, prompts, error codes |
| [`doc/TROUBLESHOOTING.md`](doc/TROUBLESHOOTING.md) | Common failure modes and fixes |
| [`doc/COMPETITIVE-ANALYSIS.md`](doc/COMPETITIVE-ANALYSIS.md) | Alternatives survey and the shipped gap list |

## Contributing and security

Contribution steps: [`CONTRIBUTING.md`](CONTRIBUTING.md) (Korean).
Vulnerability reports: [`SECURITY.md`](SECURITY.md) (Korean). Release changes:
[`CHANGELOG.md`](CHANGELOG.md); a Korean version is kept in
[`CHANGELOG.ko.md`](CHANGELOG.ko.md).

## License

MIT. **Permanently free, commercial use included.** This is a feature of the
project, not a footnote: the promise sits on the first screen of this README,
and the pledge never to change the license is recorded in `doc/PRD.md`.
