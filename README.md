# dartograph

<img src="editors/vscode/icon.png" alt="Scout, dartograph's bird mascot" width="112" height="112" align="right">

Queryable dependency graphs for Dart and Flutter codebases. Sister project of
[cartograph](https://github.com/ictechgy/cartograph) (Swift).

[한국어 README](README.ko.md)

**MIT licensed, and permanently free — commercial use included.** There will
never be paid tiers, license keys, seat or line-of-code limits, telemetry, or
account sign-in.

## See it in 30 seconds

For an actual patch, use `dartograph impact --before <prepared-base-checkout> --format json <current-checkout>`.
Prepare dependencies and generated sources in both checkouts first. The current checkout may include working-tree edits.
Historical and current paths remain separate, including deleted/renamed symbols. Source/configuration content hashes,
depth/output limits, unresolved paths, and connected static test candidates accompany the result.
See the [capture workflow and migration notes (Korean)](doc/USAGE.md#실제-변경의-이전현재-영향).
Existing `--since`, `--changed`, and `--symbol` modes query the current graph; empty results never prove safety.

This checked-in demo runs the `fixtures/closed_app` fixture from a source
checkout. See unreachable declarations, change impact, and retained-root
evidence from the real `dead`, `impact`, and `query` commands. The preview
summarizes actual CLI output; the [asciinema v2 cast](doc/assets/demo/dartograph-demo.cast)
includes the full command output plus script-added exit labels and a parsed query
summary. Playback pacing is adjusted for readability. Reproduce it with the
[recording script](https://github.com/ictechgy/dartograph/blob/main/tool/record_demo.py).

[![dartograph dead, impact, and evidence query demo](doc/assets/demo/preview.svg)](doc/assets/demo/dartograph-demo.cast)

The name blends **Dart** and cartograph.

## Why

DCM (formerly dart_code_metrics) detects unused code and files in Flutter
projects — and went paid in 2023. Its free tier covers **one seat and up to 50k
lines of code**, and the declaration-level unused-code and dependency checks
closest to this tool's scope sit behind paid plans — so teams and larger
projects have to pay.

dartograph fills that gap: **permanently free (MIT), commercial use included** —
just as cartograph does for Swift after Periphery went commercial. Free
alternatives now cover individual pieces — reference searches, lint rules,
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

## Install

This checkout targets **0.18.1**. Confirm the matching package on [pub.dev](https://pub.dev/packages/dartograph). See the [changelog](CHANGELOG.md) for redirecting-factory cycle changes and the `cycles --strict --level file` option for library-level gates.

dartograph is a pure Dart CLI and does not require the Flutter SDK. It runs on
Dart SDK 3.11 or later.

```bash
dart pub global activate dartograph 0.18.1
# or, on Dart 3.11+, an AOT-compiled install:
dart install dartograph
dartograph --version
```

An AOT install (`dart install`, or a binary from `dart compile exe`) is not
itself a Dart VM, so dartograph locates the Dart SDK that it analyzes with, in
this order: the SDK two levels above the running executable (the VM's own SDK
when dartograph runs on the Dart VM), the `DART_SDK` variable,
`$FLUTTER_ROOT/bin/cache/dart-sdk`, the `dart` on `PATH`, a `dart-sdk`
directory next to the executable, and the executable's own directory. Flutter's
`bin/dart` is a wrapper script, so for it the SDK under `bin/cache/dart-sdk` is
used. `DART_SDK` and `FLUTTER_ROOT` now take precedence over the `dart` on
`PATH`; 0.17.0 looked only at `PATH`. When no SDK is found, analysis commands exit 2
with `Analysis failed: the Dart SDK could not be located.`; put the SDK's `bin`
directory on `PATH` or set `DART_SDK`. A `dart pub global activate` install runs
on the Dart VM and uses its SDK. An SDK older than the analyzed package's
`environment.sdk` lower bound is still used, and analysis commands report it as
an `sdk-below-minimum:` limitation (see
[Analysis limitations](#analysis-limitations-and-guarantees)).

Releases are published on
[pub.dev](https://pub.dev/packages/dartograph) and
[GitHub Releases](https://github.com/ictechgy/dartograph/releases). Release
validation includes the full test suite, the line-coverage gate, and a package
dry-run. Earlier real-project dogfooding and its SDK/version limits are recorded
in the [analyzer validation notes](doc/DECISION-analyzer.md) (Korean); those
measurements are not repeated for every patch release.

## Usage

Most commands take the root of the Dart package to analyze as the last argument.
The examples below assume a global install; from a source checkout, prefix each
command with `dart run` (for example, `dart run dartograph graph --format dot .`).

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

Full arguments, output formats, exit codes, and CI examples live in
[`doc/USAGE.md`](doc/USAGE.md) (Korean).

- `--since` builds the whole project graph first, then narrows reporting to the
  changed locations. It covers commits after the base ref, staged and unstaged
  edits, and untracked files; CI therefore needs the full Git history. Output
  formats are `text`, `json`, `github-actions`, and `sarif`.
- `--baseline <file>` suppresses the exact findings recorded by
  `baseline --write`, so known dead code does not fail CI and only new findings
  surface.
- `query` answers questions about a single symbol — neighbors in both
  directions, members, retention paths, baseline status, and limitations — using
  the same field names as cartograph, instead of dumping the whole graph.
- `affected <git-ref>` reports which libraries changed since a Git revision and
  which libraries transitively depend on them — each dependent backed by its
  shortest dependency path to a changed library as evidence.
- `compare <before> <after>` diffs two checkouts of the same package: added and
  removed vertices, edges, and retention roots, plus what became newly
  unreachable or newly reachable (a newly-unreachable declaration carries its
  before-path, removed edges, and removed roots as evidence). Unlike `--since`,
  it compares two whole graphs rather than filtering report locations.
- `bridges` emits Flutter `MethodChannel` creation and
  `invokeMethod`/`invokeListMethod`/`invokeMapMethod` facts in
  [`GRAPH-EXCHANGE`](https://github.com/ictechgy/isthmus/blob/main/docs/GRAPH-EXCHANGE.md)
  v1 — the bridge-fact format that
  [isthmus](https://github.com/ictechgy/isthmus) joins across platform
  boundaries; cartograph produces it too. Each fact
  carries MethodChannel provenance, lexical scope, UTF-8 positions, and UTC
  millisecond timestamps. Dynamic channel names remain facts; unattributed or
  malformed invocations, partial parses, and EventChannel/BasicMessageChannel
  are counted as limitations rather than read as facts in the default command.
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
- `routes --role client` emits isthmus http `route-call` facts
  (bridge-facts v1, `target: "http"`, `roles: ["client"]`) for package:http,
  dio, retrofit.dart and chopper calls and for wrappers declared in an isthmus
  `http-wrappers` v1 file. Each library's base-URL join follows its source:
  dio concatenates strings, retrofit.dart resolves the `@RestApi` base against
  the dio base and then joins the path like dio, and chopper joins at code
  generation and slash-joins with the client base. `symbol.usr` is the
  enclosing declaration's dartograph id, the same id space as `impact`.
  Unproven paths, verbs and identities stay dynamic facts or limitations. The
  templates agree with the requests the real libraries sent to a local mock
  server, and the shared isthmus http conformance vectors pass 101/101 (115/115
  with the 14 `sql-relations` cases that `schema` runs) — see
  [HTTP routes](doc/HTTP-ROUTES.md) (Korean).
- `impact --format language-traversal` emits an isthmus
  `language-traversal` v1 document for `trace`: one pass over many roots
  (for example every `route-call` usr via `--roots-from`), with every root that
  reaches each declaration, a shortest-path witness and per-root lower-bound
  evidence (`direct`, or `candidate` through overriding-member dispatch).
  `unresolvedCalls` is not reported. An unknown root is listed with
  `root-not-found` and exits 64.
- `bridges --messages` and `bridges --events` are opt-in development-source
  producers for BasicMessageChannel `send` calls and EventChannel
  `receiveBroadcastStream` calls. They emit bridge-facts v2 with
  `transport: "basic-message-channel"`/`"event-channel"`; they never turn a
  channel construction into a send or invent a MethodChannel method. Dynamic
  names retain their source expression. A `channelPrefix` is emitted only when
  the AST proves a decoded, non-empty leading literal in a string
  interpolation; it is a candidate prefix, not proof of a complete runtime
  address or instance identity. `--messages` and `--events` are mutually
  exclusive.
- `impact` reports which declarations and tests a change touches before it
  lands — from `--changed <file>`/`--symbol <id>`/`--since <ref>` — with the
  dependency paths as evidence. `runtime` finds inputs that only appear at run
  time (environment/dart-define reads, dynamic loads, config paths, assets,
  external URLs) and judges them against the current environment; `--execute`
  runs an entrypoint and records exit code and stderr as execution evidence.
- `--incremental <dir>` reuses cached analysis facts for CI-speed reruns
  (`--incremental-user-cache` keeps them in the per-user cache outside the
  project instead; use it for repositories you do not trust),
  `--workspace` opts into pub workspace aggregation (members listed in the
  root pubspec's `workspace:` are analyzed together; `deps` audits each
  package against its own pubspec; nested members that a member's own
  `workspace:` declares are not aggregated and are named or counted as
  `workspace-members-not-indexed:`), and `--record <dir>`/`history` keep an
  append-only ledger of run inputs, versions, and results.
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
  - uses: ictechgy/dartograph@<commit-sha> # v0.18.1
    with:
      version: 0.18.1
      command: dead
      args: --format sarif
      output-file: dead.sarif
  ```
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
- `dup` reports duplicated code blocks as token-structural review candidates,
  and `dead`/`deps`/`dup` accept `--kinds <csv>` to narrow reported finding
  kinds. `metrics` also reports function-level cyclomatic complexity and
  hot-spot rankings.
- `cycles`, `rules`, and `metrics` only report by default; findings become exit
  code 1 with `--strict`. `cycles --level file` reports only cycles between
  libraries, leaving out recursion inside one file (the default `symbol` level
  reports it). Metrics are per-library Ca, Ce, instability,
  abstractness, and distance from the main sequence — each entry also carries
  its zone (`main-sequence`, `zone-of-pain`, `zone-of-uselessness`, or
  `isolated` for entries with no couplings at all) at the reported tolerance.
- `init` writes a commented `dartograph.yaml` configuration template to the
  project root (pass `--force` to overwrite an existing configuration).
- `deps` audits pubspec hygiene: dependencies declared but never imported,
  dev dependencies used from `lib/` or never imported, and `package:` imports
  with no declaration. Tool-contract dependencies — `executables`,
  `build.yaml` builders, `analysis_options` includes/plugins, and packages
  whose pubspec ships Flutter `fonts` or `assets` (such as `cupertino_icons`) —
  count as used,
  and runtime/generated/asset references stay explicit limitations. Findings
  are a review list, never a deletion instruction.
- `dead --closed-app` turns off public-API retention for standalone apps
  (Flutter apps, CLI executables) — declarations unreachable from `main` are
  reported even when `lib/<package>.dart` exports them. Pair it with
  `baseline --write --closed-app`, and never run it on a published library.
- `dartograph mcp` also exposes MCP resources (`dartograph://usage`, `skill`,
  `config`) and prompts (`impact-precheck`, `dead-code-review`,
  `dependency-audit`, `duplication-review`) alongside the three query/verify
  tools.
- A zero-build VS Code extension is on the
  [marketplace](https://marketplace.visualstudio.com/items?itemName=ictechgy.dartograph)
  (source: `editors/vscode/`): it runs the CLI and surfaces
  `dead`/`deps`/`dup`/`impact` JSON findings as Problems diagnostics —
  evidence and limitations included, never a deletion verdict. The
  [`dartograph_analysis_plugin`](https://pub.dev/packages/dartograph_analysis_plugin)
  package brings `dead`/`dup` findings into `dart analyze` and IDE analysis
  servers as `dartograph_dead_code`/`dartograph_duplicate_block` diagnostics
  with a `dartograph:ignore` quick fix.

A `// dartograph:ignore` line comment suppresses dead reporting for the
declaration it heads (retained as `retentionReason: inlineIgnore`) — a decision
by the repository author, recorded in the graph itself.

dartograph does not decide what is safe to delete and never deletes code. The
evidence and limitations attached to every finding require human review. It is a
whole-project reachability tool, not a reimplementation of `dart analyze`'s
library-local `unused_element`.

## Analysis limitations and guarantees

Limitations:

- Conditional imports/exports: the analyzer resolves one configuration. The
  libraries of the other configurations, and every library they import, are
  retained as `conditionalConfiguration` roots, so code reachable only from an
  unselected branch is not reported. This also keeps unrelated declarations of
  a library that such a branch imports.
- Identifiers in documentation comments (`/// Replaces [LegacyParser].`) count
  as references. A declaration mentioned only in doc comments is not reported,
  and the mention appears in `impact`, `query`, and `cycles`.
- String routes not connected to a route table are reported as limitations and
  never used as deletion evidence.
- Generated code older than its source is reported as a limitation; generated
  declarations themselves are conservatively retained. Because they are roots,
  the hand-written declarations they use are retained too, such as a model
  class that a generated `_$UserFromJson` constructs even when nothing else
  uses that model. Generated files are recognized by suffix: `.g.dart`,
  `.freezed.dart`, `.chopper.dart`, `.gr.dart`, `.mocks.dart`, `.mapper.dart`,
  `.gen.dart`, and protobuf `.pb*.dart`. Suffixes that hand-written files also
  use, such as injectable's `.config.dart`, are not guessed; keep such outputs
  with `retained_files`.
- A package can contain several `main` functions. By default every `main` under
  `lib/`, `bin/`, and `example/` is retained. Declaring the real build targets
  under `entry_points` in `dartograph.yaml` narrows retention to the `main`
  functions of those files (a template can be generated with `dartograph init`).
  An invalid `dartograph.yaml` fails analysis commands with exit code 2 and a
  diagnostic that names the problem, such as
  `Analysis failed: invalid dartograph.yaml: entry_points file does not exist: bin/cli.dart`.
- Only `lib/`, `bin/`, `example/`, `integration_test/`, and `test/` are
  analyzed. Code used only from `web/`, `tool/`, `hook/`, `benchmark/`, or
  `test_driver/` is reported as unreachable; when those directories hold Dart
  files of the package (or of a `--workspace` member), an
  `unanalyzed-directories:` limitation counts them. Keep such code
  with `retained_names` or `retained_files`.
- Files that `analyzer: exclude:` in `analysis_options.yaml` (or in a file it
  includes) excludes are not analyzed, except generated files (recognized by
  suffix), which are analyzed and retained anyway. A declaration used only from
  an excluded file is reported as unreachable, so analysis commands count the
  excluded non-generated Dart files of the analyzed source directories in an
  `options-excluded-files:` limitation that lists the first three paths.
  Which patterns of an included file apply depends on the analyzer version.
  analyzer 14.6 and later (Dart 3.13 or later) apply all of them relative to
  the `analysis_options.yaml` that includes them. analyzer 14.3–14.5 resolved
  them relative to the included file: a file included from the same directory
  applied all of its patterns, one from an ancestor directory applied only its
  `**/` patterns, and one from a sibling or child directory or through
  `package:` applied none. A package without its own `analysis_options.yaml`
  uses the nearest one in a parent directory, whose patterns are relative to
  that file's directory with every analyzer version.
- The analyzer does not resolve a file under a package's `lib/` whose path has
  a valid percent escape, such as `lib/src/a%20b.dart`, or a `#`, `?`, or
  backslash: it builds the `package:` URI without escaping the path, and the
  URI no longer maps back to the file. Such a file is not in the graph, so a declaration
  used only from it is reported as unreachable; analysis commands count those
  files in an `unresolved-files:` limitation that lists the first three paths.
- `dart:` libraries are resolved from the Dart SDK that dartograph located (see
  Install). When that SDK is older than the `environment.sdk` lower bound of the
  analyzed package (or of a `--workspace` member), SDK libraries and language
  features newer than it may not resolve, so reachability can be incomplete.
  Analysis commands then add an `sdk-below-minimum:` limitation that counts
  those packages and names each pubspec with its lower bound; findings and exit
  codes are unchanged. A package without `environment.sdk`, or with a
  constraint that has no lower bound, is not compared.
- Local path dependencies are opt-in graph inputs through `source_packages` in
  `dartograph.yaml`; each declared package root must be inside the project and
  contain `pubspec.yaml` and `lib/`. This is useful for generated Pigeon/Dart
  source vendored under a project without crawling the whole pub cache.
- Constructors (default, named, and factory) are modeled as their enclosing
  class, not as separate nodes. A `Parser.fromJson(...)` call is a `call` edge
  to `Parser`, and uses inside constructor bodies are attributed to the class.
  Querying a constructor ID reports `notFound`, unused constructors are not
  reported by `dead`, and `impact` works at class granularity for constructor
  changes. For the same reason a redirecting factory (`factory S() = C;`) is a
  `call` edge from `S` to `C`, like the `C()` in a factory body, so `C` stays
  reachable whenever `S` is reached at all, even when `S` is only used as a
  type and the factory is never called.
- Public declarations and public members exported by `lib/<package-name>.dart`
  are retained as the external consumer API, and so is that entry library
  itself when it exports at least one public name: an entry library that only
  re-exports `src/` files is not a file finding, and the libraries it imports
  or exports count as reached (`dead --explain` shows the path from the entry
  library). `--closed-app` drops this retention together with the exported
  declarations. Other top-level `lib/*.dart` libraries of a package that can
  be published (no `publish_to: none`), such as `lib/testing.dart`, are counted
  by a `public-libraries:` limitation when some public declaration or public
  member in them is not a retention root and can therefore be reported. With
  `--workspace`, each member is counted against its own pubspec and entry
  library, one line per package. A `dead` finding carries the root package's
  line, as before, plus the line of each member whose `lib/` code reaches the
  finding's package through declared dependencies or `package:` imports
  (`dev_dependencies` and test imports are not followed). Export from the
  entry library and
  `retained_files` retain members too; an annotation, `// dartograph:ignore`,
  or `retained_names` retains only the declaration it names, so such a class
  with public members is still counted.
  Declarations in a library's part files count for that library.
- Typedefs are not graph nodes. A use of a typedef references the declarations
  in its aliased type, so `typedef Models = List<Model>` keeps `Model`
  reachable wherever `Models` is used. Querying a typedef reports `notFound`,
  unused typedefs are not reported, and a declaration referenced only from the
  body of an unused typedef is reported as unreachable. A typedef exported from
  the entry library keeps its target as public API.
- A declaration exported from the entry library also retains the same-package
  declarations a consumer reaches through it — its supertypes and their public
  members, and the types in its public signatures — as public API, to a fixed
  point. `--closed-app` drops them together with the exported declarations;
  retention from `dartograph.yaml`, an analyzer plugin class or a builder
  factory is applied first and survives `--closed-app`.
- Members that override an inherited member (with or without `@override`),
  including instance fields that implement an inherited getter or setter
  (`@override final String message;`), are retained as roots, because calls dispatched through a supertype or a framework
  are not graph edges. A class kept alive only by such members, such as an
  unused widget that overrides `build()`, is not reported by `dead`;
  `dead --report-override-only` lists these declarations at info severity. It
  also lists a class that only its own `toJson()` keeps alive, which `dead`
  retains because the SDK's JSON encoder calls it.
  A member that fulfils a supertype contract only through inheritance
  (`class Both extends BaseImpl implements Contract {}` taking `perform()` from
  `BaseImpl`) is retained the same way.
- Dynamic calls and native behavior cannot be fully proven by a static graph.
  A method call, property access, index, operator or function call on a
  `dynamic` or unresolved receiver marks the file with
  `source-unresolved-invocations`; the member it uses may still be reported.
- The analysis cache key covers the standard source directories (including a
  nested `build/` such as `lib/build/`; only the package-root `build/` is
  skipped as build output). A file read through a relative import or `part`
  from outside the package root, or from a hidden or root `build` directory,
  is outside the key: the result is then not cached and a
  `cache-external-imports:` limitation counts those files. The same holds for
  a `file:` library outside the package root that a dependency re-exports.
  The `build/` directory of a package nested in a source directory (next to
  `example/pubspec.yaml`) is build output too. A file is covered when the key
  enumerated it, whatever its path looks like: `lib/.dart_tool/` and
  `tool/lib/build/.generated/` are outside the key. The key is matched against
  the path that was read: a link in such a place is outside the key even when it
  points at an enumerated file, and so is a file of a local path dependency in a
  directory the enumeration skips (`package:dep/.dart_tool/…`). Where a path
  leads is part of the key too: the links that were followed, duplicate links
  that were skipped, and the directory a `package_config.json` package root
  or library directory reaches through a link — the analyzed package's own
  `packageUri` included. Incremental runs match a changed file and its
  importers by the real file, so an import through a second link to the same
  directory is resolved again too.
- Symbolic links inside the project are followed like the analyzer does, but a
  directory reached through links is read only once. When several link paths
  resolve to the same directory, only the first in name order is analyzed; a
  directory's real location and one link to it are both analyzed, and link
  cycles are not entered. The analysis commands, `runtime`, `routes`,
  `bridges`, and `schema` count the skipped paths in a
  `symlink-duplicate-directories:` limitation, and declarations under those
  paths are not in the graph.
- A directory that cannot be listed (for example, permission denied) is skipped
  instead of failing the whole run. The same commands count the skipped paths in
  an `unreadable-directories:` limitation, and files under them are not
  analyzed. The count is of paths: a directory reached through a link alias as
  well as its real location counts once per path. The graph commands do not
  visit directories that the analyzed source directories cannot reach
  (`android/`, `ios/Pods`, and similar), but `bridges` and `schema` scan the
  whole package root, so a locked directory there is still counted. If
  the package root itself cannot be listed, the run fails with
  `Analysis failed: a file or directory could not be read (permission denied).`
- `bridges` accepts only direct imports of `package:flutter/services.dart` as
  provenance. Usage through barrels that re-export Flutter services is excluded
  from facts and reported as the `flutter-services-reexports` limitation.
- `bridges --events` records a statically identified EventChannel
  `receiveBroadcastStream()` call as a `stream-listen` fact, even if the
  returned stream is never consumed. It does not prove that the call executes,
  a listener is attached, a subscription is active, or an event is received.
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

Guarantees:

- The analysis cache lives outside the analyzed project, in the OS user cache
  (`~/Library/Caches`, `$XDG_CACHE_HOME`/`~/.cache`, `%LOCALAPPDATA%`) under
  `dartograph/<project-root-hash>`. It is invalidated automatically when project
  or dependency contents, mtimes, package resolution, the analysis options that
  apply (each package's own `analysis_options.yaml` or, without one, the
  nearest one in a parent directory, and every file they reach through
  `include:`, also outside the project), the Dart SDK, the `analyzer` that
  dartograph runs with, or the analysis revision change. Two inputs are not
  keyed: the default options of Blaze workspaces, and `include:` lines
  inside an options file larger than 1 MiB. A missing or corrupted cache never changes results;
  it only costs analysis time. `--incremental-user-cache` keeps the per-file
  fact cache in the same directory (`incremental/`, or
  `incremental-workspace/` with `--workspace`). An explicit
  `--incremental <dir>` inside the analyzed project is meant for trusted
  repositories only: that cache reuses facts whose key matches, and a
  repository could commit forged facts there. dartograph never opens a fact
  cache file that is a symbolic link, a FIFO, or a socket, or that exceeds
  1 GiB; it resolves the facts again and reports
  `incremental-cache-not-read:`.
- For findings with more than 20 retention roots, dartograph records the total
  count, the first 20 as a sample, and `retentionRootsTruncated: true` to keep
  output bounded. The fact that evidence was truncated is never hidden.
- Git queries — `--since`, `affected` (and MCP `since`), the clean-HEAD
  `revision` of `impact --format language-traversal`, and the `--record`
  ledger commit — never run a command named by the analyzed repository or your
  git configuration. Every call disables the configured filter drivers
  (`clean`, `smudge`, `process`) and `core.fsmonitor`, keeps git from
  rewriting the index (which would run the `post-index-change` hook), turns
  off external diff and textconv, does not start git inside submodules, and
  in a partial clone does not let git fetch missing objects from the promisor
  remote (the fetch would run the remote's transport commands, such as
  `core.sshCommand` or `remote.<name>.uploadpack`). Two settings that git
  cannot be told to skip stop the query instead: a filter driver whose name
  contains `=` or is not valid UTF-8, and a promisor remote when git is older
  than 2.45. Then `--since` and `affected` exit 2 naming the cause, the
  traversal document omits `revision` with a `revision-unverified:`
  limitation, and the ledger entry has no commit.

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
