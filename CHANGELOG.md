# Changelog

A Korean version of this changelog is kept in [CHANGELOG.ko.md](CHANGELOG.ko.md).

## Unreleased

## 0.20.0 - 2027-01-02

- Align `dartograph mcp` to the 9-tool common MCP v1 standard: 4-version negotiation (`2025-11-25`..`2024-11-05`), strict `initialize.params` validation, and canonical short `explore` tool name (`dartograph_explore` kept as callable alias).

## 0.19.0 - 2027-01-01

- `impact` adds `--format agent`, a compact packet for AI agents: one line per impacted symbol (depth, declaration location, name, `[direct]` or `[candidate]` evidence and the source line at that location), at most 20 lines unless `--limit` sets another cap, followed by the omitted count and the number of limitations. The default stays `text`, and the output of every existing format is unchanged.

## 0.18.1 - 2026-12-30

- `routes --role client` no longer states a URL, verb or base that depends on the build configuration as proven. A value read from `String.fromEnvironment`, `bool.hasEnvironment` and similar, from a constant that reads one (including another package's, such as `kReleaseMode`), or through a conditional import or export becomes dynamic, and the new `route-environment-values:` limitation counts those expressions. The analyzer's default had been reported with `dynamic: false`. A const constructor is followed through the superclass constructors it calls implicitly, and two imports of one file are judged by the prefix each reference uses.

- `dead` retains an instance `toJson()` that `jsonEncode` can call (it has a body and no required parameter) under the new retention reason `jsonProtocol`, together with what it uses. The call happens inside the SDK, so live models were reported as unreachable. An unused class with such a method is therefore kept by default, as with overrides; `dead --report-override-only` still lists it with the `toJson()` that retains it, `dead --report-test-only` still lists a model only tests build, and a `toJson()` matched by `retained_names` or `retained_files` stays an unconditional root. `impact` adds a `json-protocol-callers:` limitation when such a method is changed or impacted. The incremental cache identity changed, so the first run is a cold one. **Source compatibility:** the public enum `RetentionReason` gains the value `jsonProtocol`, so an exhaustive `switch` over it no longer compiles until you add `RetentionReason.jsonProtocol => …` or a `_` branch. The `index` of the existing values is unchanged.

- `schema` reads relations it used to skip without a limitation: SQL with a backslash before a closing quote (`LIKE '%\'`), `UPDATE OR <action>`, `UPDATE` after a CTE or a trigger's `BEGIN`, `CREATE VIRTUAL`/`TEMP`/`UNLOGGED`/`GLOBAL`/`LOCAL TABLE`, quoted aliases, `INDEXED BY`, parenthesized join groups, and `FROM (TABLE t)`. SQL whose string literal never closes counts as an unresolved operand.

- `routes --role client` counts two kinds of request in `route-call-coverage:` that left no trace: a request method called on a client whose type overrides it (`overridden client`, also when a final variable declared as `Client` or `Dio` is initialized with such a client), and a request function passed without being called (`tear-off`). Resolving URLs in a function with many local variables now takes linear time.

- `bridges` counts channel calls in files that do not import Flutter services directly, such as `kCh.invokeMethod('save')` on a constant from another file, as `unresolved-receiver-invocations` or `unresolved-stream-listens`. `--messages` counts `send` only in files that import a project file using `BasicMessageChannel`, through any branch of a conditional import.

- `bridges` no longer states a channel as proven when a subtype in the scanned sources can override the field, or when another file writes the mutable field or top-level variable; the call becomes an unresolved receiver. A write to a top-level variable counts only where the writing library can import that variable, and assignments to local variables do not count. Overrides and writes in test sources do not affect product files. `schema` uses the same type hierarchy, and neither command treats a private `_x` in another library as an override any more.

## 0.18.0 - 2026-12-27

- `dead`, `query`, `impact` and the other graph commands retain a member that implements a supertype contract through inheritance. When `class Both extends BaseImpl implements Contract {}` gets `perform()` from `BaseImpl`, `BaseImpl.perform` now has an `override` edge to `Contract.perform` and is an `overrideContract` root; it was reported as unreachable although every call through `Contract` runs it. The graph also gains the edges for a write through an explicit setter, the loop target of `for (x in …)`, the operator of a relational pattern (`case > limit`), the type annotation of each variable in a top-level variable list, a typedef used in any position (not only as a type annotation), and a constructor reached through a tear-off or a dot shorthand. The contract can be declared outside the analyzed sources, including the Dart SDK: with `class Child extends Base implements Comparable<Object> {}`, `Base.compareTo` is an `overrideContract` root.

- A declaration exported from `lib/<package-name>.dart` now also retains, as public API, the same-package declarations a consumer can reach through it: its supertypes and their public members, the target of an exported typedef, and the types in its public signatures (to a fixed point). `Base.helper` was reported as unreachable when only `class Public extends Base {}` was exported. `--closed-app` removes these roots together with the exported declarations. The bound of a type parameter is part of the signature: an exported `typedef Factory<T extends Model> = T Function();` retains `Model` and its public members, and so does a bound on a generic function type.

- `dead --closed-app` keeps a declaration that is retained for another reason as well as for being exported. Retention from `dartograph.yaml` (`retained_names`, `retained_files`), an analyzer plugin class and a `build.yaml` builder factory is now applied before public-API retention, so the declaration carries that reason and survives `--closed-app`; it used to carry only `publicApi` and was reported. Plugin roots are limited to type declarations of the package whose pubspec declares the plugin. Only classes are plugin roots (an enum in the plugin file is not), and in a pub workspace a file belongs to the innermost member that contains it.

- `source-unresolved-invocations` also counts a property read or write, an index, a user-definable operator and a function call on a `dynamic` or unresolved receiver. Only method calls were counted, so `d.value`, `d.s = 1` and `d[0]` on a `dynamic` value left the members they use reported as unreachable with no limitation. A compound assignment on a `dynamic` value (`d += 1`) is counted as well.

- `impact --workspace` and `dead --workspace --report-test-only` classify the tests of workspace members as tests. Only the test directories of the scan root were recognized, so for a member under `pkgs/m` the `tests` list and `--format test-list` were empty, the `test-coverage` factor added its points, and test-only declarations were not found. `generated-code-staleness:` counts the generated files of workspace members, and `deps` reads analyzer plugin packages from the nearest `analysis_options.yaml` and the files it includes by relative path or `file:` URI.

- The analysis cache covers three more inputs: a `build/` directory inside a standard source directory (for example `lib/build/`; only the package-root `build/` is build output), the library directory a `package_config.json` entry names with `packageUri` when it is not `lib/`, and the imports and exports of a library that is not itself analyzed but is imported by one that is (a barrel under `tool/` or a path excluded by analysis options). `impact --before`, `bridges` and `schema` read `lib/build/` too. When an analyzed file reads, through a relative import or `part`, a file that the cache key cannot cover (outside the package root, or in a hidden or root `build` directory), the result is not written to the cache, the files that read it are resolved again on every incremental run, and a `cache-external-imports:` limitation counts them. The same holds for a `file:` library outside the package root that is reached through a dependency (a barrel of a path dependency that re-exports `file:///…/shared/base.dart`), and `impact --before` adds an `external-inputs-not-compared:` limitation when a snapshot reads files outside the compared set. Generated files in a hidden directory under a source `build/` (`lib/build/.generated/m.g.dart`) are part of the key and of the two-snapshot comparison. The `build/` directory of a package nested in a source directory (`example/build/` next to `example/pubspec.yaml`) is build output, also when that package is the one being scanned (`bridges example`). Whether a file is covered is decided by looking it up in the files the key enumerated, not by the shape of its path: a file read from `tool/lib/build/.generated/` or `lib/.dart_tool/` is outside the key although a `lib` segment precedes it, so such a result is no longer cached and `impact --before` reports it as not compared. The lookup is by the path the analyzer read, not by the file a link leads to: a link in a place the key does not enumerate (`lib/src/.generated/base.dart -> ../a.dart`, or a hidden directory that is a link) is outside the key even when its target is in it, because pointing it at another enumerated file leaves the key unchanged. A `package:` file of a local path dependency is looked up the same way, so `package:dep/.dart_tool/m.g.dart` — imported directly, re-exported by the dependency's barrel, or a `part` of it — is outside the key; only dependencies under the pub cache are covered by their path alone. Where a path leads is part of the key as well: the links the enumeration followed, the duplicate directory links it skipped, and the directory that a `package_config.json` root or library path reaches through a link. The full cache key, the incremental fingerprint and the inputs `impact --before` compares hold the same mappings. Pointing a package root link (`rootUri: ../.dep` with `.dep -> a`) or a duplicate directory link at another directory that was already enumerated changed no file and no file list, so the full and incremental caches returned the old result; the incremental cache and `impact --before` also missed a retargeted duplicate link. `impact --before` now lists such a path with `seedReason: changed-link-target`, and adds `external-inputs-not-compared:` when local dependency files or link targets outside the analysis root differ between the two snapshots. The library directory of the analyzed package itself is mapped as well: with `packageUri: lib/src/.generated/` and `.generated -> a`, pointing the link at `b` left the full key, the incremental fingerprint and the compared inputs unchanged, because the package was skipped before its mapping was recorded. A package root link inside `.dart_tool/` (`dep: {path: .dart_tool/dep}`) is listed by `impact --before` like any other link; only the bytes of the generated configuration file stay out of the comparison. Incremental runs connect a changed file and the units that read it by the real file as well as by the path: with `lib/src/aa -> a` and `lib/src/zz -> a` the enumeration lists the file as `a/base.dart` and `aa/base.dart`, so a unit that imports `zz/base.dart` was not resolved again after `a/base.dart` changed. Existing caches are not reused (`cache-v48`).

- `routes --role client` no longer emits a static fact for a URL it cannot prove. A local variable written by `for (x in …)` or a pattern assignment (`(url, _) = …`) is no longer read from its initializer. An instance `final` field that a subtype in the analyzed sources overrides is a value, not its initializer. A host-only literal followed directly by a value (`Uri.parse('https://api.example.com$path')`) is dynamic instead of the template `/`, and so is a value followed by `//`. `Uri.parse(s, start, end)` is dynamic, and a `Uri.https` path starting with `//` is a path, not a new authority. A field is also a value when a subtype gets another getter for it from a mixin or a superclass without declaring one (`class Api = Base with Replacement;`), and an override that exists only in test files counts only with `--include-tests`.

- `routes --role client` drops the literal dio base and verb when the configuration may have been written through another reference: a `baseUrl` or `method` write through a parameter (`void configure(Dio d) { d.options.baseUrl = … }`), an alias (`final other = dio`, `final o = dio.options`) or an injected field now discards every literal base, as the documentation already said for writes of unknown ownership, and two `Dio` instances built from one `BaseOptions` variable lose it when either is written. Only the `Dio`, `BaseOptions` and `Options` constructors declared by package:dio are read (a project subclass may ignore its arguments). A base URL with a query or fragment makes the call dynamic, a path rewritten by an interceptor no longer leaves `channelPrefix` or `authority`, a mutable `static` field is not a `methodEnum` case, and writes in test files are ignored unless `--include-tests` is given. A write through a variable whose value was not seen — the variable a loop declares (`for (final d in clients) d.options.baseUrl = …`) — or through a `dynamic` receiver discards the literal bases too; only a variable that holds a fresh `Dio(…)` or `BaseOptions(…)` keeps a write to itself. After a base URL that ends in a query or fragment, a path that starts with a value (`'$p/items'`) is dynamic as well; it was reported as `/items`. The same holds for `options = …` on a `dynamic` receiver, for a field assigned through its receiver (`box.client = dio; box.client.options.baseUrl = …`), and for a write through a field that a subtype or mixin replaces with a getter (`Dio get x => shared`). A cascade is the first setup of a new client only as a direct section of `Dio()` or `Dio(BaseOptions(…))`: `Dio(opts)..options.baseUrl = …` writes the `opts` other clients share, a write inside a callback in a cascade (`Box()..run(() { dio.options.baseUrl = …; })`) counts as a write, and a cascade on a project subclass discards every literal base. Which client a `Dio` is and which `BaseOptions` object it holds are tracked separately, since a new client can hold an options object that another one holds: `Dio(d.options)`, `e.options = opts`, `e.options = d.options` and a cascade that attaches one before it writes (`Dio()..options = opts..options.baseUrl = …`) share the object, so `e.options.baseUrl = …` also drops the base and verb of `d` and of every client built from `opts`, while clients that share nothing keep theirs. When the origin of the object cannot be followed — an alias of a `BaseOptions` variable, a function result, a constructor parameter, a project subclass (`AppDio() : super(opts)`) — the write discards every literal base. So does a write whose receiver is typed by a type parameter (`T extends Dio`, `T extends BaseOptions`) or by the mixin that declares `baseUrl` (`OptionsMixin`), and a write to the implicit `this` of an extension or subtype (`extension on Dio { void reset() { options = …; } }`). A dio call that is itself a cascade section is read with only the sections before it: in `Dio(old)..request('/early')..options = next..request('/orders')` the first call uses `old` and the second `next`, where both used `old` before. After a section that cannot be read (a compound assignment, an options value of unknown origin) the later calls are unknown. A cascade on a project subclass stays a write to an unknown owner after `..options = BaseOptions()`, because the subclass may override the `options` getter (`BaseOptions get options => shared`). A constructor of an extension type creates no object: with `extension type View(Dio wrapped) implements Dio`, `View(d)` is `d` itself, and `Settings(opts)` is `opts`. A write through such a wrapper (`View(d)..options = next`, `Settings(opts)..baseUrl = …`) was read as the initial configuration of a new object and left `d` with its old base and verb. It is now a write through the wrapped variable; a wrapper kept in a variable, or made by a named or factory constructor, is a write whose owner is unknown.

- `routes --role client` resolves URL expressions within a budget (512 parts, 8,192 literal characters and 4,096 steps per expression) and remembers the result of each declaration. A chain of declarations that interpolate each other many times (`a1 = '${a0}${a0}…'` up to `a6`) used memory exponentially — 1.4 kB of source took over 5 GB — and is now a dynamic fact counted by the new `route-value-budget:` limitation.

- `bridges` reports a `MethodChannel` receiver only when every path to the call gives the same channel. The default mode trusted the last assignment in source order, so a channel reassigned in one branch of `if`/`switch`/`?:`, in a loop body, in a `try` body, inside a closure or local function, by a pattern assignment or by `for (ch in …)` was reported with the wrong name as `dynamic: false`; those calls are now `unresolved-receiver-invocations`. A mutable field or top-level variable that is reassigned anywhere no longer contributes its initializer, `this.ch = …` is the value only inside that method, and a field without an initializer that is written exactly once (`late final` assigned in the constructor, or a constructor initializer) resolves to that channel regardless of member order. `--messages` and `--events` share the same tracking. The single write is read in the scope where it stands: a constructor parameter that shadows a top-level constant (`C(String name) : ch = MethodChannel(name)`) is not that constant. After a `try`, a channel is known only when the body and every `catch` clause leave the same one; the arms of a `switch` expression, a collection `if` and the right side of `&&`, `||` and `??` are paths that may not run; and the updaters of a `for` loop run after its body. A value that a method assigned to a field or top-level variable is not trusted after a call or `await` that may assign it again (`ch = a; update(); ch.invokeMethod(…)`), also when that call is later in a loop body and reaches the next iteration. A `finally` block's write replaces what the `try` block wrote, a `catch` block may see any value the `try` block assigned, an assignment in a `when` guard has run when the next arm is tried, `continue` reaches a `for` updater (and a `do` condition) with the value from before the rest of the body, and a `break` out of a labeled block or the middle of a `switch` arm skips the writes after it. `this..ch = …` writes the field like `this.ch = …`, and a write through another receiver (`other.ch = …`) may be the same object. A name that the enclosing class declares itself as a getter or method shadows a top-level constant in a channel initializer (`MethodChannel(name)` with `String get name`); an inherited member does not. A `switch` without cases (`switch (x) {}` on a `Never` value) no longer makes `bridges` fail with exit 2. The representation field of an extension type (`extension type C(String name)`) and the parameters of a primary constructor shadow a top-level constant in the same way. A call or `await` in a `when` guard reaches the next arm as its assignments do; a `switch` statement with a labeled case is read like a loop, because `continue label` enters that case with what another case wrote; a field write through another receiver (`same.ch = …`, `same..ch = …` with `final same = this`) also counts where a loop comes back and where a `finally` block ends; an argument after `?.` and the right side of `??=` may not be evaluated; and `yield` lets other code run as `await` does. `continue label` enters the body of the labeled case without its pattern or `when` guard, so that body does not start from what the guard assigned; a body shared by several cases (`case 1 when a: case 2 when b:`) is read the same way. `?.` skips the whole selector chain after it, so the arguments of `x?.next()(ch = …)` and of a call after `!` may not be evaluated either. Each `case` body has its own scope: a constant or variable declared in one case (`case 1: const name = 'inner';`) is not the `name` of another case or of the code after the `switch`, also when `continue label` jumps there, and a declaration that is the whole body of an `if` or a loop (`if (flag) const name = 'inner';`) is not visible after it. The value of a map entry with a null-aware key (`{?key: value}`) is not evaluated when the key is null, so an assignment in it may not have run.

- `schema` resolves a table or SQL name passed as an identifier in the lexical scope of the call instead of a file-wide name table. A getter, parameter, catch variable, pattern variable or loop variable that shadows a constant makes the use dynamic (`dynamic-relation-names`), and a field of another class or a local constant of another function is no longer used: `class A { String get table => 'users'; … db.query(table) }` was reported as `orders` because class `B` had `final table = 'orders'`. An instance field is a value only when no subtype in the scanned sources can replace it: when `class B extends A` overrides `table`, the inherited `A.run` reads `B.table`, so `db.query(table)` in `A` is dynamic (subtypes are found across files, through mixins, class aliases and typedefs). A mixin is taken for a project declaration only when the reference resolves to one — declared in the same library, or imported from a project file that declares or re-exports it, under the same import prefix. `with ext.External`, a typedef of it (`typedef Renamed = ext.External`), and a bare name that only another package or an unimported project file provides are unseen mixins, so the field is dynamic even when a class of that name exists elsewhere in the project. What decides is where a mixin is applied, not what it is called: a mixin a subtype applies sits above the field even when the declaring type already has a supertype or mixin of that name (`class A extends External` with `class B extends A with ext.External`, or the same outside mixin applied by both), and only what the declaring type and its supertypes apply is below the field. A supertype counts as one of the project's declarations only when the reference resolves to it: with `class A extends ext.B` and `class B extends A with ext.External`, the local `B` is a subtype of `A` and not the `ext.B` that `A` extends, so its mixin is checked. Type declarations are told apart by the library that declares them, not by their name alone. `class A extends base.A` that overrides the field makes the read in `base.A` dynamic (the two were one type without a subtype before), and a second `Mid` in another file no longer closes `A → Mid → B → A` into a cycle that hid the mixin applied by the subtype `B`. A supertype reference is followed through the imports, exports and parts of its file to one declaration; a reference that cannot be resolved (another package, a conditional import) may be any project declaration of that name. Two unrelated declarations that share a name no longer make each other's fields dynamic. `static` fields and top-level constants are not virtual, and a top-level constant of the same file is what a subclass method reads when the member is only inherited, as in Dart's own lookup. Column names (`method`) are emitted as written — floor `@ColumnInfo(name: 'a.b%')` and drift `.named('a.b%')` give `a.b%`, not `a%2Eb%25` — and only relation names (`channel`) escape `.` and `%`.

- `runtime` reads `dart:io`, `dart:isolate` and `dart:ffi` types through an import prefix. With `import 'dart:io' as io`, `io.Platform.environment['KEY']` and `io.Process.run(…)` produced no `env` or executable fact, so `runtime --verify --fail-on` passed without seeing them.

- git subprocesses (`--since`, `affected`, `impact --format language-traversal`, `--record`) run with every inherited `GIT_*` variable removed, so `GIT_DIR` from a git hook no longer points the diff at another repository. They get a closed stdin, a two-minute deadline, a 64 MiB stdout limit and a 16 MiB stderr limit; a git that exceeds them is terminated (SIGTERM, then SIGKILL) and reported as a refused git call instead of hanging the CLI or the MCP server. An error while reading the output of git is a refused call too, not the end of the output. `--record` stores the commit of the analyzed package root rather than of the current directory, wherever the root is written (`dead ROOT --format json --record L` recorded no commit).

- `setup` keeps the permissions of a configuration file it rewrites (a `0600` `.mcp.json` or `config.toml` became `0644`) and refuses with exit 64 to write through a configuration file that is a symbolic link instead of replacing the link with a regular file. `--install --force` still replaces it. Installing or removing the Claude target checks every file before writing any.

- MCP `tools/call` rejects arguments that do not match the tool's `inputSchema` — an unknown key, a value of the wrong type, or `arguments` that is not an object — with JSON-RPC error `-32602` before the tool runs. Boolean parameters take JSON booleans only: the strings `"true"` and `"false"` are rejected (`closedApp` and `workspace` used to accept the strings, and `strict: "true"` ran without the gate). An explicit `null` is not a value of any type: `depth: null`, `limit: null` or `baseline: null` is rejected like `strict: null`; leave the key out to use the default.

- `query --baseline` suppresses file findings as `dead --baseline` does; a file in the baseline was reported with `suppressedByBaseline: false`.

- The result ledger skips a line that is not valid UTF-8 or is longer than 1 MiB and counts it, instead of failing the whole read, and refuses a ledger that is not a regular file. The incremental fact cache is written atomically and read only from a regular file of at most 1 GiB. `runtime --execute` closes the child's stdin, so an entrypoint that waits for input ends instead of running into the timeout. `--record` applies the same 1 MiB limit before it writes: an entry with more failed item IDs than fit keeps the first ones and records the number left out as `failedItemsOmitted` (with a note on stderr); such a line used to be written whole and then skipped by `history`. `--record` writes `--include-tests` as `true` (the package root after it was recorded as its value), and a run that ends with a usage error records a commit only when its positional arguments match the command's form — `affected lib` no longer records the `HEAD` of a directory named like the git ref.

- The composite action builds the report from stdout only. stderr was merged into it, so a warning from the CLI broke the JSON or SARIF report; stderr is now shown in the job log, and is used as the report only when the CLI exits with 2 or 64 and wrote nothing to stdout. An `output-file` that contains a line break is rejected with 64.

- Documentation: the `dead --closed-app` examples in the READMEs include the required `--format`, the usage guide names the `closed-app:` limitation as the CLI prints it, and the conformance count names the 14 `sql-relations` cases that `schema` runs in addition to the 101 http cases.

- Analysis commands that build the dependency graph (such as `dead`, `query`, `impact`, `graph`, `cycles`, `metrics`, and `deps`) add an `unresolved-files:` limitation for Dart files in the analyzed source directories that the analyzer does not resolve, with their count and the first three paths in path order. The analyzer resolves a file only when its path maps to a URI and back, and it turns a path under a package's `lib/` into a `package:` URI without escaping it, so a path with a valid percent escape, such as `lib/src/a%20b.dart` or `lib/src%20dir/c.dart`, or with `#` or `?`, which start a URI fragment or query, or with a backslash, which the URI parser reads as `/`, is not resolved (the `file:` URIs of `bin/` and `test/`, and invalid escapes such as `%zz`, are). Such a file was missing from the graph with no finding and no limitation, so a declaration used only from it was reported as unreachable for no visible reason, even when another library imports it as `src/a%2520b.dart` and `dart analyze` is clean. Findings and exit codes are unchanged; the limitation names the cause. `runtime`, `routes`, `bridges`, and `schema`, which resolve units outside the graph, do not add it. The analysis cache identity is bumped.

- Graph commands run with `--workspace` (such as `dead`, `query`, `impact`, `graph`, `cycles`, `metrics`, and `deps`; not `runtime`) report nested workspace members that aggregation does not analyze, so nothing that pub includes and dartograph does not analyze stays silent. A nested member is a package that a member's own pubspec lists under `workspace:`, and pub resolves it together with the rest of the workspace. Aggregation follows only the root pubspec's list, so such a member's sources were not analyzed and nothing said so: `dead --workspace` reported 0 findings although the nested member had an unused class. Each declaring package gets one line: `workspace-members-not-indexed: pkgs/nest/sub are nested workspace members declared by pkgs/nest; --workspace aggregates only the members listed in the root pubspec; run dartograph on each member root`. Each line names the first three directories and counts the rest (`… and 1997 more`). The pubspecs of declared nested members are followed too, so `pkgs/nest/sub/deeper`, declared by `pkgs/nest/sub`, gets a line of its own. A pubspec that is not followed gets a `workspace members that … may declare were not followed (…)` line naming the package, for one of four reasons: nesting deeper than 32 levels; a hidden or `build` directory, which the analysis cache key does not cover; a linked pubspec; or an unreadable pubspec, such as one over the 1 MiB configuration limit. Cycles are cut. Glob entries, which pub accepts from language version 3.11, are matched against package directories (directories with a `pubspec.yaml`) when they use only `*` and `?`, such as `sub_*`, `*`, or `packages/*`, and each matched directory is judged on its own. Hidden and `build` directories are not matched. pub matches them, so a glob whose text can match such a name gets a separate `hidden or build directories that … can match are not matched by dartograph` line, decided from the pattern alone so that cached results stay correct. Some globs are not expanded and are listed with a reason in a `workspace member globs declared by … were not expanded: …` line: unsupported glob syntax (`**`, `[...]`, `{...}`, `\`), no package directory matching outside hidden and `build` directories, a glob that crosses a directory link (links are not followed while expanding), an unreadable directory, or an exhausted expansion budget. The budget is shared by all globs of one analysis; directory listings are remembered within it. Echoed entries are cut at 200 characters. `--workspace` itself still does not expand root globs. A directory is not counted when the root list already aggregates it, or when an analyzed file's nearest package is that directory: a nested member inside a standard source directory of its member (such as `pkgs/nest/example`), whose files are analyzed, or a `source_packages` package, whose `lib/` is analyzed (its other directories are not, as for any `source_packages` package). A directory in which only a package nested inside it is analyzed is still counted, as is a nested member without Dart files. Entries that pub rejects, absolute paths and paths with `..`, are skipped. Without `--workspace` the output is unchanged. Findings and exit codes are unchanged.

- `dead` file findings for the libraries of `--workspace` members and `source_packages` name the library's own file. Their source was derived from the library ID as if every `package:` library lived in the scanned root's `lib/`, so `package:a/orphan.dart` in member `pkgs/a` was reported at `lib/orphan.dart` (another file of the root package, or one that does not exist), while declaration findings and `query` in the same run gave `pkgs/a/lib/orphan.dart`. The wrong path reached the text, GitHub Actions, SARIF, and Markdown locations, the CODEOWNERS grouping, the `include`/`exclude` globs of `dartograph.yaml`, `--since`, and the per-file `source-*` limitations attached to the finding. File findings now use the path the index records for the library, as declaration findings do; the ID-derived path remains only for a library node without one. Finding IDs and baseline fingerprints are unchanged. In a workspace built from 30 published packages from the pub cache, the five file findings of the `collection` member moved from `lib/<name>.dart` to `pkgs/collection/lib/<name>.dart`, and nothing else changed.

- With `--workspace`, the `public-libraries:` limitation counts each member against its own pubspec and entry library (`pkgs/a/lib/testing.dart is a public library outside pkgs/a/lib/a.dart; …`), one line per package; command output lists them sorted with the other limitations. It read only the root pubspec, so in the common workspace whose root is `publish_to: none` it never appeared, although each member analyzed on its own reported it. Members with `publish_to: none` are not counted. Every line is in the top-level `limitations`. On `dead` findings, the root package's line is attached to every finding as before, and a member's line is attached to the findings in that member and in every package it reaches, transitively, through its declared `dependencies` or a `package:` import or export in a file under its `lib/` (an undeclared import of a sibling member resolves in a workspace; a `source_packages` package counts as part of the root package): a consumer-only declaration in the member's public library can be what leaves code in those packages unreachable, as when `pkgs/b/lib/testing.dart` is the only caller of a function in its dependency `pkgs/c`. `dev_dependencies` and imports in `test/`, `bin/`, or `example/` are not followed, because code reached from there is already retained; following them tied most members of a workspace with a shared test helper into one cycle. A finding carries a member's line only when that member's `lib/` code can reach it, so a package that many members depend on, such as a shared core, carries all of their lines, while an unrelated member's findings carry none of them. `dead --explain` and `query` documents keep the full list as before. In the 30-member workspace above, six members (`args`, `cli_util`, `glob`, `http`, `matcher`, `shelf`) gain a line, each matching that member's own run apart from the member path prefix. That holds there because no member has its own `dartograph.yaml`: member configurations are not read under `--workspace` (reported as `workspace-member-config-ignored:`), so a member that keeps a library with its own `retained_files` can get a line its own run does not have. Findings and exit codes are unchanged. The analysis cache identity and the cache format version are bumped.

- `rules --config` diagnostics cut a message longer than 400 characters (runes) with an ellipsis, as the `dartograph.yaml` diagnostics already do. The message ends with the key or layer name it echoes, so a 5,000-character unknown key made a 5,000-character diagnostic line.

- `dead` no longer reports the entry library `lib/<package-name>.dart` as an unreachable file when it only re-exports other libraries. Its exported declarations were retained as public API because of it, yet the file had no declarations of its own and was reported with `no reachable declaration or reachable library import` (exit 1), while `dead --explain` answered that an exported declaration is retained as `publicApi` and the library that exports it is unreachable. In a corpus of 65 published packages from the pub cache, `json_annotation` and `chopper_generator` failed `dead` only because of this, and `test_api` and `test_core` had their entry library and the top-level library it exports reported. The entry library is now a `publicApi` retention root whenever it exports at least one public name, so it is listed in `retentionRootsChecked`, and the libraries it imports or exports count as reached files; their unused declarations are still reported. `dead --explain` and `query` show such a library's path from the entry library with the import or export edge as evidence (reason `reachable from a retained library` when none of the entry library's own declarations is reachable, for example a pure re-export barrel or one whose only declaration is an unused private one), and a library that contains a reachable declaration keeps that declaration as its witness. Applications (`publish_to: none`) are treated the same way, as their exported declarations already were. `--closed-app` drops this root together with the exported declarations, so the entry library is reported there as before. An entry library that exports no public name is still reported. The analysis cache identity is bumped.

- The `public-libraries:` limitation no longer counts a top-level library in which no public declaration can be reported as unreachable: every public top-level declaration and every public member is a retention root, as with a `build.yaml` builder factory (`lib/builder.dart`), a `main` function, an `@pragma('vm:entry-point')` function, or a file kept by `retained_files` in `dartograph.yaml`. The limitation counted every top-level declaration not retained as public API, and it was computed before builder and configuration retention, so following its own advice (`retain them with retained_files`) did not remove it. A class kept by an annotation, `// dartograph:ignore`, or `retained_names` still counts when it has public members, because those retain the class but not its members, and a member used only by package consumers is still reported. Enum constants of a retained enum and private members are not counted. Declarations in a library's part files now count for that library, so a library whose consumer-only class sits in a part (or a library made only of parts) is counted, and a top-level part file is no longer listed as a library of its own. When a counted library has an unnamed extension, which cannot be exported, the advice adds that its file can be kept with `retained_files`. With one library it now reads `lib/testing.dart is a public library outside lib/<package-name>.dart; its declarations are …` instead of `lib/testing.dart are public libraries …`.

- `rules --config` diagnostics add the line and column of a YAML syntax error, as the `dartograph.yaml` and `pubspec.yaml` diagnostics already do: `Analysis failed: invalid rules configuration: Duplicate mapping key. (line 3, column 5)` instead of the parser message alone. The column counts UTF-16 code units, as in those diagnostics (a character outside the Basic Multilingual Plane, such as an emoji, counts as two), and an unterminated quoted string is reported at the end of the file, where the YAML parser stops. The exit code stays 2, and the configuration path is still not echoed.

- Analysis commands report `Analysis failed: the package root was not found or is not a directory.` (with a hint to pass the package directory) when the package root argument is a path that does not exist, a dangling link, a link loop, a path that cannot be reached because a parent directory denies access, or a file such as `lib/main.dart`, instead of `Analysis failed: unable to index the package.`. This covers every analysis command that takes a package root, including `compare`, `impact --before`, `impact --format language-traversal`, `bridges`, `schema`, `routes`, and `runtime`; `init` keeps its own `Init failed: …` messages. The path is not echoed, and the exit code stays 2. A link to a package directory is still followed.

- Analysis commands name the configuration problem instead of failing with only `Analysis failed: unable to index the package.` when `dartograph.yaml` is invalid (for example an `entry_points` file that does not exist, an `include:` that is not a list, a `source_packages` entry outside the project, or malformed YAML), when the analyzed `pubspec.yaml` (or a `--workspace` member's or a `source_packages` package's pubspec) is not valid YAML, is not UTF-8, exceeds the 1 MiB configuration limit, or has an invalid package name, when the package config read for `source_packages` is invalid, or when `--workspace` is given for a root that has no `pubspec.yaml` or declares no workspace members. The diagnostic names the file and the check, such as `Analysis failed: invalid dartograph.yaml: entry_points file does not exist: bin/cli.dart` or `Analysis failed: invalid .dart_tool/package_config.json: rootUri is not a valid URI: …`; YAML syntax errors carry their line and column in that file, and configuration values are echoed with control characters escaped; a message longer than 400 characters is cut with an ellipsis. The exit code stays 2. These errors also no longer reach a wrong diagnosis: `impact --symbol`, `impact --since`, `impact --before`, and `impact --changed` with a valid list reported them as `Invalid changed list` with exit code 64, and `schema` and `routes` reported a `source_packages` error as control characters in a source path. They now exit 2 with the same diagnostic. A malformed `--changed` list is still a usage error (64). With `source_packages`, the package config is now read with the same 16 MiB limit as the analysis cache key (it was read with the 1 MiB configuration limit, so a large monorepo's package config failed the run), and an entry whose root no longer exists, such as a removed path dependency, is skipped instead of failing the run with `unable to index the package`.

- Analysis commands add an `options-excluded-files:` limitation that counts the non-generated Dart files of the analyzed source directories that analysis options exclude (`analyzer: exclude:` in `analysis_options.yaml` or a file it includes) and lists the first three in path order. Such files are not analyzed, so a declaration used only from them is reported as unreachable, and the output did not say why; with analyzer 14.6 and later this also happens for patterns of an included lint package. Generated files (still analyzed and retained), hidden paths, paths reached only through links, and directories outside `lib/`, `bin/`, `example/`, `integration_test/`, and `test/` are not counted. A nested package that the analyzer analyzes as its own context (it has its own `.dart_tool/package_config.json`) is judged by its own options only: a file that just the outer options would exclude is analyzed and not counted, while a file its own options exclude, such as `example/lib/inner_excluded.dart`, is counted. Without its own package config the nested folder is part of the outer context, and both options files apply. Findings and exit codes are unchanged.

- The analysis cache is no longer reused after an options file reached through `include:` changes, or when dartograph runs with a different `analyzer` than the one that wrote the cache. The key hashed only files named `analysis_options.yaml` in the project and in dependency roots, so editing a same-directory `shared_options.yaml`, an ancestor `../../analysis_options.yaml`, a sibling directory's file, or a lint package file reached through `package:` returned the previous result. The key also held no analyzer version, so a global install, an AOT binary, and a repository checkout that resolved different analyzer minors returned each other's results. The same happened in a monorepo whose package has no `analysis_options.yaml` and inherits the nearest one in a parent directory, as the analyzer does. The key now hashes that inherited file, every file of the include chains (string and list forms, recursively, `package:` resolved through the package config, `file:` URIs), and the analyzer identity: the resolved analyzer package version under the Dart VM, and the executable's path, size, and modification time for an AOT binary. The analysis cache identity is bumped.

- Analysis commands add an `sdk-below-minimum:` limitation when the Dart SDK used for analysis is older than the `environment.sdk` lower bound of the analyzed package (and, with `--workspace`, of each member), such as Dart 3.11.0 for a package that declares `sdk: ^3.13.0`. SDK libraries and language features newer than that SDK may not resolve, so reachability can be incomplete. The limitation counts the packages and names each pubspec with its parsed lower bound (`pubspec.yaml (>=3.13.0)`, the first three in path order). It is not an error: findings and exit codes are unchanged. Nothing is reported for a package without `environment.sdk`, for a constraint without a lower bound such as `any`, or when the SDK version or the constraint cannot be read. Bounds compare as pub compares them, so a pre-release SDK such as `3.14.0-150.0.dev` is below `^3.14.0` but satisfies `>=3.14.0-0`. The analysis cache identity is bumped, and dartograph now depends directly on `pub_semver`, which `analyzer` already depends on.

- Widened the validated `analyzer` dependency range to `>=14.3.0 <14.8.0`, adding analyzer 14.6 and 14.7 to the verified set (14.3–14.7). analyzer 14.6 and later require Dart 3.13, so on Dart 3.11 and 3.12 pub keeps resolving analyzer 14.5. One result can differ by analyzer version. analyzer 14.6 fixed `analyzer: exclude:` patterns that come from an included options file so that they are relative to the package's own `analysis_options.yaml` again. analyzer 14.3–14.5 resolved them relative to the included file: a file included from the same directory applied all of its patterns, one included from an ancestor directory (`../../analysis_options.yaml`) applied only its `**/` patterns, and one included from a sibling or child directory or through `package:` (`include: package:my_lints/options.yaml`) applied none. With analyzer 14.6 or later every pattern applies like a direct `exclude:`: excluded generated files (recognized by suffix) are still analyzed and retained, but other excluded files are not, so `dead` can report a declaration used only from them. The new `options-excluded-files:` limitation names such files.

- Analysis no longer fails with only `Analysis failed: unable to index the package.` when an AOT install cannot find the Dart SDK or a directory cannot be listed (#160). An AOT install (`dart install`, `dart compile exe`) is not a Dart VM, and 0.17.0 found the SDK only through a real `dart` on `PATH`; otherwise analyzer guessed a directory next to the executable and failed while reading `lib/_internal/allowed_experiments.json`. This is what happened with only Flutter's `bin/dart` wrapper on `PATH`, with `DART_SDK` set, or on Windows with Flutter's `dart.bat`. The SDK is now looked up, in order, two levels above the running executable (the VM's own SDK when dartograph runs on the Dart VM), in `DART_SDK`, in `$FLUTTER_ROOT/bin/cache/dart-sdk`, through the `dart` on `PATH` (resolving links, and using `bin/cache/dart-sdk` for the Flutter wrapper, `dart.bat` on Windows), and finally in the `dart-sdk` directory next to the executable and in the executable's own directory, which analyzer used to try. This changes precedence: `DART_SDK` and `FLUTTER_ROOT` now win over the `dart` on `PATH`, which 0.17.0 used whenever it pointed into an SDK. When none is found, analysis exits 2 with `Analysis failed: the Dart SDK could not be located. …` before reading the cache, so a warm cache no longer makes the same run succeed one time and fail another. The SDK's `version` is part of the analysis cache keys, so switching SDKs no longer reuses results. A directory that cannot be listed (for example, permission denied) is skipped and counted in an `unreadable-directories:` limitation by the analysis commands, `runtime`, `routes`, `bridges`, and `schema`. The count is of paths, so a directory reached through a link alias as well as its real location counts once per path. The skipped paths are part of the analysis cache key, so locking or unlocking a directory does not reuse a result with a stale limitation. The graph walk no longer visits directories that the analyzed source directories cannot reach, so a locked `android/.gradle` subdirectory no longer fails the graph commands; `bridges` and `schema` scan the whole package root and still count it. The cache key now also covers hidden directories inside the standard source directories (such as `lib/.generated/`), where generated files were already analyzed, so editing them no longer reuses a stale result. A permission failure that still stops a run (the package root itself, or an input file) is reported as `Analysis failed: a file or directory could not be read (permission denied). …`. Other failures keep the previous message, and no message echoes paths.

- The composite action takes an `sdk` input that is passed to `dart-lang/setup-dart`. Its default, `stable`, keeps the current behavior of installing the stable SDK that is current when the job runs; pin it (for example `sdk: 3.13.3`) together with `version` and the action commit SHA for repeatable runs. The published package no longer includes the `editors/` sources (the VS Code extension and the analysis server plugin, which ship separately).

- Analysis commands add a `public-libraries:` limitation when a package that can be published (its pubspec has no `publish_to: none`) has other top-level `lib/*.dart` libraries, such as `lib/testing.dart`, with public declarations that `lib/<package-name>.dart` does not export. Only the entry library's exports are retained as public API, so a declaration used only by consumers of such a library was reported as unreachable with no hint why. Libraries that the entry library re-exports, `lib/src/`, and applications are not counted. Public API retention and findings are unchanged.

- `deps` no longer reports a dependency whose pubspec ships Flutter `fonts` or `assets` as `unused-dependency`. Such packages are found by package name at run time (Flutter's `CupertinoIcons` reads the `cupertino_icons` font through `fontPackage`), so no source imports them; the template dependency `cupertino_icons` of every `flutter create` app was reported. They now count as tool-contract uses, like `executables` and builders. USAGE no longer claims that tool-contract evidence appears in an `evidence` field or a `tool-usage:` limitation; neither exists.

- Flutter plugin entry points are read from the `flutter.plugin` section of `pubspec.yaml` as YAML instead of with a line pattern. A quoted class name or a trailing comment (`dartPluginClass: 'FooWindows' # desktop`) no longer hides the class, so it and its `registerWith` stay retained. `pluginClass: none` and native `pluginClass` values (Kotlin, Swift, C++) without a Dart class of the same name no longer add the `a declared plugin entry point was not found in the graph` limitation; a missing `dartPluginClass`, or a missing web `pluginClass`, still does. A Dart class that has the same name as a native `pluginClass` is still retained, as before. The analysis cache identity is bumped.

- Generated files are recognized by one shared suffix list, which adds chopper (`.chopper.dart`), auto_route (`.gr.dart`), mockito (`.mocks.dart`), dart_mappable (`.mapper.dart`), and flutter_gen (`.gen.dart`) outputs to the existing `.g.dart`, `.freezed.dart`, and protobuf suffixes. The graph, `routes`, and `graph --format anon` each had their own copy, and only `routes` knew `.chopper.dart`. Declarations in these files are now `generatedCode` retention roots, their nodes are synthesized, `dup` skips them, and `anon` keeps these suffixes. Suffixes that hand-written files also use, such as injectable's `.config.dart`, are not added; keep those outputs with `retained_files`. `dead` findings can only disappear. The analysis cache identity is bumped.

- `dead` no longer reports these live declarations, each reproduced with the real analyzer:
  - instance fields that implement an inherited getter or setter (`@override final String message;` read through a supertype). Such fields are now override retention roots with `override` edges, as methods already were;
  - fields and top-level variables annotated on their declaration (`@pragma('vm:entry-point') static int counter`, `@visibleForTesting`, JS/FFI bindings). Annotations of the enclosing field or variable declaration are now read;
  - functions annotated with the two-argument VM form `@pragma('vm:entry-point', 'call')` (also `'get'`, `'set'`, `true`, or a constant expression). Only a literal `false` second argument means "not an entry point";
  - explicit setters (`set count(int v) {...}`) that are only assigned, and what their bodies use. An assignment now adds a `reference` edge to the setter declaration (`Counter.count=`) next to the existing edge to the property;
  - declarations used only through a typedef (`Model` in `typedef Models = List<Model>`). A use of a typedef now references the declarations of its aliased type; typedefs themselves are still not graph nodes.

  The new edges also appear in `graph`, `impact`, `query`, and `cycles`, so `cycles --strict` can report a cycle through a setter or typedef use. The analysis cache identity is bumped. The README now also documents behavior that is unchanged: doc comment references count as uses, unselected conditional configurations retain the libraries they import, and generated declarations retain the hand-written declarations they use.

- `dead` no longer reports declarations used only from a structurally retained declaration. The constants of a reached enum, the class of a reached member, and the subtypes of a reached sealed type were kept alive without following their own usage edges, so a constant passed only as an enum constant argument (`dev(_devUrl)` consumed through `Env.values.byName(...)`), and anything used only from such declarations, was reported as unreachable. Reachability now follows the usage edges of these declarations until nothing changes, and `dead --report-override-only` uses the same closure. `dead --explain` gives such a declaration the reason `reachable from a structurally retained declaration`, a `path` that starts at the retaining declaration, and that declaration as `witness`; `query` reports state `reachable` with the same `path` and adds `witness` (only in this case), so `path.first` is not mistaken for a root. Findings can only disappear, and explanations of declarations that were already reachable are unchanged.

## 0.17.0 - 2026-11-03

- `dead` no longer reports a class that is created only through a redirecting factory constructor that targets an unnamed constructor, such as `C` in `abstract class S { factory S() = C; }` when code calls `S()`. The redirect target had no usage edge, so the class (and, with no other reference, its file) was reported as unreachable; `--report-override-only` also listed such classes when they override a member. A redirecting constructor now adds a `call` edge from its class to the target class, the same edge that the `C()` in a factory body such as `factory S() => C();` already produced, so these findings disappear. Redirects to a named constructor (`= C.named`) already had this edge. Because constructors are modeled as their class, the edge starts at `S` itself: `C` stays reachable whenever `S` is reached at all, even when `S` is only used as a type and its factory is never called (factory bodies and `S()` calls already work this way). Every command sees the new edge, including `graph`, `impact`, `query`, and `cycles`. A redirect target is always a subtype of the redirecting class. `cycles` now reports `S` and `C` as a cycle at the default `symbol` level and at `--level type` whenever `C` already reaches `S` in the graph, as it already did for factory bodies. That is the case when some subtype path from `C` to `S` stays inside the graph (`extends`, `implements`, `with`, or mixin `on` clauses, directly or through other declarations in files dartograph analyzes, not in a dependency or a file excluded in `analysis_options.yaml`), and also when `C` refers to `S` elsewhere at class level, such as a type argument in its supertype clauses, a type-parameter bound, or an annotation. An existing `cycles --strict` gate can newly exit 1 on such a cycle (for example `C -> S -> C`; the reported path starts at whichever ID sorts first). Generated code built on unnamed redirecting factories can add such cycles for each generated class: freezed-style classes do, while built_value classes are already in a cycle with their generated builder and are unaffected. When `C` does not reach `S` in the graph (for example its only subtype path passes through a dependency class or an excluded file), no `symbol`-level cycle is added; at `--level type`, members fold into their class, so a reference from a member of `C` to `S` or one of its members (an override edge, or a member signature that mentions `S`) can still form one. `--level file` reports the same library cycle components as before, because the redirecting library already reaches the target's library through imports or exports. The representative path can take the new edge: that step can name `call` instead of `import`, `breakCandidate` can change with it, and a library that only re-exports the target can drop out of `path`. To gate on library cycles only, use `cycles --strict --level file`. The analysis cache identity is bumped.

- `rules` adds an `unassigned-layer-targets:` limitation that counts usage edges from a layer with rules to declarations or libraries outside every layer. Rules check only edges whose both ends are in a layer, so even an `allow` rule did not see a dependency on unassigned code, and nothing said so. Violations and exit codes are unchanged.

- Analysis commands add an `unanalyzed-directories:` limitation when `web/`, `tool/`, `hook/`, `benchmark/`, or `test_driver/` holds Dart files of the package, or with `--workspace` of a member (counted under its path, such as `pkgs/a/web/`). Hidden directories, nested packages with their own `pubspec.yaml`, and files under a link that leaves the package root (already reported by `symlink-escape`) are not counted. For example `unanalyzed-directories: Dart files under tool/ (2), web/ (1) are not analyzed; …`. Only `lib/`, `bin/`, `example/`, `integration_test/`, and `test/` are analyzed, so a `lib/` declaration used only from `web/main.dart` or a `tool/` script is reported as unreachable with no hint why. The analyzed scope and the findings are unchanged; the analysis cache identity is bumped.

- Added `cycles --level <file|type|symbol>`, the projection that `graph --level` uses. The default, `symbol`, is unchanged and still reports mutual recursion inside one file or one class as a cycle. `file` reports only cycles between libraries and `type` folds members into their top-level declaration, so a `cycles --strict --level file` gate no longer fails on ordinary recursion such as `isEven` ↔ `isOdd`. `--explain` takes an id at the chosen level (a library id for `file`). An unknown, missing, or repeated value exits 64.

- Added `dead --report-override-only`. `dead` keeps every overriding member as a retention root, so a class kept alive only by its overrides (an unused widget that overrides `build()`, a value type that overrides only `toString()`, and the abstract base they implement) is never reported. The new report treats an override as a root only once its enclosing type is reached some other way (an instance, a type reference, a reached subtype, or another root member), repeats until nothing changes, and lists the declarations that are alive only through the remaining override roots at info severity with exit 0. It accepts `--closed-app`, `--since`, `--kinds`, and every `dead` format, and rejects `--explain`, `--baseline`, and the other report modes with exit 64. A `@pragma('vm:entry-point')`, JS/FFI binding, or `@visibleForTesting` annotation on an `@override` member is now its retention reason even when `@override` comes first (it was recorded as `overrideContract`). The same declarations stay retention roots, so `dead` findings are unchanged, but `dead --explain` names the new reason, and a `@visibleForTesting` override can now add the `tests and visibleForTesting declarations are conservative retention roots` limitation. The analysis cache identity is bumped.

- Retain unselected conditional import/export libraries and their file dependencies with an explicit conditional-configuration reason, without inventing selected usage edges. Invalidate earlier caches.

- Metrics exclude test libraries and their couplings by default. Use
  `metrics --include-tests` to include test code, including complexity gates.

- Preserve analyzer-observed library source paths, including package URI barrels and part hosts, so prepared packages with import/export-only edits map to their library and importers. Invalidate older graph caches lacking that attribution.
- Add `impact --before <prepared-base-root> <current-root>` and MCP `beforeRoot`: compare actual Dart/configuration content, retain deleted/renamed historical callers, and report historical/current paths separately. Include input content hashes checked around indexing, `stale`/`incomplete` status, change reasons, and preparation-inclusive cost. Existing seed modes remain explicitly current-only.
- Include deleted paths in Git change collection. Project implementation edits through observed override contracts to base-typed callers, with explicit projection evidence. Preserve the numeric `truncated` row count and add depth-frontier metadata; label call-site coordinates as caller declarations. Static test candidates and empty output never predict failures or authorize skipping tests.
- Keep projected contracts from descending into unrelated sibling implementations. Text and Markdown label the projection as distinct from a call. Limit new installations to validated analyzer 14.3–14.5 and preserve the raw bytes of shared conformance fixtures on Windows.

- Invalidate cached analysis when package or workspace `build.yaml` is created, edited, deleted, or becomes malformed. Builder retention roots and parsing limitations now match fresh analysis; older cache entries are discarded.
- MCP tools honor `workspace: true`. On pub workspace roots, `impact_query`, `dependency_query`, `verify_run`, and `dartograph_explore` dropped `--workspace` and analyzed the root package alone, so member code was missing from findings, impact results, and symbol lookups (`notFound`). Results and exit codes now match the CLI with `--workspace`. Session caches are kept per package root and workspace mode, and the full-analysis fallback keeps the mode.
- MCP tools reject string values that start with `-` (`symbol`, `impactSymbol`, `since`, `baseline`, `config`, and `batch` or `kinds` entries) as invalid arguments, so a value such as `--record` can no longer make a read-only tool write `ledger.jsonl` into the package root. Ask for the binary `-` operator by its qualified name, such as `Vector.-`.
- MCP `baseline` and `config` paths must resolve to regular files inside the server working directory, like `packageRoot`. Missing files, paths outside it, directories, devices, and FIFOs are rejected with one argument error, so a response no longer reveals whether an outside file exists or what its first YAML key is, and a FIFO can no longer block the server. Relative paths still resolve against the server working directory.
- `--record` ledger inputs no longer keep inline values or swallow the package root: `--key=value` tokens (rejected with exit 64) record only the flag name, `--env=` and `--dart-define=` keep only `KEY`, and value-less switches such as `--no-verify`, `--strict`, and `--workspace` are recorded as `true`.
- Analysis inputs that resolve to devices, FIFOs, or sockets stop the run with exit 2 before they are opened, instead of exhausting memory or hanging. This covers symbolic links among the package's inputs (for example `dartograph.yaml`, `pubspec.yaml`, `build.yaml`, `analysis_options.yaml`, `.dart_tool/package_config.json`, or a `.dart` source linked to `/dev/zero`), every file the analyzer opens while resolving, including imports into hidden or `build` directories and absolute imports such as `import '/dev/zero';`, the sources that `schema` and `bridges` scan, and the `package_config.json` that `bridges` reads to verify a Flutter services import. Each of these inputs is read only up to 64 MiB, so a virtual file that reports length zero (such as `/proc/self/pagemap`) or a huge host file cannot exhaust memory either; cache keys and `--incremental` hashes read inputs under the same limit. Every analysis command, including `schema`, `bridges`, `routes`, and `impact`, reports these as `Analysis failed: an input is not a regular file (device, FIFO, or socket).` or `Analysis failed: an analysis input exceeds the 64 MiB read limit.` The analysis cache identity is bumped so results cached before these checks are discarded. Configuration files are checked to be regular files and read only up to their limit (1 MiB; `package_config.json` 16 MiB), and baseline files are read only if they are regular files of at most 64 MiB, so a device that reports length zero can no longer bypass the size cap.
- `--roots-from` stops reading as soon as its input passes 16 MiB and fails with the existing limit diagnostic (exit 64), instead of buffering an endless stdin or pipe first.
- A stale or malformed `.dart_tool/package_config.json` (a deleted path dependency, a moved pub cache, a truncated file) no longer fails `--incremental` runs, `runtime`, or MCP tools with exit 2. The missing dependency is skipped, and `--incremental` output matches the default run byte for byte.
- An unreadable directory inside a `build`, `.dart_tool`, or `.git` directory no longer fails analysis with exit 2; the generated-file scan now skips these excluded directories instead of listing the whole tree.
- `deps --workspace --incremental <dir>` keeps the workspace member manifests when the fact cache cannot be written. It used to audit member sources against the root `pubspec.yaml` alone and report false `undeclared-dependency` findings with exit 1.
- `schema` no longer stalls on a `build.yaml` that nests YAML aliases (an "alias bomb"): shared alias nodes are visited once, and `case_from_dart_to_sql` set inside an alias is still honored.
- `schema` reads `pubspec.yaml` and `build.yaml` through the 1 MiB configuration limit. A `build.yaml` that is not UTF-8 or is too large becomes the existing `build.yaml could not be parsed` limitation instead of failing with exit 2, and such a `pubspec.yaml` only empties the dependency gate (the import gate still applies).
- Repository-controlled globs (`dartograph.yaml` `include`, `exclude`, `retained_names`, and `retained_files`, the CODEOWNERS file of `dead --format codeowners`, and `layers.yaml` `match`) are matched in linear time instead of by a backtracking regular expression. A glob with many repeated wildcards, such as `**a**a**a**b`, can no longer stall analysis for minutes or hours, and paths that needed deep backtracking no longer end as false non-matches (missed retention roots, owners, or layers). Matching rules are otherwise unchanged.
- `deps` and `dup` accept the documented `--format github-actions` instead of rejecting it with exit 64 (only `dead` accepted it), so CI steps and MCP `verify_run` calls that ask these commands for GitHub Actions annotations now run. The undocumented `githubActions` spelling keeps working for `dead`, `deps`, and `dup`.
- `dead --format codeowners` reads the CODEOWNERS file before analyzing the package. A missing or unreadable file fails at once with `Analysis failed: unable to read the CODEOWNERS file: <path>.` and an invalid one with `Analysis failed: invalid CODEOWNERS file: <detail>`, instead of `unable to index the package` after a full analysis. The exit code stays 2.
- `query --batch` reports a missing or unreadable batch file as `Batch file could not be read: <path>` instead of the malformed-content message. The exit code stays 64.
- `query --batch`, `impact --changed`, and `routes --wrappers` read their input file only if it is a regular file, and only up to the existing 1 MiB limit. They used to check the length and then read the whole file, so a path that resolves to a device read without limit (`/dev/zero`) and a FIFO with no writer blocked the run. Such a path now fails with exit 64 and a message that names the cause, such as `Batch file must be a regular file (not a device, FIFO, or socket): <path>`.
- `rules --config` diagnostics escape control characters in the configuration path and in YAML keys or layer names (`\n`, `\x1b`, …), so a crafted `layers.yaml` can no longer forge extra diagnostic lines, workflow commands, or ANSI sequences. Diagnostics for ordinary input are byte-for-byte unchanged.
- Markdown reports (`dead`, `deps`, `dup`, `impact`, `runtime`) no longer let repository-controlled strings render as Markdown. Identifiers and paths are always code spans whose delimiter is longer than any backtick run inside (`impact` and `runtime` used single backticks). Limitations and `runtime` details, evidence, and reasons escape backslashes, backticks, `<`, `&`, `|`, and the `(` of `](`, and insert a zero-width space after `@` (`@&#8203;`), so a crafted `dartograph.yaml` key, `build.yaml` value, or source literal can no longer add disguised links (link text that hides the destination), images, HTML, or `@`-mentions to a report posted as a PR comment. Bare URLs in these strings (`https://…`, `www.…`) are left as they are, so GitHub still turns them into links whose text is the address itself; escaping them would also change URLs that `runtime` reports from ordinary code, such as `Uri.parse("https://…")`. The `runtime --execute` stderr block uses a fence longer than any backtick run in the output and escapes control characters other than newline and tab. Other output is byte-for-byte unchanged, except that `runtime` writes its `<computed>` placeholder as `\<computed>`: it used to be parsed as an HTML tag and disappeared when rendered.
- `graph --format anon` keeps only a trailing `.dart` or generated-file extension (`.g.dart`, `.freezed.dart`, `.pb.dart`, `.pbenum.dart`, `.pbgrpc.dart`, `.pbjson.dart`, `.pbserver.dart`) and replaces every other dot-separated part of file and directory names. Previously everything after the first dot was kept, so a directory named `com.acme.internal` still showed `.acme.internal` (for example `s1.acme.internal`). A graph whose names have no dots besides a kept extension (such as `cart.dart` or `cart.g.dart`) is exported exactly as before; in other graphs each replaced part takes its own token, so later token numbers can change.
- The composite action pauses workflow command processing (`::stop-commands::` with a random token) while it echoes a failed report (exit 2 or 64) to the job log, so `::error` or `::add-mask` lines in the report stay plain text. If no token can be generated, the report is not echoed and the exit code is still propagated.
- `setup --uninstall` removes only dartograph's command from a Claude Code `PostToolUse` group; commands you added to the same matcher group (for example `dart format .`) are kept. Previously the whole group was deleted. A group that held only the dartograph hook is still removed, along with an emptied `PostToolUse` or `hooks` key.
- The VS Code extension's "Check Impact of Current File" command now works: it passes the changed list to `impact --changed` as a file and reads each impacted symbol's `risk`.
- Git queries no longer run commands configured by the analyzed repository. `--since`, `affected` (and MCP `since`), the clean-HEAD revision of `impact --format language-traversal`, and the `--record` ledger commit used to let a repository's `.git/config`, attributes, or submodules run filter drivers (`clean`, `smudge`, `process`), `core.fsmonitor`, and the `post-index-change` hook, and in a partial clone the transport commands of a promisor remote (such as `core.sshCommand` or `remote.<name>.uploadpack`) whenever git fetched a missing object. Every git call now disables configured filter drivers and `core.fsmonitor`, keeps git from rewriting the index, turns off external diff and textconv, does not start git inside submodules, and does not let git fetch missing objects from a promisor remote. As a result, `--since` and `affected` also count a file whose timestamps changed without a content change, and a file that a filter normalizes (for example a Git LFS pointer) when its stat information is stale; in a checkout you trust, run `git status` first. For the same reason `language-traversal` omits the revision instead of claiming a clean HEAD when such a filtered file has stale stat information, and it also omits the revision when the package root has git submodules, adding a `revision-unverified:` limitation. In a partial clone, `--since` and `affected` exit 2 with a diagnostic when the history they compare is not present locally, instead of fetching it; changed files are listed without rename detection, which would read old contents that a blobless clone lacks, and the list is the same. A filter driver whose name contains `=` or is not valid UTF-8 cannot be disabled, and git older than 2.45 cannot be told not to fetch from a promisor remote, so in those cases git is not run at all: `--since` and `affected` exit 2 with a diagnostic naming that cause, `language-traversal` omits the revision with a `revision-unverified:` limitation, and the `--record` ledger entry has no commit.
- `schema` no longer reports these SQL names as relation uses: CTE names used in the statement that defines them (`WITH recent AS (…) SELECT * FROM recent`), names read by `FROM` inside function arguments such as `EXTRACT(YEAR FROM created_at)` and `TRIM(BOTH ' ' FROM name)`, and the operand of `IS [NOT] DISTINCT FROM`. They used to appear as `relation-use` facts, so isthmus reported `relation-use-without-decl` errors against a complete catalog, and a placeholder in those positions (`EXTRACT(EPOCH FROM ?)`, `IS DISTINCT FROM @kind`) also produced a dynamic fact counted in `dynamic-relation-names`. The rules follow the other persistence producers and agree with them on the 14 shared cases. Two cases now miss a real relation: because the CTE rule is scoped to the statement, a real table that has the same name as a CTE in that statement is not reported either, and a data-changing statement in parentheses after a name that is not a clause keyword, such as `COPY (DELETE FROM t RETURNING *)` or `DO INSTEAD (DELETE FROM u)`, is read like function arguments, so `t` and `u` are no longer reported.
- Added `--incremental-user-cache` to every command that accepts `--incremental <dir>`. It keeps the per-file fact cache in dartograph's per-user cache directory, outside the analyzed project (`<OS user cache>/dartograph/<project-root-hash>/incremental`, or `incremental-workspace` with `--workspace`), and `compare` keeps one per checkout. When no per-user cache directory is available (`HOME`, or `XDG_CACHE_HOME` on Linux and `LOCALAPPDATA` on Windows, is unset or not absolute), the run analyzes without the cache and reports an `incremental-cache-write-failed:` limitation. Combining it with `--incremental <dir>` or repeating it exits 64. The Claude Code hook written by `setup --install`, the VS Code extension's default `dartograph.args`, and the analysis server plugin now use it instead of `--incremental .dartograph/cache`, so a repository can no longer plant cache entries that these integrations trust, such as forged facts or a `facts.json` linked to a FIFO. Run `dartograph setup --install --force` to replace an installed hook. An explicit `--incremental <dir>` inside the project still works and is meant for trusted repositories only.
- `--incremental <dir>` no longer opens a `facts.json` that is a symbolic link (including one to a device or FIFO), a FIFO, or a socket, or that is larger than 1 GiB. It resolves every file again and records an `incremental-cache-not-read:` limitation, and that run's cache write replaces the link with a regular file without touching its target. It used to follow the link and read without a limit, so a link to a FIFO hung the run and a link to `/dev/zero` read until memory ran out.
- The example workflow `.github/workflows/impact-precheck.yml` keeps the incremental fact cache and the ledger under `${{ runner.temp }}` instead of the workspace, restores the cache for every event, and uploads the ledger as a separate `impact-ledger` artifact. Its SARIF and gate steps now reuse the cached facts instead of running a cold full analysis (about 5.7 s to 1.0 s each on a 447-file package).
- Directory symbolic links are now read once per directory. A shared-link tree (each level linking twice to the next) used to multiply the analyzed paths exponentially: about a dozen real files at depth 11 became 16,356 findings and seconds of extra analysis, and depth 16 did not finish. A real directory chain with a link to each depth multiplied them quadratically. Now, when several link paths resolve to the same directory, only the first in name order is analyzed; a directory's real location and one link to it are both analyzed, and link cycles are not entered. The analysis commands, `runtime`, `routes`, `bridges`, and `schema` count the skipped paths in a `symlink-duplicate-directories:` limitation. Directories are read in name order, so the kept path no longer depends on the file system's listing order; as a result `bridges` and `schema` no longer scan the first level of a link cycle (such as `shared/self/…`), and among links to the same directory they scan the first in name order. Output for trees without such links is unchanged. Adding or removing a duplicate link now invalidates the analysis cache. The analysis cache identity is bumped so stale results are discarded.
- `impact --limit <n>` (and `limit` in the MCP `impact_query` tool) now also limits `coverage.missedWithoutPrecheck` to the first n impacted symbols, the same ones reported in `impacted`, and adds an `impact-coverage-truncated:` limitation with the omitted count when it cuts the list. Counts (`coverage.transitivelyImpacted`), risk, and `truncated` still describe the whole impact set, and the text and Markdown coverage sentences still count every impacted symbol; call sites and related tests are not limited. Previously the list carried every impacted symbol ID, so a limited JSON or SARIF report still grew with the whole impact set (for `--limit 20` on a change with 10,306 impacted symbols, 931 KB of JSON instead of 28 KB). Output without `--limit` is unchanged.
- The VS Code extension takes `dartograph.executable` only from user or remote settings and refuses relative paths, so a checked-out workspace can no longer point it at a script in the repository (which would then run, for example, on save). The setting is now machine-scoped, so VS Code ignores it in a workspace `.vscode/settings.json` even in a trusted workspace, and a relative path such as `./tools/dartograph`, which resolved inside the package folder, is not run. The extension looks a command name up only in the absolute directories on `PATH` and runs the path it finds: on Windows Node would otherwise run a `dartograph.exe` or `dartograph.com` from the package folder first, and on other systems an empty or relative `PATH` entry (such as a trailing `:` or `.`) would resolve inside the package folder. On Linux and macOS the CLI also gets a `PATH` that keeps only those absolute directories, in order (`/usr/bin:/bin` if none is left), because the CLI runs in the package folder and the programs it needs are looked up by name in the same way: the script that `dart pub global activate` installs starts with `#!/usr/bin/env sh` and runs `dart`, and the CLI runs `git` for `--since` and `--record`. Keep the directories these programs need on `PATH` as absolute paths. On Windows the environment is passed unchanged, and Windows can look in the package folder before `PATH` when the CLI starts a program by name, so there only the CLI itself is guaranteed not to come from the package folder. The extension now declares limited support for untrusted workspaces: in Restricted Mode it runs and takes `dartograph.executable`, `dartograph.args`, and `dartograph.runOnSave` only from user settings.
- The composite action now prints a notice when both `version` and `source-path` are empty and it installs the latest dartograph release from pub.dev. The notice names the installed version when pub reports a plain release version, and recommends pinning `version` together with the action commit SHA, because pinning the action alone does not pin the CLI it installs. The README and USAGE show a pinned example. Installation is unchanged: an empty `version` still installs the latest release, and a pinned `version` or a `source-path` prints no notice.
- The analysis server plugin re-runs `dead` and `dup` only when the package changed on disk, refreshes at most two packages at a time with both commands together, and waits ten times the last run time between checks (30 seconds to 30 minutes); it used to re-run both commands for every package every 30 seconds while files were analyzed.
- Compatibility: in the library API, the `limitations` list in the documents returned by `SymbolQuerySession.query` is now one unmodifiable list shared by every document of the session, so changing it throws `UnsupportedError`; copy it before changing it. Its contents and order are unchanged.
- `--incremental <dir>` now also writes `<dir>/tokens.json`, the token facts that only `dup` reads. Other commands rewrite it only when they resolved every file, and `dup` re-resolves just the files whose token entries are missing or stale. `tokens.json` goes through the same checks as `facts.json`: a symbolic link, FIFO, socket, or file over 1 GiB is not opened, and `dup` resolves every file again and reports `incremental-cache-not-read: the dup token cache file …`.
- Performance: public API retention roots are built from one member index per analysis instead of one per library, which speeds up large packages and most of all warm `--incremental` runs; `runtime` visits each resolved unit as soon as it is resolved instead of holding every AST until the scan ends; unanchored globs such as `*.g.dart` no longer cost time quadratic in the path length, and CODEOWNERS grouping, include/exclude filtering, and `retained_files` evaluate each source path once; configured retention roots iterate the cached node view instead of building a full graph snapshot; `impact --format language-traversal` no longer expands each reached declaration's full root set before applying its 64-roots-per-declaration and 100,000-row limits; `graph --format json` and `anon` write the document in pieces instead of building one string, and `anon` maps each identifier once; `graphRevision` is hashed incrementally; `affected` and `impact --since` build the graph snapshot once; `impact` builds shortest usage paths only for the reported symbols and related tests instead of copying one for every impacted symbol, so a `--limit` run's extra memory follows the size of the impact set rather than its size times its depth (about 30 MiB instead of 54–175 MiB on a synthetic 100,000-symbol graph 35–280 levels deep); `query --batch` and the MCP `dependency_query` and `dartograph_explore` batches sort the limitation list once per session instead of once per result, and unreachable results share one list of the checked retention roots instead of copying every root for each result (on synthetic graphs with 1,000 symbols, the query step takes 63 ms instead of 1.3 s with 3,003 limitations, and 12 ms instead of 1.3 s with 50,000 retention roots); and commands other than `dup` no longer read `dup`'s token facts from the caches: `--incremental <dir>` keeps them in a separate `<dir>/tokens.json` and the analysis cache keeps them in a separate entry, so a warm `dead` decodes 30–38% less cache data and its peak memory drops by about 10–26% (447 to 1,604 files); the cache format versions are bumped, so the first run after upgrading analyzes again. Output is unchanged.

## 0.16.2

Not published. This version was prepared but never released to pub.dev; its changes first shipped in 0.17.0.

- Reject oversized MCP input lines as a whole, even when their prefix is valid JSON. Invalid UTF-8 is rejected without changing request data; the next line remains usable. Framing buffers are bounded before copying large chunks and isolated per subscription.
- Revalidate analyzer 14.5.0 and add it to the verified compatibility set without changing the dependency range.

## 0.16.1

- Stop reporting table-valued SQL functions as table relations; preserve unresolved evidence and subsequent real tables.

## 0.16.0

- Compatibility: the new `routes --role client`, `impact --format language-traversal` and `schema` outputs need isthmus at commit `76b6141` or later; the published isthmus-cli 0.9.0 does not accept them. The vendored isthmus conformance vectors are locked at `76b6141`. Existing commands and their default output are unchanged, except that object-pattern reads can remove previous `dead` findings and add `impact` results (see below).
- New `routes --role client [--wrappers <file>] [--include-tests] [--service <name>] [--project <shared-root>] <package-root>` command emits isthmus http `route-call` facts (bridge-facts v1, `target: "http"`, `roles: ["client"]`) for package:http, dio, retrofit.dart, chopper and declared `http-wrappers` v1 dart wrappers. Base-URL joins follow each library's source (dio string concatenation, retrofit.dart's two-step base resolution plus dio join, chopper's generated join plus client slash join), verified against requests the real libraries sent to a local mock server. `symbol.usr` is the enclosing declaration's dartograph id. The shared isthmus conformance vectors (http-template, url-compose, http-limitation-scope) are vendored with a lock file and pass 101/101 producer cases.
- New `impact --format language-traversal` emits an isthmus `language-traversal` v1 document for `trace`: a single multi-root pass with per-declaration root lists, shortest-path witnesses, `direct`/`candidate` evidence, `revision` (explicit or clean git HEAD) and `graphRevision`. Unknown roots are listed with `root-not-found` and exit 64. The default `impact` output is unchanged.
- New `schema --format json [--project <shared-root>] <package-root>` command emits isthmus persistence `relation-use` facts (bridge-facts v1, `target: "persistence"`) for sqflite, sqlite3, postgres, drift (tables, custom queries, `.drift` files) and floor, plus uppercase SQL string literals, so isthmus can join Dart code with a schemagraph SQL catalog. The SQL reader is a port of the shared kartograph/cartograph extractor. Non-literal SQL is kept as dynamic facts; non-SQL stores and unsupported SQL packages are reported as limitations. Existing commands are unchanged.
- `schema` facts from Dart sources now carry `symbol.usr`, the enclosing declaration's dartograph id (the same helper and id space as `routes --role client` and `impact`), so isthmus `trace` can connect handler/client reach to relation uses. Only files that produced facts are resolved. Facts without an identity (`.drift` files, files outside the analyzed source directories) are counted by the `missing-relation-usrs` limitation.
- Fields and getters read only through Dart object patterns (`if (x case Foo(:final bar))`, `switch` cases such as `Foo(bar: > 0)`, destructuring `var Foo(:bar) = x`, including extension getters) now record a read edge. Previously they were reported by `dead` and missed by `impact`. Record pattern fields are not graph declarations and are unchanged. The analysis cache identity is bumped so stale results are discarded.
- Document that constructors (default, named, and factory) are modeled as their enclosing class: constructor IDs are not graph nodes, unused constructors are not reported by `dead`, and `impact` is class-granular for constructor changes. Analysis behavior is unchanged.

## 0.15.2

- Invoking a callable object (`validator('x')`, `holder.validator('y')`) now records a call edge to its implicit `call` method, and an implicit `call` tear-off records a reference edge. Previously such `call` methods were reported as dead and missed by `impact`. The analysis cache identity is bumped so stale results are discarded.

## 0.15.1

- Adopt the selected Scout bird mascot in both READMEs and the VS Code extension icon.
- Include the recorded CLI demo and expanded tool-adoption results in the package documentation, preserving the experiment's grading limitations.
- Document the completed `coden.kr` verified publisher setup and clarify extraction timestamps versus optional source modification times in the graph exchange guide.
- Analysis behavior and CLI arguments are unchanged.

## 0.15.0

- `setup --target claude|cursor|codex|opencode` and `setup --uninstall` configure or remove agent integrations while preserving unrelated settings. Claude setup also maintains the repository routing block for tool discovery.
- `query --with-source [--source-context N]` includes declaration source lines. `cycles`, `rules`, `metrics`, `affected`, and `compare` support text/JSON/SARIF report formats; query remains JSON-only.
- `impact --format test-list` emits test paths for selected test execution. The repository includes a composite GitHub Action and SARIF setup guidance.
- Publish the bridge-facts exchange guide and align its RN global-event and external-retention contracts with the sister tools. This does not add RN source extraction to dartograph.
- Add an agent benchmark harness and record tool-adoption experiments; observed adoption is specific to the recorded models/tasks and is not a general coding-performance claim.

- Opt-in `--workspace` aggregates a pub workspace: when the root
  `pubspec.yaml` declares `workspace:` members, index-consuming commands
  (`graph`, `query`, `dead`, `deps`, `dup`, `cycles`, `rules`, `metrics`,
  `impact`, `baseline`, `runtime`) analyze the root and every member
  package together, with member `lib/`/`test/`/`bin/`/`example/` sources,
  barrels, plugins, and `build.yaml` entry points retained per package.
  `deps --workspace` audits each package against its own pubspec and
  attributes findings with a `manifest` field (text/Markdown columns,
  GitHub Actions `file=`, and SARIF artifact URIs point at the owning
  pubspec). Member `dartograph.yaml` files are ignored and reported;
  unreadable or symlinked member paths are skipped and reported, and
  the flag fails the analysis (exit 2) when the root pubspec declares
  no `workspace:` members or every declared member is skipped.
  Aggregate results use separate cache keys from single-package scans.
  MCP tools accept a matching `workspace` boolean.
- New read-only MCP tool `dartograph_explore` is a single entry point:
  pass `packageRoot` plus exactly one question shape and it routes
  internally — `symbol`/`batch` to `dependency_query` (with `withSource`
  defaulting on and `sourceContext` 3), `impactSymbol`/`since`/`changed`
  to `impact_query`, `command` to `verify_run`, and `command: "runtime"`
  to `runtime_query`. The first response line names the routed path,
  arguments that do not apply to the routed shape are rejected instead of
  silently ignored, and a call with no shape returns a routing menu.
  Setting the server environment variable `DARTOGRAPH_MCP_LEGACY_TOOLS`
  to `0` or `false` makes `tools/list` advertise only `dartograph_explore`;
  the narrower tools stay callable.

## 0.14.0

- The MCP server keeps a per-session incremental cache in a
  `dartograph-mcp-cache.*` temporary directory with one subdirectory per
  `packageRoot`, so repeated queries in one session reuse file-level fact
  caches. Cache creation or write failures fall back to equivalent full
  analysis with a path-free diagnostic on stderr, and the cache directory
  is removed when the session ends (#117).
- New read-only MCP tool `runtime_query` runs `runtime --no-verify
  --format json` detection with a fixed argument list: it accepts only
  `packageRoot` and an optional `limit`, and rejects execution,
  environment injection, recording, and filter arguments (#117).
- `runtime --kinds <csv>` narrows the reported fact categories
  (`env,dynamicLoad,config,asset,external`) and `runtime --statuses
  <csv>` narrows the verdict sections
  (`present,defaulted,missing,unverified`). Filters narrow reported lists
  only — risk, limitations, and exit-code semantics still describe the
  full analysis, and `--limit` applies to the filtered lists.
  `--statuses` does not combine with `--no-verify`; unknown, empty, or
  duplicated values are usage errors (#117).
- Runtime reports carry `unverifiedReasonCounts`, a deterministic tally
  of unverified facts grouped by their reason prefix (`unspecified` for
  reasons without one), serialized in JSON, text, markdown, and SARIF
  outputs (#117).

## 0.13.0

- `runtime --execute` under `dart install`/`dart compile exe` builds resolves
  the Dart SDK through the executable name, `DART_SDK`, then `PATH`, and
  reports a reason instead of re-running itself. `DynamicLibrary.open` bare
  library names stay unverifiable rather than failing a file check, and
  `external` network detection reports only http(s) literals at `Uri.parse`
  or known network-API argument positions (#108).
- `dup` findings now sort by a total order — same-length three-way
  duplicates compare the second instance too — and `dead`'s
  `redundantPublic` no longer flags declarations retained structurally
  (sealed subtypes, containers of reachable members): they are unobserved,
  not internal-only (#110).
- Symlinks whose targets escape the package root are still analyzed like
  the analyzer does, but are now surfaced as `symlink-escape:` limitations
  across analysis, `bridges`, and `runtime` outputs (#111).
- MCP stdio framing bounds each JSON-RPC line to 1 MiB (oversized messages
  answer `Invalid JSON` and the connection stays usable), and every tool's
  `packageRoot` must resolve to an existing directory inside the server
  working directory — outside, `..`, or symlink escapes are rejected as
  argument errors. The generated Claude Code hook parses tool input with
  python3/jq and a fail-closed sed fallback (#112).
- Report escaping is centralized in `ReportEscapes` across all reporters;
  `bridges` verifies `package:flutter/services.dart` provenance against
  `.dart_tool/package_config.json` and records
  `flutter-services-provenance-unverified` when it cannot; `--execute`
  timeouts record `execute-process-scope` since only the direct child
  process is killed (#114).
- Performance: duplicate detection uses a rolling window hash, sealed
  subtype propagation uses a precomputed inheritance index, `--since` and
  impact matching resolve canonical paths in parallel, hosted/git
  dependencies under the pub cache no longer hash their whole `lib/` into
  the cache fingerprint (path dependencies still do), and `history` streams
  the result ledger (#113).

## 0.12.0

- Added `dartograph dup`, token-shingle duplicate-block detection with
  `--min-tokens` and all report formats. Findings are review candidates, not
  merge advice.
- `metrics` now reports per-function cyclomatic complexity and a hot-spots
  ranking, gated by `thresholds.complexity` under `--strict`.
- `dead`/`deps`/`dup` accept `--kinds` for finding-type filtering.
- `dartograph.yaml` grew `include`/`exclude` path globs, `retained_names`/
  `retained_files` retention roots, and `thresholds`.
- CODEOWNERS matching now supports the full syntax (`!` negation, character
  classes, `\` escapes).
- Added `dartograph setup`, which installs Claude Code PostToolUse hooks and
  merges MCP server config without overwriting existing keys.
- The MCP `verify_run` tool covers `dup`/`--kinds`, and a
  `duplication-review` prompt joins the prompt set.
- VS Code extension `ictechgy.dartograph` is published on the Marketplace —
  CLI JSON reports become Problems diagnostics, with `runOnSave` and an
  impact check for the current file.
- `editors/analysis_plugin/` ships `dartograph_analysis_plugin` (pub.dev),
  an analysis-server plugin that surfaces `dead`/`dup` findings as
  `dartograph_dead_code`/`dartograph_duplicate_block` diagnostics in IDEs and
  `dart analyze`, with a `// dartograph:ignore` quick fix.
- Added `bridges --events`, an opt-in producer path that emits EventChannel
  `receiveBroadcastStream` listens as bridge-facts version 2 with
  `transport: event-channel` and `kind: stream-listen`. Only calls whose
  receiver is proven to be an `EventChannel` construction produce facts —
  arbitrary `.listen()` calls and unproven receivers are counted as
  `unresolved-stream-listens`, and dynamic channel names keep their literal
  `channelPrefix` under `dynamic-event-channel-names`. `--messages` and
  `--events` are separate transport documents and do not combine; the default
  `bridges` output keeps version 1 MethodChannel facts unchanged.

## 0.11.0

- Added `dartograph deps`, a pubspec hygiene audit that contrasts declared
  `dependencies`/`dev_dependencies`/`dependency_overrides` against the observed
  `package:` imports and exports. It reports four finding kinds —
  `unused-dependency`, `unused-dev-dependency`, `dev-dependency-in-lib`, and
  `undeclared-dependency` — in five formats (text, json, markdown,
  github-actions, sarif) and exits 1 when findings exist. Tool-contract
  dependencies (`executables`, `build.yaml` builders, `analysis_options`
  includes/plugins) count as used with package_config-backed evidence, while
  runtime/generated/asset references stay explicit limitations. Findings are a
  review list, never a deletion instruction.
- Added `dead --closed-app` and `baseline --write --closed-app`. The flag drops
  the public-API retention root for standalone apps (Flutter apps, CLI
  executables), so declarations unreachable from `main` are reported even when
  `lib/<package>.dart` exports them. Reports carry a `closed-app-analysis`
  limitation; combining it with `--report-redundant-public` is a usage error
  (64). Never run it on a published library.
- The MCP server now answers `resources/list`·`resources/read` and
  `prompts/list`·`prompts/get` alongside `tools/*`, declaring them in
  `initialize` capabilities. Three static resources (`dartograph://usage`,
  `dartograph://skill`, `dartograph://config` — same bodies as the CLI help,
  generated skill, and config template) and three prompts
  (`impact-precheck`, `dead-code-review`, `dependency-audit`) are exposed;
  unknown resource URIs answer `-32002`. `verify_run` accepts the `deps`
  command and a `closedApp` flag, which is rejected on non-`dead` commands so a
  silently ignored flag is never accepted.
- `dead` now rescues sealed hierarchies: a reachable sealed declaration keeps
  its direct and transitive subtypes alive the way enum constants are, read
  from the new `GraphNode.isSealed` marker.
- The index additionally collects package-manifest facts (declared
  dependencies, dev dependencies, dependency overrides, and `package:`
  directive imports per package), preserves the factory functions that
  `build.yaml` builders require as `buildRunner` roots, and preserves
  `@JS`/`@staticInterop`/FFI annotation targets as `externalBinding` roots. The
  fact-cache schema moved to v4 and the index identity to v7.
- Fixed a regression caused by analyzer 14's AST shape: `ClassBody` nodes now
  sit between members and declarations, which stopped ancestor traversal and
  lost existing retention evidence — the walk now skips non-`Declaration`
  nodes until it reaches the `CompilationUnit`.
- Fixed the index to recognize `include:` lists, `@anonymous` directives, and
  unresolved `build.yaml` imports; project-scheme dead files are now reported
  with unmangled sources.
- CLI rejects duplicate valued options on `dead` (`--explain`, `--format`,
  `--baseline`, `--since`, `--codeowners`) instead of silently applying
  last-win, and classifies unreadable `--changed` input as a usage error
  instead of an analysis failure.
- Reporters now escape C1 and bidi controls and fence markdown code spans
  safely; the escaping policy is shared through `report_escapes.dart`.
- MCP silences notification-shaped request messages and honors `closedApp`
  values given as strings.

## 0.10.0

- Added `--incremental <dir>` to the eleven indexing commands (`graph`, `dead`,
  `query`, `compare`, `affected`, `impact`, `baseline`, `cycles`, `rules`,
  `metrics`, and `dead --explain`). A per-file fact cache keyed by the file's
  content hash and its resolution inputs lets a run re-resolve only the changed
  files and the libraries that transitively import or export them; every other
  file reuses its cached facts. Artifacts are byte-identical to full analysis
  (`tool/benchmark_index.dart` compares seven sha256 hashes in three conditions).
  The cache is an optimization, not a contract: a missing, corrupt, schema-
  mismatched, or unwritable cache falls back to full analysis and only the write
  failure is reported as a limitation. Point each project at its own directory.
  Measured on a synthetic 600-file package: warm (no change) 7.5x, leaf (leaf
  file changed) 1.9x, imported (widely imported file changed) about 1.0x — a hub
  edit's reverse closure is nearly the whole graph, so it is reported honestly
  rather than as a win

- Added a verification ledger. `--record <dir>` on an analysis command appends
  one JSON line per run to `<dir>/ledger.jsonl` with the tool version, UTC time,
  command, exit code, observed Git `HEAD` (null when it cannot be computed), the
  input flags, and the identifiers of the reported problems. The file is
  append-only: existing lines are never rewritten. `--env` and `--dart-define`
  values may be secret, so only their keys are recorded. A write interrupted
  mid-line is skipped on read and reported as a `ledger-skipped-lines`
  limitation, and the next append closes the truncated line before writing a
  fresh one. `dartograph history --ledger <dir> [--commit <sha>]
  [--format text|json]` reads it back. If the ledger cannot be written, the
  analysis result and exit code are unchanged and only a diagnostic goes to
  stderr

- Added `dead --format markdown`, a table report with the same control-character
  policy as the other formats, including per-finding and global limitations

- Added `dead --format codeowners --codeowners <file>`, which groups findings by
  the owners of their source paths. It implements a documented subset of the
  CODEOWNERS format: the last matching rule wins, `*`, `**`, and `?` are
  supported, a pattern containing `/` is anchored to the project root, a trailing
  `/` makes a directory rule, and a rule with no owners clears ownership instead
  of falling back. Paths that match no rule are grouped under `(unowned)`

- Documented the CI side: an `impact-precheck` workflow example now runs on pull
  requests, posts the `impact --format markdown` report as a PR comment (updated
  in place), caches the incremental facts, records the ledger, uploads SARIF, and
  gates on high risk. The MCP documentation gained the `tools/list` input
  schemas, a JSON-RPC error-code table, and reproducible request/response
  examples

## 0.9.0

- Added the `dartograph impact` command for pre-change impact analysis. Exactly
  one seed is required: `--since <git-ref>` (Git changed files, with the same
  full-history requirement and bidirectional symlink matching as `affected`),
  `--changed <changes.json>` (1–1000 project-relative paths, 1 MiB), or
  `--symbol <symbol-id>`. The report names the changed libraries and symbols,
  every symbol that transitively uses them (`call`, `reference`, `inheritance`,
  `implements`, `mixin`, `override`, `import`, `export`) with a shortest usage
  path and depth, the call sites into changed declarations (file, line, column),
  the test libraries that depend on the changed set, and a risk score (0–100,
  `low`/`medium`/`high`) with named factors (`inbound-references`,
  `impact-depth`, `impact-breadth`, `public-api-surface`, `test-coverage`,
  `cycle-participation`). A `coverage` block states what a precheck keeps from
  being missed: the directly changed symbol count, the transitively impacted
  count, related tests, and `missedWithoutPrecheck`, the symbols that stay
  invisible when only the changed files are inspected. Formats are `text`,
  `json`, `markdown`, `github-actions`, and `sarif`; `--depth` bounds the
  transitive walk while `--limit` bounds only what is reported (counts, risk,
  and exit code are unaffected, and each truncated list says so), and
  `--fail-on <none|low|medium|high>` exits 1 when the overall risk reaches the
  threshold (default `none` always exits 0). A `--symbol` seed absent from the
  graph is answered with `known: false` and exit 64, and the report never claims
  that an unlisted declaration is unaffected

- Added the `dartograph mcp` command, a Model Context Protocol server over
  stdio (JSON-RPC 2.0, protocol version `2024-11-05`; `initialize`, `ping`,
  `tools/list`, `tools/call`, and `notifications/*` are handled, with `-32601`
  for unknown methods, `-32700` for malformed JSON, and `-32602` for invalid
  parameters while the server keeps running). Three tools are exposed:
  `impact_query` (the `impact --format json` document; `since`/`changed`/
  `symbol`, exactly one), `dependency_query` (`query`/`query --batch`; `symbol`/
  `batch`, exactly one), and `verify_run` (`dead`/`cycles`/`rules`/`metrics` with
  the raw output and exit code, `isError: true` for analysis failures and usage
  errors). Every tool reuses the same `runDartograph` execution path as the CLI,
  so tool result schemas and exit codes cannot drift from `dartograph` itself.
  stdout carries only JSON-RPC and diagnostics go to stderr; the tools are
  read-only, and the temporary files written for `changed`/`batch` arrays are
  removed when the call returns

- Added the `dartograph runtime` command, which finds inputs the static import
  graph cannot see and verifies them against an environment. Detected facts fall
  into five categories: `env` (environment variables and `--dart-define`),
  `dynamicLoad` (`Isolate.spawnUri`, `Process.run`/`start`,
  `DynamicLibrary.open`, `dart:mirrors`, `Function.apply`), `config`
  (configuration files and paths), `asset` (`pubspec.yaml` `flutter.assets`
  declarations and `rootBundle`/`Image.asset`/`AssetImage`), and `external`
  (http(s) destinations). Each fact is judged `present`, `defaulted`, or
  `missing` in the given environment, or left `unverified` with a reason when it
  cannot be decided statically or probed; unmet, undecided, and external counts
  sum into a risk score (0–100, `low`/`medium`/`high`). Verification is on by
  default, and `--verify` states it explicitly while `--no-verify` only detects
  without judging (no risk score). `--env KEY=VALUE` and
  `--dart-define KEY=VALUE` repeat (last value wins) and never print their
  values; providing either channel makes verification hermetic — the process
  environment is ignored and reported as an `environment-source` limitation —
  and the two channels do not satisfy each other. `--execute <dart-entrypoint>`
  runs `dart run <entrypoint>` from the package root with the Dart SDK on
  `PATH`, applies `--env` values over the inherited environment, and records the
  exit code and a stderr summary as execution evidence; a failed run adds an
  `execution-failed` risk factor rather than replacing the report. `--format` is
  `text`, `json`, `markdown`, `github-actions`, or `sarif`, `--limit` bounds
  reported items only, and `--fail-on <none|low|medium|high>` exits 1 at the
  threshold

- Fixed `runtime --execute` in native executables to launch the Dart SDK on PATH
  instead of recursively launching dartograph. Installation contracts now check
  that the entrypoint actually produces an execution witness.
- Apply the runtime execution deadline to output collection as well as process
  exit, including when a descendant keeps inherited output pipes open.

- Added opt-in `source_packages` configuration for local path dependency source.
  Declared package roots must be project-relative, canonical non-symlink directories
  with `pubspec.yaml` and `lib/`; generated/cache and duplicate roots fail closed.
  The package `lib/` is included with its existing `package:` identities, while the
  default analysis scope remains unchanged. Configuration and package contents
  invalidate the analysis cache.

- Added the development-source-only `bridges --messages --format json` producer
  for observed Flutter `BasicMessageChannel.send` calls. It emits bridge-facts
  v2 with `transport: "basic-message-channel"` and `kind: "message-send"`,
  while keeping channel construction and MethodChannel method facts separate.
  Dynamic names preserve their source expression; an optional `channelPrefix`
  is emitted only for an AST-proven decoded, non-empty leading literal in a
  string interpolation. Prefixes are candidate evidence, not complete runtime
  address or instance identity, and this producer is new in `0.9.0`.

## 0.8.0

- Added a runnable `example/main.dart` demonstrating the public library API:
  constructing a `CodeGraph`, snapshotting it, querying dead declarations
  through a `SymbolQuerySession`, and serializing findings with `toJson`

- Widened the validated `analyzer` dependency range to `>=14.3.0 <15.0.0`
  (14.4.x re-validated per `doc/DECISION-analyzer.md`; the full test suite
  compiles and passes against 14.4.0). Cache keys already incorporate the
  resolved package configuration, so analyzer upgrades invalidate cached
  analyses naturally

- Added the `dartograph init [--force] [<package-root>]` command, which writes
  a commented `dartograph.yaml` configuration template to the project root
  (parity with cartograph's `init`). The template advertises only the
  implemented schema (`entry_points`). An existing file blocks generation with
  exit 64; `--force` overwrites it. The write is an atomic replacement — a
  symlink at the target path is replaced as a link, never followed

- Added actionable CLI diagnostics and expanded `--help` contract
  documentation: `skill --install` success and conflict messages now name the
  installed path (`<dir>/dartograph/SKILL.md`); `rules` configuration failures
  are split into unreadable (echoing the user-supplied `--config` value) and
  invalid (parser detail, no path); unknown report format / graph level /
  graph format one-line errors now list the accepted values; `init` warns on
  stderr when the target directory has no `pubspec.yaml` (exit code stays 0);
  and `--help` documents the skill install path, the replace-symlink-as-link
  policy, and the exit-code contract (`dead --explain` of an unreachable
  target exits 1; a query/--explain target absent from the graph exits 64)

- Security hardening: `skill --install` no longer writes through a symlink at
  the destination — previously `File.writeAsString` followed links and could
  clobber a file outside an untrusted checkout (with no `--force` needed when
  the link dangled). init, skill, and baseline writes now share one atomic
  write boundary with hard-to-predict temp names (PID plus a suffix drawn from
  a cryptographically secure generator) and exclusive creation, so a pre-planted
  entry at the temp path fails closed instead of being truncated or followed.
  **Narrow breaking change**: a dangling symlink at `<dir>/dartograph/SKILL.md`
  now requires `--force`, matching `init` — without `--force`, any existing
  file or link at that path is refused with exit 64

- **Narrow breaking change**: repository-provided YAML configuration files
  (`dartograph.yaml`, `pubspec.yaml`, layers.yaml passed to `rules --config`)
  larger than 1 MiB are now rejected with a static path-free error before
  parsing instead of being handed to the YAML parser (fail-closed resource
  bound; real configs are orders of magnitude smaller). Each read site keeps
  its existing failure contract (analysis exit 2, or the workspace-detection
  limitation fallback)

- Performance: regular expressions are no longer recompiled inside hot loops —
  the operator-name pattern in `dead --report-redundant-public`, the fact-cache
  key pattern, the bridge fact control-character pattern, and the generated
  sibling suffix pattern are now built once. Per-source limitation filtering is
  memoized in the dead-declaration, dead-file, and redundant-public finding
  loops. For inputs where the new size cap and destination refusals do not
  trigger, analysis output remains byte-for-byte identical to 0.7.0 (verified
  by artifact hash equality)

## 0.7.0

- Added `graph --format anon` for privacy-preserving graph export (parity with
  dependency-cruiser's `anon` reporter). Package-relative paths and file paths
  are anonymized using deterministic, injective identifiers (`s0`, `s1`, ...)
  while preserving graph topology, file extensions, and a whitelist of standard
  Dart idiomatic vocabulary. Analyzer limitation strings are sanitized in a
  single alternation pass to prevent double-replacement leaks

- Added `dead --report-redundant-public` to identify public declarations that
  are never referenced outside their defining library (parity with Periphery's
  redundant public accessibility check). Follows the informational contract of
  `--report-test-only` (findings emitted as `info`, command exits with code 0).
  Does not combine with `--explain`, `--baseline`, or `--report-test-only`
  (usage 64); `--since` and machine-readable output formats are allowed.
  Conservative exclusions preserve retention roots, enum constants, override
  implementers, operators, and private container members

- Added architectural zone classification to `metrics` JSON output (parity
  with cartograph's `MetricsZone`). Each component metric entry now includes a
  `zone` field (`main-sequence`, `zone-of-pain`, `zone-of-uselessness`, or
  `isolated`). The boundary aligns with `--strict` threshold calculations

- In `graph --format dot`, vertices participating in circular dependencies are
  now highlighted in red (`color="#d9383a"`, `fontcolor="#d9383a"`) (parity
  with madge). Detected via Tarjan's SCC algorithm; DOT output for acyclic
  graphs remains byte-identical

- `GraphNode` now carries an explicit `isLibrary` boolean flag instead of
  relying on `.dart::` string heuristics in HTML exports and projections.
  Libraries whose file names contain `::` are now correctly classified. Analysis
  cache serialization schema version incremented to `v3` (cache identity
  unchanged) for automatic re-analysis of prior caches without changing
  serialized JSON, DOT, or Mermaid outputs

- Fixed grammatical agreement in `bridges` limitations across all three
  diagnostic families (`unscanned-*` plural nouns for N ≥ 2 and dynamic-*
  singular verb agreement for N = 1)

## 0.6.0

- **Breaking change (library API)**: the public library surface
  (`package:dartograph/dartograph.dart`) was trimmed to what is actually
  supported. CLI behavior and exit codes are unchanged.
  - `querySymbol` was removed — a one-shot wrapper around `SymbolQuerySession`
    used only by `tool/` benchmarks. Construct a `SymbolQuerySession` and call
    `query` instead
  - `CodeGraph.usageEdgesFrom` was removed (no product caller; filter
    `CodeGraph.edges` instead)
  - `SymbolQuerySession.analysis` (a `ReachabilityResult` field) is no longer
    public. The session now exposes `deadDeclarations` (an unmodifiable
    `List<DeadFinding>`) for the `query --baseline` flow, so no public member
    references an unexported type. Reachability questions are answered by
    `SymbolQuerySession.query`, whose document carries each symbol's
    reachability state. `ReachabilityResult`/`ReachabilityExplanation` stay
    internal; `DeadFinding` is now exported

- `bridges` pub workspace detection now validates membership. A package whose
  pubspec declares `resolution: workspace` joins the nearest ancestor
  `workspace:` root when that root plausibly lists it — explicit paths are
  matched after URL normalization, while glob entries and non-list `workspace:`
  values are conservatively accepted. Only a well-formed explicit-path list that
  omits the package falls back to the scan root, with a new
  `pub-workspace-member-not-listed` limitation so a misconfigured workspace never
  silently skews the isthmus join basis

- SARIF output no longer corrupts already-absolute source URIs. A dead finding
  whose source is `file:` (an out-of-root path) or `package:` (a dependency) is
  passed through unchanged instead of being split on `/` and re-encoded (which
  turned `file:///a.dart` into `file%3A///a.dart`). Project-relative sources keep
  the existing per-segment encoding (backslash- and percent-safe)

- HTML graph output now classifies a library whose file name contains `::`
  correctly, using the `.dart::` declaration boundary instead of any `::`. Such a
  library is no longer shown as a member, and its display name is no longer
  truncated at the first `::`

- README revised for clarity (English original and Korean twin); no behavior
  change

## 0.5.0

- `bridges` gained `--project <shared-root>` and pub workspace auto-detection
  (isthmus monorepo join request #38; GRAPH-EXCHANGE delegates the shared-root
  declaration to producer options)
  - `--project` keeps the scan on the positional package root while the
    document's `project` field and `location.path` become relative to the shared
    root (POSIX realpath; it must be an existing directory containing the
    package root, else usage 64). Sibling packages of a pub monorepo (e.g. a
    `*_platform_interface` holding the MethodChannel and the plugin package
    holding the native side) can now emit the exact same `project` string the
    isthmus strict-equality join requires — no hand-rewriting documents, which
    breaks provenance
  - A package whose pubspec declares `resolution: workspace` picks up its pub
    workspace root (nearest ancestor pubspec with a `workspace:` key — the
    Melos definition) without `--project`. Precedence: `--project` > workspace
    detection > scan root. Detection failures fall back to the scan root and
    report `pub-workspace-root-not-found`/`pub-workspace-pubspec-unparsed`
    limitations so a skewed join basis is never silent
  - Without a workspace declaration or `--project` the output is byte-identical
    to before (project = realpath of the scan root, paths relative to it) —
    existing bridge goldens pass unmodified
  - The bridges control-character rejection **message** now reads "a fact value
    or source path contains control characters" — message-only, no behavior
    change: source paths have been validated since 0.3.0, and empty names are
    skipped into the `empty-bridge-names` limitation rather than throwing, so
    the old "is empty" attribution was unreachable/wrong

- Indexing got measurably faster with byte-identical output (audit P1/P2/P9/P10;
  measured with the new `tool/benchmark_index.dart` A/B harness — sha256 of graph,
  dead, query, retention, and test-only outputs identical before/after):
  - Element-to-ID resolution is memoized per relationship-collector pass; it used
    to recompute path normalization and name chains for every identifier visit
  - `CodeGraph.nodes`/`edges` read views are cached and invalidated on mutation
    instead of re-sorting on every access; `_addPublicApiRoots` hoists its node-id
    list out of the per-export loop
  - The edge comparator is shared between `CodeGraph` and `GraphSnapshot`
    (single determinism implementation), pubspec.yaml is read once per index, and
    declaration source paths are computed once per declaration
  - Synthetic benchmark (600 files, 4,923 nodes / 14,726 edges, Dart 3.13.3,
    macos_arm64, min of 3 cold runs): index 1456 ms -> 1053 ms (-28%). Machine-
    specific; relative comparison only, not an SLA

- Two more measured hot-path fixes with byte-identical output (audit P4/P8;
  harness now also times `rules` evaluation and hashes its violations):
  - `LayerRuleEvaluator` caches compiled glob RegExps per pattern instead of
    recompiling for every node × layer × pattern (first-match assignment scans
    all patterns for unmatched nodes). Benchmark: rules evaluation on 4,923
    nodes 10.8 ms -> 3.0 ms (-72%), violations hash identical
  - `dead --since` resolves each unique finding source's symlink once instead
    of once per finding (findings of one file shared the syscall before)

- Reachability/query hot loops got indexed with byte-identical output (audit
  P3/P5/P6; same A/B harness, all six artifact hashes identical):
  - `ReachabilityResult` gains `isReachable` (set lookup) and `reachableMemberOf`
    (dot-prefix witness index built once, deterministic first-in-sorted-order
    semantics preserved) — `query` batches and `compare` losses no longer run a
    linear scan per query/loss. Synthetic benchmark: 100-query batch on 4,923
    nodes 10.7 ms -> 1.7 ms (-84%)
  - The double sort of reachable ids per `analyze` is gone (5.7 ms -> 4.7 ms on
    the benchmark), and `compareGraphs` hoists its limitation dedup+sort out of
    the per-loss loop

## 0.4.1

- `--since`/`affected` Git change matching is now bidirectional for symlinked
  sources: both the link path itself (the link file changed or was retargeted)
  and the resolved physical target (the target changed) are matched against the
  changed set — previously only the resolved path was compared, so a changed
  link file silently fell out of scope (measured)
- A `dartograph.yaml` declaring `entry_points` now reports an
  `entry-points: main retention roots narrowed to N declared build target(s)`
  limitation — a configuration added by a pull request can no longer hide dead
  code indistinguishably from a clean repository
- SECURITY.md documents the symlink ingestion channel: dartograph follows links
  inside the analysis tree like the analyzer does, so a repository that plants
  links can pull same-user files from outside itself into its graph output and
  CI artifacts
- Output fidelity fixes from the audit (all additive or misinformation-only changes)
  - `dead --format json` gains a `report` field (`dead`/`test-only`) so a stored
    artifact is machine-classifiable without the exit code — the four report
    formats are now lossless-symmetric
  - `dead --format github-actions` emits a `::notice ... suppressed by baseline`
    line when the baseline suppressed findings (the other three formats already
    reported the count; zero stays byte-identical)
  - `graph --format json` nodes carry `isEnumConstant: true` for enum constants
    (conditional-field convention like `line`/`column`; the cache document
    already had it — the public exchange format can now reproduce the
    enum-constant retention decision)
  - SARIF file findings no longer invent a `region` of line 1 column 1 —
    `region` is optional in SARIF and fabricating position evidence violates
    the evidence contract (declaration findings keep their real region)
  - The determinism contract now names its second declared exception: the
    `generated-code-staleness` limitation is an mtime observation (git does not
    preserve mtimes, so its presence can differ across fresh clones; findings,
    nodes, and edges are unaffected) — documented in USAGE and lib/AGENTS.md
- The analysis cache key now hashes every `.dart` file under the package root
  (excluding `.dart_tool`/`.git`/`build`), not only the five standard source
  directories — the analyzer also reads outside the standard directories
  through the import closure (e.g. `tool/`), and a key that missed them reused
  a stale analysis after such a file changed (reproduced: resolution
  limitations vanished). Hidden directories (e.g. `.fvm` toolchain links) are
  pruned from the walk so key computation cannot balloon into hashing a whole
  Flutter SDK, and nested-package discovery widens to pubspecs outside the
  standard directories. Relative imports that leave the root remain a
  documented coverage boundary. `toolVersion` is part of the cache identity, so
  upgrading to 0.4.1 invalidates existing caches automatically (one reanalysis)
- Hardened the CLI error boundary: `Error`s (TypeError, RangeError, …) escaping
  from analyzer/yaml internals are contained at the command boundary as an
  analysis failure (exit 2) — no more stack traces echoing internal paths or an
  undocumented exit 255. This also closes per-command catch asymmetries (e.g.
  `_runBaseline` had no `on ArgumentError`; compare/query leaked ArgumentErrors)
- The bridges control-character policy rejection now reports "Bridges extraction
  failed: …" instead of "unable to index the package" (correct attribution — the
  rejection is an extraction policy, not an indexing failure)
- Non-UTF8 `git` output (possible filenames on Linux) folds into the
  ChangedFilesException diagnosis ("Changed files could not be computed…")
  instead of surfacing as a misattributed indexing failure
- Unified the control-character and injection policy across every human and CI
  output surface (audit follow-up: newline-bearing filenames could cut a Mermaid
  label into two statements, forge text diagnostic lines, and pass ESC/bidi
  characters through to GitHub Actions logs)
  - Mermaid: CR·LF become the documented entity codes (`#13;`·`#10;`) so labels
    always stay on one physical line; a literal `#10;` in the source round-trips
    thanks to the leading `#`→`#35;` substitution
  - DOT: raw CR is now escaped like LF (a display-level line break; statement
    structure is preserved)
  - text reports: C0·DEL characters in paths, ids, evidence, and limitations
    become visible escapes (`\n`·`\r`·`\t`·`\xNN`) — a second `path:line:col:`
    diagnostic line can no longer be forged and terminal ANSI injection is
    neutralized
  - GitHub Actions: percent encoding extends beyond the spec minimum (`%`, CR,
    LF, `:`·`,` in properties) to C0·DEL·C1, U+2028/2029, and the bidi controls
    (U+202A–202E·U+2066–2069) — same `%0D`/`%0A` convention, normal inputs
    unchanged
  - SARIF: the artifact `uri` is built from per-path-segment encoding instead of
    `Uri(path:)`, which silently corrupted `back\slash.dart` into
    `back/slash.dart` and misattributed a literal `%41.dart` as `A.dart`
  - The policy table is documented on the export module
    (`lib/src/export/graph_exporter.dart`). Only pathological inputs change
    bytes; normal paths and ids are byte-identical

## 0.4.0

- Added `// dartograph:ignore` inline comments (absorbing Periphery's comment command)
  - When the body of a line comment above a declaration **starts** with the marker
    (doc comments and block comments are not directives), the declaration's dead report
    is suppressed. Prose that merely mentions the marker does not trigger suppression, and a
    reason can follow as in `// dartograph:ignore — reason`. A trailing comment at the end of a line
    (`void foo() {} // dartograph:ignore`) is not interpreted as suppressing the next
    declaration (misattribution guard). For variables and fields, the marker on the
    enclosing declaration applies
  - A suppressed declaration becomes a retention root with `retentionReason: inlineIgnore`,
    so `dead --explain`, `query`, and compare answer with that evidence. The user directive
    takes precedence over other retention reasons. Because it is a reachability root, what
    the suppressed declaration references also disappears from the report — use a baseline
    to suppress a single finding. Only the declaration itself is suppressed; it does not
    propagate to members or files
  - Retention-root extraction semantics changed, so the analysis cache identity is bumped
    to v5. Old caches are reanalyzed automatically (serialization format unchanged)
- Added `--level <file|type|symbol>` and `--collapse <n>` to `graph` (absorbing cartograph's
  `graph --level` and dependency-cruiser's `--collapse`)
  - `--level file` folds declarations into their libraries, `type` folds members into
    top-level declaration containers, and `symbol` (the default) draws the graph as is.
    Self-loops created by folding are dropped and edges are deduplicated after
    representative substitution. The default output is byte-for-byte identical to before
  - dartograph analyzes a single package, so cartograph's module resolution does not exist
    (folding to the package yields one vertex) — `file` is the coarsest level
  - `--collapse <n>` summarizes the file-level graph to the leading n path segments
    (`project:lib/src/a.dart` becomes `project:lib/src` at n=2). Folder vertices are
    aggregates without location fields. Combining with a level other than `--level file`,
    a missing value, duplicates, an unknown resolution, values below 1, and non-integers
    are usage errors (64)
- Added `html` to `graph --format` (absorbing cartograph's `graph --format html`)
  - A single self-contained HTML file with no external CDN, script, or font references at
    all. It opens on air-gapped networks and in CI artifacts; the graph facts ride in a
    `<script type="application/json">` payload and render with an inline canvas
    force-directed layout, search, pan, and zoom
  - Above 400 vertices the most connected vertices are kept first, and the truncation is
    stated on the page and in the payload (`truncatedFrom`). Use `--format dot` for the
    full graph
  - `<` in the payload becomes `\u003c` (a valid JSON escape) so dartograph's own node IDs
    like `<no-library>` cannot break script-tag tokenization. Limitations ride both in a
    collapsible header list and in the payload
- Added the `affected <git-ref> <package-root>` command (absorbing dependency-cruiser's
  `--affected`)
  - Seeds the libraries to which files changed since a Git reference (commit, branch, tag,
    `HEAD~1`, …) are attributed, walks import/export edges in reverse, and answers with the
    transitively dependent libraries as JSON. Changes to part files are attributed to the
    host library
  - Each affected library carries `path` and `depth` evidence — the shortest dependency
    chain to the nearest changed library — and `changed` (seeds) and `affected` (dependents)
    do not overlap. The impact radius is a library (file) level observation
  - Changed Dart files that belong to no analyzed library are reported as the
    `changed-dart-files-without-library` limitation. Git failures get the same diagnosis and
    exit code 2 as `--since`; a successful report exits 0 regardless of the impact count
- Added `dead --report-test-only` (cartograph parity)
  - Recomputes reachability without the test-directory (`test/`, `integration_test/`, …)
    retention roots and selects production declarations reached only from tests. This is
    not dead code — it is the observation that "tests are the only caller"
  - Reported at `info` severity (text `info:`, github-actions `::notice`, sarif `note`,
    ruleId `test-only-declaration`), and the exit code is 0 even with findings (it never
    fails the build). Declarations inside test directories and `@visibleForTesting`
    production declarations are conservatively excluded
  - Does not combine with `--explain` (a single-target query) or `--baseline` (which
    suppresses dead findings) — usage 64; `--since` and `--format` are allowed
- Added `cycles --explain <symbol-id>` and `rules --explain <symbol-id>` (cartograph
  evidence parity)
  - `cycles --explain` emits as JSON the cycles a vertex takes part in as a strongly
    connected component and each cycle's `breakCandidate` (candidate edge to break). A
    vertex belongs to at most one strongly connected component, so the answer is 0 or 1
    cycles
  - `rules --explain` emits as JSON the layer the vertex is assigned to, the
    `matchedPattern` and `matchedCandidate` that decided the assignment, and the `rules`
    starting from that layer. With no matching layer those fields are null/empty lists
    (`--config` is still required)
  - Both `--explain` forms are single-vertex queries and do not combine with `--strict`
    (usage 64). An ID absent from the graph is answered with `known: false` and exit code
    64; a known ID exits 0 regardless of participation
- Added `--depth <n>` and `--limit <n>` to `query` (cartograph SymbolQueryDocument parity)
  - `--depth` (default 1) follows usage relations (`usedBy`, `dependsOn`) with BFS up to n
    hops; each neighbor's `depth` field says how many steps it is from the queried symbol.
    All edge kinds reaching one neighbor ride in `edges`, and a neighbor reachable through
    several paths is reported once at its shortest depth
  - `--limit` caps the number of neighbors per direction; when it omits neighbors, that
    direction's `truncated` becomes `true` and omitted neighbors are not expanded further.
    Containment (`members`, `declaredIn`) is always one hop
  - The defaults (depth 1, no limit) preserve the previous output, with one **narrow
    breaking change**: usage edges pointing at a symbol itself (recursion) are excluded
    from that symbol's own neighborhood, matching cartograph (the old 1-hop walk included
    them). Values below 1, non-integers, missing values, and duplicate flags are usage
    errors (64). Combines with `--batch` and `--baseline`
- Fixed a false positive that reported `operator` declarations in use as dead
  - Operator syntax (`a + b`, `a[i]`, `-a`, `a++`, `a += b`) resolves through tokens
    rather than identifiers, so no usage edges were created; operator declarations on
    classes and extension types were wrongly reported unreachable while being consumed
  - Resolved operators are now recorded as `call` edges. The `a[i] = v` write keeps its
    existing reference path, and the `[]`/`[]=` that compound assignment and increment
    (`m[i] += v`, `m[i]++`) read and write through are recorded as operator calls too.
    Built-in operators (dart:core) have no nodes and gain no edges; unused operators and
    read operators consumed only by writes keep being reported (bidirectional corpus
    regression)
  - Extraction semantics changed, so the analysis cache identity is bumped to v4. Old
    caches are reanalyzed automatically (serialization format unchanged)
- Input error messages are now distinguished per cause so they never point at the wrong one
  - A missing baseline file yields "Baseline is invalid: create it with dartograph
    baseline --write" instead of "unable to index the package"
  - A missing or invalid `rules --config` file yields "Analysis failed: unable to read the
    rules configuration." (distinguished from indexing failure; the `Analysis failed:`
    prefix is kept)
  - A `baseline --write` write failure (destination creation, permissions) yields "Baseline
    write failed: unable to write the baseline file." instead of "unable to index the
    package" (indexing already succeeded)
- Dead-file findings for percent-encoded filenames keep their file-level limitations
  - `%20` and friends preserved by `Uri.path` are decoded so they match the source
    limitations the analyzer built from real paths; previously those files' limitations
    silently vanished from findings
- Mermaid output escapes `<`, `>`, `&`, `"`, `\`, and `#` in its own node IDs with HTML
  entity codes
  - Fixes Mermaid mistaking `<no-library>` and `<unnamed-extension@...>` for HTML tags,
    caused by reusing the DOT backslash escape
  - Quotes cut a quoted string in half and break label structure, so they become the
    entity codes Mermaid documents (`#quot;`, backslash `#92;`, `#` itself `#35;`)
- `--help` now states that `--explain` requires `--format json` and does not combine with
  `--baseline` or `--since`
- The agent `skill` output gains an `affected` entry and `inlineIgnore` evidence wording
  (updated alongside the new features)

## 0.3.0

- Fixed unreachable false positives for enum constants consumed only through `.values`
  - Enum constants have only enum→constant `member` edges, which do not count as usage,
    and container rescue runs member→container only, so constants could not be saved.
    With consumption like `Status.values` that never references individual constants, even
    constants of a reachable enum were wrongly reported `dead`
  - A reachable enum now retains its constants, and `explain` returns the `retained by its
    reachable enum` evidence together with a real path to the enum. If the enum itself is
    unreachable, its constants keep being reported
  - Node serialization gains the enum-constant flag, bumping the cache schema to v2. Old
    caches are rejected at decode and reanalyzed
- Fixed silent-miss and total-failure defects in Flutter channel fact extraction
  - When `static final _channel = MethodChannel(...)` was declared after its uses inside a
    class or other declaration body, method-invoke facts were dropped entirely and downgraded to
    `unresolved-receiver-invocations` counts without position or symbol. Declaration-body
    fields are now prescanned, so resolution no longer depends on declaration order;
    shadowing by a same-named top-level channel is still respected
  - A single empty channel or method name such as `MethodChannel('')` used to fail the
    whole `bridges` document without file or line information. Only that fact is now
    skipped and aggregated into the `empty-bridge-names` limitation while the remaining
    facts are emitted normally. Names containing control characters are still rejected
    entirely
- Fixed `dead --since` missing changed files under `diff.relative=true` and in
  sub-packages
  - `git diff` prints cwd-relative paths, which were joined with the repository root,
    misaligning paths and silently dropping all findings (exit 0). `git` now runs with
    `-c diff.relative=false` so paths are always repository-root relative
- Fixed option-shaped values being accepted as paths
  - `baseline --write --force .` actually created a file named `--force` and reported
    success; it is now rejected as a usage error (64) before indexing and writing
  - Calls with a missing value now yield usage errors (64) instead of analysis failures
    (2): the package root of `query`, `bridges`, and `graph`, and the values of
    `rules --config` and `dead --baseline`/`--since`
  - `compare` only checked for `--`, so an existing short option like `compare -h .` was
    accepted as a path; single-dash values are rejected too
  - **Narrow breaking change**: calls that used to work by passing a path starting with
    `-` (e.g. `baseline --write -b.json .`) now exit 64. Pass `./-name` instead.
    `bridges` keeps the existing `--` escape. This was an undocumented implicit allowance,
    and `query --batch` had the same restriction from the start
- Fixed `dead --explain` asserting a container retained by a member was unreachable
  - `explain` answered "unreachable from all retention roots" with exit code 1 for
    declarations that `dead` in the same run excluded from findings
  - It now returns the `retained by a reachable member` evidence with the witness member
    and a real path to that member, and exits 0
  - `query`'s `retainedByMember` state and `compare`'s witness notation are unchanged
- Symlinked Dart sources are included in analysis-cache inputs and the bridge scan
  - The analyzer follows both file and directory links, but they were missing from the
    input list, so editing a link target left the cache key unchanged and returned a stale
    graph; fixed
  - Platform-channel facts of linked sources, missed for the same reason, are now
    extracted too
  - Directory links record the already-followed real paths so cycles do not loop forever
  - Broken links keep being excluded (there is no target)
- Added the `dartograph.yaml` `entry_points` option to declare real build targets and
  narrow `main` retention roots
  - Without it, the previous conservative policy (every `main` under `lib/`, `bin/`,
    `example/`) is kept
  - Empty documents and comment-only documents declare no entry points and are treated the
    same (default policy); only a non-empty non-mapping document is rejected
  - Empty, absolute, outside-root, non-string, out-of-scope (not under `lib/`, `bin/`,
    `example/`), missing, or non-`.dart` paths are reported as analysis failures instead
    of being silently ignored
  - An entry point that exists but has no `main` is reported as the
    `configured-entry-point-without-main` limitation
  - Retention-root semantics changed, so the analysis-cache identity is bumped to v3 and
    the configuration is included in the cache key

## 0.2.0

- Per-source limitations (analysis errors, unresolved invocations, conditional
  configurations) attached to findings
- `query --batch` and the library-facing `SymbolQuerySession`, sharing one index and
  reachability computation
- `compare`, explaining graph changes between two checkouts and the reachability paths
  that disappeared
- Supported Dart declaration names added to bridge facts, with isthmus round-trip evidence
  verified in both directions
- Source-mutation regression evaluation and query-session performance measurement tooling

## 0.1.1

- UTC millisecond generation timestamps and UTF-8 byte positions per isthmus
  GRAPH-EXCHANGE v1
- MethodChannel extraction following Flutter services import provenance and lexical scope
- cascade and invokeListMethod/invokeMapMethod support, dynamic-name facts, and
  unattributed/invalid-call limitations
- EventChannel, BasicMessageChannel, conditional imports, and re-exports reported as
  limitations instead of false facts
- Usage through Flutter services re-exports is preserved toward the documented miss
  instead of being guessed
- explain's not-found and file evidence hardened; analyzer identity, generated code, and
  nested-dependency cache decisions hardened
- Invalid CLI calls distinguished from Git failures; option-shaped skill paths rejected

## 0.1.0

- Deterministic symbol- and file-level dependency graphs on Dart analyzer 14.3.0
- `dead`, `query`, `cycles`, `rules`, and `metrics` with evidence and limitations
- DOT, Mermaid, JSON, text, GitHub Actions, and SARIF output
- `--since` combining a baseline with a Git change scope
- Corruption-tolerant persistent fact cache keyed by contents and analyzer identity
- Retention rules: package-barrel public API, multiple mains, overrides, generated code,
  tests, plugins
- `bridges`, exporting Flutter platform-channel exchange facts
- `skill`, printing and installing safety guidance for agents
- Exit codes `0/1/2/64`, a false-positive corpus, and a 90% line-coverage gate
- Retention-root evidence for large projects bounded by count, a 20-item sample, and a
  truncation flag

dartograph is MIT licensed and permanently free, commercial use included. It provides no
deletion verdicts and no automatic deletion.
