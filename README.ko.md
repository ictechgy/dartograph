# dartograph

<img src="editors/vscode/icon.png" alt="dartograph의 새 마스코트 Scout" width="112" height="112" align="right">

**Dart·Flutter 코드를 고치기 전에 그 변경이 어디까지 닿는지, 코딩 에이전트도 바로 읽을 수 있는 짧은 출력으로 근거와 함께 보여 줍니다.**

[English README](README.md)

dartograph는 Dart 팀의 공식 분석기인 `package:analyzer`로 패키지의 의존성 그래프 하나를 만들고, 그 그래프로 질문에 답합니다. 변경이 닿는 범위, 그 변경에 의존하는 테스트, 도달할 수 없는 코드, 순환 의존과 레이어 규칙 위반을 모두 여기서 확인합니다.

**MIT 라이선스이며 상업적 사용을 포함해 영구 무료입니다.** 유료 티어, 라이선스 키, 좌석 수·LoC 제한, 텔레메트리, 계정 로그인은 영원히 없습니다.

## 30초 빠른 시작

Dart SDK 3.11 이상이 필요하고 Flutter SDK는 없어도 됩니다. 빈 디렉터리에서 함수 두 개짜리 패키지를 만들고 `price`에 의존하는 코드를 물어봅니다.

```bash
dart pub global activate dartograph 0.20.0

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

- 한 줄이 의존하는 선언 하나입니다. `d1`은 `price`에서 한 단계 떨어져 있다는 뜻이고, `[direct]`는 경로의 모든 간선을 분석기가 확인했다는 뜻입니다.
- 마지막 줄은 이 분석에 적용된 한계의 수입니다. 내용은 `--format json`으로 확인하세요. 결과가 짧거나 비어 있어도 변경이 안전하다는 증명은 아닙니다.
- 분석하기 전에 `dart pub get`을 실행하세요. 실행하지 않으면 이 질의는 `not-found`로 답합니다.

내 패키지에서는 브랜치나 이름에서 시작하세요.

```bash
cd your_package && dart pub get
dartograph impact --since origin/main --format agent .   # origin/main 이후의 변경이 어디까지 닿나요?
dartograph query ApiClient .                              # 이름으로 심볼 찾기. 결과의 `usr`가 --symbol에 넣을 ID입니다
```

## 언제 `grep`이나 LSP를 쓰고, 언제 `dartograph`를 쓰나요?

| 작업 | 추천 도구 | 이유 |
|---|---|---|
| 텍스트·주석·문자열이나 이름이 하나뿐인 심볼 찾기 | **`grep`** | 준비 없이 수 밀리초면 끝납니다. dartograph는 이 저장소에서 첫 질의에 약 5초, 캐시가 있을 때 약 0.6초가 걸렸습니다¹ |
| 편집 중 정의로 이동, 직접 참조 보기, 이름 바꾸기 | **LSP**(Dart analysis server) | 이미 에디터에 있고 입력하는 대로 갱신됩니다. `grep`이나 직접 참조 조회로 풀리는 질문에 dartograph를 쓰면 비용만 늘어납니다² |
| 호출·재정의·import를 거쳐 변경이 닿는 모든 곳과 거기에 의존하는 테스트 | **`dartograph impact`** | 그래프를 끝까지 따라가고, 경로마다 `[direct]`나 `[candidate]`로 근거가 얼마나 확실한지 표시합니다 |
| CI에서 미사용 코드·파일, 순환 의존, 레이어 규칙 검사 | **`dartograph dead`** / **`cycles`** / **`rules`** | 프로젝트 전체의 도달성과, 선언이 왜 보존되는지에 대한 기록이 필요합니다 |
| `MethodChannel` 건너편의 네이티브 핸들러, HTTP 호출이 닿는 서버 라우트, 쿼리가 쓰는 SQL 테이블 | **[`isthmus`](https://github.com/ictechgy/isthmus)** | 둘을 잇는 것이 문자열이라 Dart 분석만으로는 따라갈 수 없습니다 |

dartograph는 분석한 소스만 보고 그래프에서 확인한 사실만 알립니다. 무엇을 지워도 안전한지 판정하지 않고 코드를 지우지도 않습니다. 모든 발견 항목에 붙는 근거와 한계는 사람이 검토해야 합니다. 프로젝트 전체의 도달성을 보는 도구이며, `dart analyze`가 라이브러리 안에서 검사하는 `unused_element`를 다시 구현한 것이 아닙니다. 보지 못하는 부분은 [분석 한계와 보장](#분석-한계와-보장)에 정리했습니다.

**언어 경계를 넘는 질문은 [isthmus](https://github.com/ictechgy/isthmus)에서 시작하세요.** isthmus는 이 도구군의 정문이고, dartograph는 그 **Dart / Flutter 엔진**입니다. `bridges`·`routes`·`schema`가 내보낸 사실을 isthmus가 네이티브 핸들러, 서버 라우트, SQL 테이블과 연결합니다.

¹ Dart 3.13.3, macOS arm64에서 AOT로 컴파일한 빌드로 한 번 잰 값입니다. 이 저장소는 `lib/`·`bin/`·`test/`에 Dart 파일이 약 250개 있습니다. 벤치마크는 아닙니다.

² [에이전트 벤치마크](doc/AGENT-BENCHMARK.md)에서 대부분의 과제는 dartograph가 있을 때와 없을 때 결과가 비슷했고, `grep`으로 충분한 과제에서는 턴과 비용만 늘었습니다. 이 측정으로 dartograph가 에이전트를 더 빠르게 한다고 말할 수는 없습니다.

## `--format agent` 읽는 법

`impact --format agent`는 코딩 에이전트가 읽기 좋게 줄인 출력입니다. `--since`·`--changed`·`--symbol`과 함께 쓰며, 기본 형식은 그대로 `text`입니다.

```text
[IMPACT] <seed> (<file>:<line>) | reached:<n> | depth:<d>
  d<hops> <file>:<line> <name> [direct|candidate] | <source line>
  ... +<n> more (re-run with --format json for full list)
not-found: <ids or paths>
unknown: <n> repo-wide limitation(s) (see --format json)
```

| 부분 | 의미 |
|---|---|
| 첫 줄 | 시작점(심볼 하나 또는 변경 파일), 변경이 닿는 심볼의 전체 수, 가장 먼 단계입니다. `--depth`가 탐색을 자르면 `truncated:depth`가 붙습니다 |
| `d1`, `d2`, … | 시작점에서 떨어진 단계 수이며 가까운 것부터 나옵니다. 위치와 소스 줄은 호출식이 아니라 의존하는 쪽 **선언**의 것입니다. 문서 주석이 있는 선언은 주석의 첫 줄이 나옵니다 |
| `[direct]` | 경로의 모든 간선을 분석기가 확인했습니다 |
| `[candidate]` | 구현에서 계약으로 넘어가는 단계가 있어 동적 디스패치 후보입니다 |
| `... +N more` | 상한을 넘어 생략한 줄 수입니다. 상한은 기본 20줄이고 `--limit <n>`으로 바꿉니다. `reached`는 생략과 상관없이 전체를 셉니다 |
| `not-found:` | 요청한 심볼이나 변경 파일이 그래프에 없습니다. 모르는 `--symbol`은 종료 코드 64로 끝납니다 |
| `unknown:` | 적용된 한계의 수입니다. 내용은 `--format json`에 있습니다 |

`--format agent`는 `--before`와 함께 쓸 수 없습니다. 전체 근거와 한계의 원문은 같은 명령에 `--format json`을 붙여 확인하세요.

에이전트가 이 명령을 스스로 쓰게 하려면 [명령](#명령)의 `skill`·`setup`·`mcp`를 참고하세요.

## 데모

저장소에 포함된 데모는 `fixtures/closed_app` fixture에서 실제 `dead`·`impact`·`query` 명령을 실행합니다. 미리보기는 실제 CLI 출력의 요약이고, [asciinema v2 cast](doc/assets/demo/dartograph-demo.cast)에는 전체 출력과 스크립트가 덧붙인 종료 코드·질의 요약이 들어 있습니다. 재생 간격은 읽기 편하게 조정했습니다. 소스 체크아웃에서 [기록 스크립트](https://github.com/ictechgy/dartograph/blob/main/tool/record_demo.py)로 재현할 수 있습니다.

[![dartograph dead·impact·근거 질의 데모](doc/assets/demo/preview.svg)](doc/assets/demo/dartograph-demo.cast)

## 설치

이 checkout의 대상은 **0.20.0**입니다. 같은 버전의 패키지는 [pub.dev](https://pub.dev/packages/dartograph)에서 확인하고, 릴리스별 변경 사항은 [변경 이력](CHANGELOG.ko.md)에서 확인하세요.

```bash
dart pub global activate dartograph 0.20.0
# 또는 Dart 3.11+에서는 AOT 컴파일 설치:
dart install dartograph
dartograph --version
```

dartograph는 순수 Dart CLI라 Flutter SDK가 필요 없습니다. Dart SDK 3.11 이상에서 동작합니다. 소스 체크아웃에서는 `dartograph` 대신 `dart run dartograph`를 씁니다(예: `dart run dartograph graph --format dot .`).

<details>
<summary>AOT 설치본이 Dart SDK를 찾는 순서</summary>

AOT 설치본(`dart install`, `dart compile exe`로 만든 바이너리)은 그 자체가 Dart VM이 아니어서, 분석에 쓸 Dart SDK를 다음 순서로 찾습니다.

1. 실행 파일의 두 단계 위(Dart VM에서 실행할 때는 그 VM의 SDK)
2. `DART_SDK` 환경 변수
3. `$FLUTTER_ROOT/bin/cache/dart-sdk`
4. `PATH`의 `dart`(Flutter의 `bin/dart`는 래퍼 스크립트라 그 아래 `bin/cache/dart-sdk`를 씁니다)
5. 실행 파일 옆의 `dart-sdk` 디렉터리
6. 실행 파일이 있는 디렉터리

`DART_SDK`와 `FLUTTER_ROOT`는 `PATH`의 `dart`보다 우선합니다(0.17.0은 `PATH`만 봤습니다). SDK를 찾지 못하면 분석 명령이 `Analysis failed: the Dart SDK could not be located.`를 출력하고 종료 코드 2로 끝납니다. 그럴 때는 SDK의 `bin` 디렉터리를 `PATH`에 추가하거나 `DART_SDK`를 지정하세요. `dart pub global activate`로 설치하면 Dart VM 위에서 실행되며 그 VM의 SDK를 씁니다. 분석하는 패키지의 `environment.sdk` 하한보다 오래된 SDK도 그대로 쓰고, 분석 명령이 그 사실을 `sdk-below-minimum:` 한계로 알립니다([분석 한계와 보장](#분석-한계와-보장) 참고).

</details>

릴리스는 전체 테스트 스위트, 라인 커버리지 게이트, 패키지 dry-run을 거쳐 [pub.dev](https://pub.dev/packages/dartograph)와 [GitHub Releases](https://github.com/ictechgy/dartograph/releases)에 공개합니다. 이전에 실제 프로젝트에서 검증한 결과와 SDK·버전별 한계는 [analyzer 검증 기록](doc/DECISION-analyzer.md)에 남겨 두었습니다. 패치 릴리스마다 그 측정을 다시 하지는 않습니다.

## 명령

대부분의 명령은 분석할 Dart 패키지의 루트를 마지막 인자로 받습니다.

| 명령 | 답하는 질문 |
|---|---|
| `impact` | 변경이 어디까지 닿고, 어떤 테스트가 거기에 의존하며, 얼마나 위험한가요? 시작점은 `--since <ref>`, `--changed <file>`, `--symbol <id>` 중 하나이고, `--before <checkout>`은 실제 패치의 전후를 비교합니다 |
| `affected <git-ref>` | 리비전 이후 어떤 라이브러리가 바뀌었고, 어떤 라이브러리가 거기에 의존하나요? |
| `compare <before> <after>` | 두 체크아웃 사이에서 무엇이 추가·제거되고, 무엇이 도달할 수 없게 됐나요? |
| `query <id-or-name>` | 심볼 하나의 양방향 이웃, 멤버, 보존 경로, 한계 |
| `dead` | 어떤 보존 루트에서도 닿지 않는 선언과 파일은 무엇인가요? `--explain <id>`는 선언이 보존되는 이유를 보여 줍니다 |
| `deps` | pubspec 의존성 중 쓰이지 않거나, 자리가 잘못됐거나, 선언이 빠진 것은 무엇인가요? |
| `dup` | 구조가 같은 중복 코드 블록은 어디인가요? |
| `cycles` / `rules` / `metrics` | 순환 의존, 레이어 규칙 위반, 결합도·복잡도 지표. `--strict`를 붙이면 발견 항목이 종료 코드 1이 됩니다 |
| `graph` | 그래프 자체를 DOT, JSON, Mermaid, HTML로 내보냅니다 |
| `runtime` | 실행할 때만 드러나는 입력(환경 변수, dart-define, 동적 로드, 설정 경로, 에셋, URL)은 무엇인가요? |
| `bridges` / `routes` / `schema` | isthmus에 넘기는 언어 간 사실: 플랫폼 채널, HTTP 클라이언트 호출, SQL 관계 |
| `baseline` / `init` / `history` | 알려진 발견 항목 기록, `dartograph.yaml` 템플릿 생성, 실행 원장 조회 |
| `skill` / `setup` / `mcp` | 코딩 에이전트에게 사용법 알려 주기, MCP와 훅 연결, stdio MCP 서버 |

전체 인자, 출력 형식, 종료 코드, CI 예시는 [`doc/USAGE.md`](doc/USAGE.md)에 있습니다. 아래 접힌 항목에는 명령 묶음별로 무엇을 보고하고 어디까지 확인하는지를 적었습니다.

<details>
<summary>명령 예시</summary>

```bash
# 설정 템플릿 초기화
dartograph init .

# 그래프 & 미사용 코드
dartograph graph --format dot .
dartograph graph --format html .
dartograph dead --format text .

# baseline & 범위를 좁힌 CI 보고
dartograph baseline --write .dartograph-baseline.json .
dartograph dead --format github-actions \
  --baseline .dartograph-baseline.json --since origin/main .

# 독립 실행 앱: 공개 API 보존 끄기 · pubspec 점검
dartograph dead --closed-app --format text .
dartograph deps .

# 심볼 질의
dartograph query ApiClient --baseline .dartograph-baseline.json .
dartograph query --batch requests.json .

# 변경 영향
dartograph compare ../before-checkout ../after-checkout
dartograph affected origin/main .

# 변경 영향 사전 점검 & 런타임 전용 의존성
printf '["lib/api.dart"]\n' > changes.json
dartograph impact --changed changes.json .
dartograph runtime .

# 중복 코드, 순환, 레이어 규칙, 지표
dartograph dup .
dartograph cycles --strict .
dartograph rules --config layers.yaml --strict .
dartograph metrics .

# Flutter 브리지 사실, 에이전트 스킬·설정, MCP 서버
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
<summary>변경 영향: <code>impact</code>, <code>affected</code>, <code>compare</code>, <code>--since</code>, <code>runtime</code></summary>

- `impact`는 변경을 반영하기 전에 어떤 선언과 테스트가 영향을 받는지를 의존 경로와 함께 보고합니다. 시작점은 `--changed <file>`, `--symbol <id>`, `--since <ref>`로 줍니다. 세 방식 모두 현재 그래프에 묻는 질의이며, 결과가 비어 있어도 안전하다는 증명은 아닙니다.
- 실제 패치는 `dartograph impact --before <준비된-base-checkout> --format json <현재-checkout>`으로 분석합니다. 두 checkout에서 의존성과 생성 소스를 먼저 준비하세요. 현재 checkout에는 작업 트리의 편집이 남아 있어도 됩니다. 삭제하거나 이름을 바꾼 심볼을 포함해 과거 경로와 현재 경로를 섞지 않으며, 소스·설정의 내용 해시, 깊이·출력 제한, 해석하지 못한 경로, 변경과 연결된 정적 테스트 후보를 결과에 함께 싣습니다. 절차는 [캡처 절차와 호환 안내](doc/USAGE.md#실제-변경의-이전현재-영향)를 따르세요.
- `--since`는 프로젝트 전체 그래프를 먼저 만든 뒤 보고 범위를 변경된 위치로 좁힙니다. 기준 ref 이후의 커밋, staged·unstaged 변경, untracked 파일을 모두 다루므로 CI에서는 전체 Git 이력이 필요합니다.
- `affected <git-ref>`는 Git 리비전 이후 바뀐 라이브러리와 거기에 전이적으로 의존하는 라이브러리를 보고합니다. 의존하는 라이브러리마다 변경된 라이브러리까지의 최단 의존 경로를 근거로 싣습니다.
- `compare <before> <after>`는 같은 패키지의 두 체크아웃을 비교해 추가·제거된 정점, 간선, 보존 루트와 새로 도달할 수 없게 되거나 도달할 수 있게 된 선언을 보고합니다. 새로 도달할 수 없게 된 선언에는 이전 경로, 제거된 간선, 제거된 루트가 근거로 붙습니다. `--since`처럼 보고 위치를 거르는 것이 아니라 두 그래프 전체를 비교합니다.
- `runtime`은 실행할 때만 드러나는 입력(환경 변수·dart-define 읽기, 동적 로드, 설정 경로, 에셋, 외부 URL)을 찾아 현재 환경에서 충족되는지 판정합니다. `--execute`는 진입점을 실제로 실행해 종료 코드와 stderr를 실행 증거로 남깁니다.

</details>

<details>
<summary>미사용 코드·의존성·중복: <code>dead</code>, <code>query</code>, <code>deps</code>, <code>dup</code>, <code>baseline</code></summary>

- `dead`는 어떤 보존 루트에서도 닿지 않는 선언과 파일을 `text`, `json`, `markdown`, `codeowners`, `github-actions`, `sarif` 형식으로 보고합니다.
- `query`는 심볼 하나에 대한 질문에 답합니다. 그래프 전체를 쏟아내지 않고 양방향 이웃, 멤버, 보존 경로, baseline 상태, 한계를 cartograph와 같은 필드 이름으로 돌려줍니다.
- `--baseline <file>`은 `baseline --write`로 기록해 둔 발견 항목만 정확히 억제합니다. 이미 알려진 미사용 코드 때문에 CI가 실패하지 않고 새 항목만 드러납니다.
- `dead --closed-app`은 독립 실행 앱(Flutter 앱, CLI 실행 파일)에서 공개 API 보존을 끕니다. `lib/<package>.dart`가 export한 선언이라도 `main`에서 닿지 않으면 보고합니다. `baseline --write --closed-app`과 함께 쓰고, 게시하는 라이브러리에는 쓰지 마세요.
- `// dartograph:ignore` 줄 주석은 바로 아래 선언의 dead 보고를 억제합니다(`retentionReason: inlineIgnore`로 보존). 저장소 작성자의 결정이며 그래프에 그대로 기록됩니다.
- `deps`는 pubspec을 점검합니다. 선언했지만 어디서도 import하지 않는 의존성, `lib/`에서 쓰이거나 한 번도 import되지 않는 dev 의존성, 선언 없이 쓰는 `package:` import를 보고합니다. `executables`, `build.yaml` 빌더, `analysis_options`의 include·plugin, pubspec에 Flutter `fonts`·`assets`를 담은 패키지(`cupertino_icons` 등)처럼 도구가 쓰는 의존성은 사용 중으로 보고, 런타임 로딩·생성 코드·에셋 참조는 한계로 명시합니다. 발견 항목은 삭제 지시가 아니라 검토 목록입니다.
- `dup`은 토큰 구조가 같은 중복 코드 블록을 검토 후보로 보고합니다. `dead`·`deps`·`dup`은 `--kinds <csv>`로 보고할 항목의 종류를 좁힐 수 있습니다.
- `init`은 프로젝트 루트에 주석이 달린 `dartograph.yaml` 설정 템플릿을 만듭니다(이미 있는 설정은 `--force`로 덮어씁니다).

</details>

<details>
<summary>아키텍처 게이트: <code>cycles</code>, <code>rules</code>, <code>metrics</code></summary>

- `cycles`·`rules`·`metrics`는 기본적으로 보고만 하고, `--strict`를 붙이면 발견 항목이 종료 코드 1이 됩니다.
- `cycles --level file`은 라이브러리 사이의 순환만 보고하고 한 파일 안의 재귀는 뺍니다(기본값인 `symbol` 수준은 재귀도 보고합니다).
- `metrics`는 라이브러리별 Ca, Ce, 불안정도, 추상도, 주계열(main sequence)까지의 거리를 보고합니다. 항목마다 보고된 허용 오차를 기준으로 한 영역(`main-sequence`, `zone-of-pain`, `zone-of-uselessness`, 결합이 전혀 없으면 `isolated`)도 함께 나옵니다. 함수 수준의 순환 복잡도와 핫스폿 순위도 보고합니다.

</details>

<details>
<summary>isthmus에 넘기는 언어 간 사실: <code>bridges</code>, <code>schema</code>, <code>routes</code>, <code>impact --format language-traversal</code></summary>

- `bridges`는 Flutter `MethodChannel` 생성과 `invokeMethod`·`invokeListMethod`·`invokeMapMethod` 호출 사실을 [`GRAPH-EXCHANGE`](https://github.com/ictechgy/isthmus/blob/main/docs/GRAPH-EXCHANGE.md) v1 형식으로 출력합니다. [isthmus](https://github.com/ictechgy/isthmus)가 플랫폼 경계를 넘어 연결하는 브리지 사실 형식이며, cartograph도 같은 형식을 씁니다. 사실마다 MethodChannel 출처(provenance), 어휘 범위, UTF-8 위치, UTC 밀리초 시각이 들어갑니다. 동적 채널 이름은 사실로 남깁니다. 어느 채널의 호출인지 알 수 없는 호출, 형태가 잘못된 호출, 부분 파싱, EventChannel·BasicMessageChannel은 기본 명령에서 사실로 읽지 않고 한계로 집계합니다.
- `bridges --messages`와 `bridges --events`는 BasicMessageChannel의 `send` 호출과 EventChannel의 `receiveBroadcastStream` 호출을 다루는 선택 옵션이며 개발 소스만 대상으로 합니다(bridge-facts v2, `transport: "basic-message-channel"`/`"event-channel"`). 채널을 만들기만 한 코드를 send로 바꾸거나 MethodChannel 메서드를 지어내지 않으며, 동적 이름은 소스 표현식 그대로 남깁니다. `channelPrefix`는 AST로 증명한 후보 접두사일 뿐, 런타임 주소 전체나 인스턴스가 같다는 증명은 아닙니다. 두 옵션은 함께 쓸 수 없습니다. 형식은 [`doc/GRAPH-EXCHANGE.md`](doc/GRAPH-EXCHANGE.md)에 있습니다.
- `schema`는 persistence `relation-use` 사실(bridge-facts v1, `target: "persistence"`)을 출력합니다. isthmus는 이 사실로 Dart 코드와 [schemagraph](https://github.com/ictechgy/schemagraph)가 내보낸 SQL 카탈로그를 연결합니다. 읽는 대상은 sqflite의 SQL·테이블·컬럼 인자, sqlite3·postgres의 SQL 인자, drift의 `Table` 클래스·custom 쿼리·`.drift` 파일, floor의 `@Entity`·`@DatabaseView`·`@Query`, 대문자로 쓴 SQL 문자열 리터럴입니다. 수신자 타입은 해석하지 않으므로 `query`처럼 흔한 메서드 이름은 해당 패키지를 import한 파일에서만 셉니다. 리터럴이 아닌 SQL은 동적 사실로 남기고, Isar·Hive 같은 저장소와 지원하지 않는 SQL 패키지는 사실이 아니라 한계로 보고합니다. SQL 판독기는 kartograph·cartograph의 추출기를 옮긴 것이라 모든 생산자가 같은 SQL을 같은 방식으로 읽습니다.
- `routes --role client`는 package:http, dio, retrofit.dart, chopper 호출과 isthmus `http-wrappers` v1 파일에 선언한 래퍼 호출을 isthmus http `route-call` 사실(bridge-facts v1, `target: "http"`, `roles: ["client"]`)로 출력합니다. base URL은 각 라이브러리의 소스가 붙이는 방식 그대로 붙입니다. `symbol.usr`는 호출을 감싼 선언의 dartograph ID이며 `impact`와 같은 ID 공간입니다. 증명하지 못한 경로·동사·식별 정보는 동적 사실이나 한계로 남깁니다. 템플릿은 실제 라이브러리가 로컬 모의 서버에 보낸 요청과 일치하고, isthmus 공유 적합성 벡터를 101/101 통과합니다(`schema`가 실행하는 `sql-relations` 14건을 더하면 115/115). 자세한 내용은 [HTTP 경계](doc/HTTP-ROUTES.md)에 있습니다.
- `impact --format language-traversal`은 isthmus `trace`가 쓰는 `language-traversal` v1 문서를 출력합니다. 여러 root(예: `--roots-from`으로 넘긴 모든 `route-call` usr)를 한 번에 순회해, 선언마다 거기에 닿는 모든 root, 최단 경로 하나, root별 하한 근거 등급(`direct`, 재정의 멤버 디스패치를 거치면 `candidate`)을 싣습니다. `unresolvedCalls`는 싣지 않습니다. 모르는 root는 `root-not-found`로 표시하고 종료 코드 64로 끝납니다.

</details>

<details>
<summary>에이전트·MCP·에디터: <code>skill</code>, <code>setup</code>, <code>mcp</code>, VS Code, analysis 플러그인</summary>

- `skill`은 바로 붙여넣을 수 있는 스킬을 출력하거나 `--install <dir>`로 디렉터리에 설치합니다. 근거가 있는 답을 얻으려면 dartograph를 어떻게 써야 하는지 코딩 에이전트에게 알려 주는 스킬입니다.
- `setup`은 `claude`(기본)·`cursor`·`codex`·`opencode`용 에이전트 MCP 연동 설정을 출력하거나 `--install [<root>]`로 설치합니다(`--target <agent>`). Claude에는 Dart 파일을 편집한 뒤 영향 사전 점검을 실행하는 PostToolUse 훅(MCP 호출이 필요 없습니다)과, 그래프 질문을 dartograph 명령으로 안내하는 `CLAUDE.md`/`AGENTS.md` 관리 블록도 함께 씁니다. 기존 설정은 덮어쓰지 않고 병합하며, `--uninstall`은 dartograph 항목만 제거합니다.
- `dartograph mcp`는 stdio로 읽기 전용 도구 다섯 개를 제공합니다. 단일 진입점인 `dartograph_explore`와 `impact_query`, `dependency_query`, `verify_run`, `runtime_query`입니다. MCP 리소스(`dartograph://usage`·`skill`·`config`)와 프롬프트(`impact-precheck`·`dead-code-review`·`dependency-audit`·`duplication-review`)도 함께 제공합니다. 자세한 내용은 [`doc/MCP.md`](doc/MCP.md)에 있습니다.
- 빌드가 필요 없는 VS Code 확장이 [마켓플레이스](https://marketplace.visualstudio.com/items?itemName=ictechgy.dartograph)에 있습니다(소스: `editors/vscode/`). CLI를 실행해 `dead`·`deps`·`dup`·`impact`의 JSON 결과를 Problems 진단으로 보여 줍니다. 근거와 한계를 함께 표시하고 삭제 판정은 내리지 않습니다.
- pub.dev의 [`dartograph_analysis_plugin`](https://pub.dev/packages/dartograph_analysis_plugin)은 `dead`·`dup` 결과를 `dart analyze`와 IDE analysis server에 `dartograph_dead_code`·`dartograph_duplicate_block` 진단으로 표시하고 `dartograph:ignore` quick fix를 제공합니다.

</details>

<details>
<summary>CI와 큰 저장소: GitHub Action, <code>--incremental</code>, <code>--workspace</code>, <code>--record</code></summary>

- 재사용할 수 있는 composite 액션([`action.yml`](action.yml))으로 GitHub Actions에서 CLI를 실행할 수 있습니다. 게시된 릴리스(또는 체크아웃한 소스 경로)를 설치해 패키지를 분석하고 리포트 파일 하나를 씁니다(아래 예시). [`.github/workflows/impact-precheck.yml`](.github/workflows/impact-precheck.yml)은 액션 대신 CLI를 직접 실행하는 더 긴 예시로, PR 댓글, SARIF 업로드, 기본 브랜치 push에 대한 `--fail-on high` 게이트를 담고 있습니다. 액션과 CLI 릴리스를 모두 고정하세요. (릴리스 태그의) 커밋 SHA는 액션 자체를, `version`은 액션이 설치할 dartograph 릴리스를 고정합니다. `version`을 비워 두면 실행할 때마다 pub.dev의 최신 릴리스를 설치하고 액션이 notice를 남깁니다.
  ```yaml
  - uses: ictechgy/dartograph@<commit-sha> # v0.20.0
    with:
      version: 0.20.0
      command: dead
      args: --format sarif
      output-file: dead.sarif
  ```
- `--incremental <dir>`은 캐시한 분석 사실을 재사용해 CI의 재실행을 빠르게 합니다. `--incremental-user-cache`는 그 캐시를 프로젝트 밖의 사용자 캐시에 둡니다. 신뢰하지 않는 저장소에는 이 옵션을 쓰세요.
- `--workspace`는 pub workspace를 한꺼번에 분석하는 선택 옵션입니다. 루트 pubspec의 `workspace:`에 적힌 멤버를 함께 분석하고, `deps`는 패키지마다 자기 pubspec을 기준으로 점검합니다. 멤버 자신의 `workspace:`가 선언한 중첩 멤버는 함께 분석하지 않고 `workspace-members-not-indexed:`에 이름이나 개수로 알립니다.
- `--record <dir>`와 `history`는 실행 입력, 버전, 결과를 추가만 되는(append-only) 원장에 남깁니다.

</details>

## 왜 dartograph인가요

DCM(구 dart_code_metrics)은 Flutter 프로젝트의 미사용 코드와 파일을 찾아 주는 도구로, 2023년에 유료로 전환했습니다. 무료 티어는 **1인·50k LoC 이하**이고, 이 도구와 범위가 가장 가까운 선언 단위 미사용 코드 검사와 의존성 검사는 유료 플랜에 있습니다. 팀이 쓰거나 프로젝트가 크면 비용을 내야 합니다.

dartograph는 그 빈자리를 채웁니다. **상업적 사용을 포함해 영구 무료**이며 라이선스는 MIT입니다. Periphery가 상업화된 뒤 Swift에서 자매 프로젝트 [cartograph](https://github.com/ictechgy/cartograph)가 맡은 역할과 같습니다. 이름은 **Dart**와 cartograph를 합친 것입니다. 무료 대안들이 참조 검색, 린트, 파일 단위 그래프 같은 조각을 하나씩 다루기는 하지만, 심볼 단위 도달성과 그 근거, 변경 전 영향 분석, 런타임 입력 검증, 에이전트가 질의할 수 있는 MCP를 한 도구에 담은 것은 없습니다.

- 텍스트 검색이 아니라 Dart 팀의 공식 분석기 패키지인 `package:analyzer`를 기준으로 삼습니다.
- 미사용 코드, 미사용 파일, 순환 의존, 레이어 규칙, 아키텍처 지표가 모두 하나의 그래프에서 나옵니다.
- 모든 답에 근거가 붙습니다. dartograph는 삭제 판정을 내리지 않습니다.
- `query`와 `skill`은 처음부터 내장 기능이며, 코딩 에이전트가 쓰도록 설계했습니다.

## 분석 한계와 보장

모든 명령은 자기 결과에 적용되는 한계를 함께 출력합니다. 아래 항목에는 명령이 출력하는 한계 이름(`some-key:`)과 대응 방법을 적었습니다. 규칙마다의 세부 사례는 [변경 이력](CHANGELOG.ko.md)에 릴리스별로 기록돼 있습니다.

<details>
<summary>한계: 분석하는 파일의 범위</summary>

- **소스 디렉터리.** `lib/`, `bin/`, `example/`, `integration_test/`, `test/`만 분석합니다. `web/`, `tool/`, `hook/`, `benchmark/`, `test_driver/`에서만 쓰는 코드는 미도달로 보고합니다. 이 디렉터리에 패키지(또는 `--workspace` 멤버)의 Dart 파일이 있으면 `unanalyzed-directories:` 한계가 그 수를 알립니다. 그런 코드는 `retained_names`나 `retained_files`로 보존하세요.
- **`analyzer: exclude:`.** `analysis_options.yaml`(또는 거기서 include한 파일)이 제외한 파일은 분석하지 않습니다. 생성 파일은 예외로, 제외돼 있어도 분석하고 보존합니다. 제외된 파일에서만 쓰는 선언은 미도달로 보고하므로, `options-excluded-files:` 한계가 제외된 비생성 Dart 파일의 수와 처음 세 경로를 알립니다. include한 파일의 패턴 가운데 무엇이 적용되는지는 analyzer 버전에 따라 다릅니다. analyzer 14.6 이상(Dart 3.13 이상)은 모든 패턴을 include하는 쪽 `analysis_options.yaml` 기준으로 적용하고, analyzer 14.3–14.5는 include된 파일 기준으로 해석해 일부만 적용했습니다. 자기 `analysis_options.yaml`이 없는 패키지는 상위 디렉터리에서 가장 가까운 파일을 씁니다.
- **analyzer가 해석하지 못하는 경로.** 패키지의 `lib/` 아래에 있는 파일 중 경로에 유효한 퍼센트 이스케이프(`lib/src/a%20b.dart` 등)나 `#`, `?`, 역슬래시가 있는 파일은 그래프에 들어가지 않습니다. analyzer가 경로를 이스케이프하지 않고 `package:` URI를 만들어서, 그 URI로는 원래 파일을 다시 찾을 수 없기 때문입니다. 그런 파일에서만 쓰는 선언은 미도달로 보고하며, `unresolved-files:` 한계가 파일 수와 처음 세 경로를 알립니다.
- **SDK 버전.** `dart:` 라이브러리는 dartograph가 찾은 Dart SDK(설치 참고)로 해석합니다. 그 SDK가 분석하는 패키지(또는 `--workspace` 멤버)의 `environment.sdk` 하한보다 오래되면, 더 새로운 SDK 라이브러리와 언어 기능을 해석하지 못해 도달성이 불완전할 수 있습니다. 이때 `sdk-below-minimum:` 한계가 해당 패키지 수를 세고 각 pubspec을 하한과 함께 알립니다. 발견 항목과 종료 코드는 바뀌지 않습니다. `environment.sdk`가 없거나 하한이 없는 제약을 쓴 패키지는 비교하지 않습니다.
- **로컬 path 의존성**은 `dartograph.yaml`의 `source_packages`에 적어야 그래프에 들어갑니다. 선언한 패키지 루트는 프로젝트 안에 있어야 하고 `pubspec.yaml`과 `lib/`가 있어야 합니다. pub 캐시 전체를 훑지 않고, 프로젝트에 넣어 둔 생성 Pigeon/Dart 소스를 포함할 때 유용합니다.
- **조건부 import/export.** analyzer는 한 가지 구성만 해석합니다. 다른 구성의 라이브러리와 그 라이브러리가 import하는 모든 라이브러리는 `conditionalConfiguration` 루트로 보존하므로, 선택되지 않은 분기에서만 닿는 코드는 보고하지 않습니다. 그런 분기가 import하는 라이브러리 안의 무관한 선언도 함께 보존됩니다.
- **진입점.** 한 패키지에 `main` 함수가 여러 개 있을 수 있습니다. 기본적으로 `lib/`, `bin/`, `example/` 아래의 모든 `main`을 보존합니다. 실제 빌드 대상을 `dartograph.yaml`의 `entry_points`에 선언하면 그 파일들의 `main`만 보존합니다(템플릿은 `dartograph init`으로 만들 수 있습니다). `dartograph.yaml`이 잘못되면 분석 명령이 종료 코드 2로 끝나며, `Analysis failed: invalid dartograph.yaml: entry_points file does not exist: bin/cli.dart`처럼 무엇이 잘못됐는지 알려 줍니다.
- **심볼릭 링크.** 프로젝트 안의 심볼릭 링크는 analyzer처럼 따라가지만, 링크를 거쳐 닿는 디렉터리는 한 번만 읽습니다. 여러 링크 경로가 같은 디렉터리를 가리키면 이름순으로 첫 경로만 분석합니다. 디렉터리의 실제 위치와 그곳을 가리키는 링크 하나는 둘 다 분석하고, 링크 순환에는 들어가지 않습니다. 분석 명령과 `runtime`·`routes`·`bridges`·`schema`는 건너뛴 경로의 수를 `symlink-duplicate-directories:` 한계로 알리며, 그 경로 아래의 선언은 그래프에 없습니다.
- **읽을 수 없는 디렉터리.** 목록을 읽을 수 없는 디렉터리(권한 거부 등)는 실행 전체를 실패시키지 않고 건너뛰며, 그 아래 파일은 분석하지 않습니다. 건너뛴 경로의 수는 `unreadable-directories:` 한계로 알립니다. `bridges`와 `schema`는 패키지 루트 전체를 훑으므로, 그래프 명령이 열지 않는 `android/`나 `ios/Pods` 같은 곳의 잠긴 디렉터리도 셉니다. 패키지 루트 자체를 읽지 못하면 `Analysis failed: a file or directory could not be read (permission denied).`로 실패합니다.

</details>

<details>
<summary>한계: 선언을 모델링하고 보존하는 방식</summary>

- **문서 주석도 참조로 셉니다.** 문서 주석(`/// Replaces [LegacyParser].`)에서만 언급되는 선언은 보고하지 않으며, 그 언급은 `impact`·`query`·`cycles`에도 나타납니다.
- **문자열 route.** route table과 연결되지 않은 문자열 route는 한계로 보고하고 삭제 근거로 쓰지 않습니다.
- **생성 코드.** 소스보다 오래된 생성 코드는 한계로 보고하고, 생성된 선언 자체는 보수적으로 보존합니다. 생성된 선언이 루트이므로 그 선언이 쓰는 직접 작성한 선언도 함께 보존됩니다. 예를 들어 생성된 `_$UserFromJson`이 만드는 모델 클래스는 다른 곳에서 쓰지 않아도 보존됩니다. 생성 파일은 접미사로 알아봅니다: `.g.dart`, `.freezed.dart`, `.chopper.dart`, `.gr.dart`, `.mocks.dart`, `.mapper.dart`, `.gen.dart`, protobuf의 `.pb*.dart`. injectable의 `.config.dart`처럼 직접 작성한 파일에도 쓰는 접미사는 추측하지 않으므로, 그런 산출물은 `retained_files`로 보존하세요.
- **생성자.** 생성자(기본·named·factory)는 별도 정점이 아니라 소속 클래스로 모델링합니다. `Parser.fromJson(...)` 호출은 `Parser`로 가는 `call` 간선이고, 생성자 본문 안의 사용도 클래스의 것으로 봅니다. 생성자 ID로 질의하면 `notFound`가 나오고, 쓰이지 않는 생성자는 `dead`가 보고하지 않으며, 생성자를 바꿨을 때의 `impact`는 클래스 단위로 계산합니다. 같은 이유로 리다이렉트 factory(`factory S() = C;`)는 factory 본문의 `C()`처럼 `S`에서 `C`로 가는 `call` 간선입니다. 그래서 `S`가 타입으로만 쓰이고 그 factory를 아무도 부르지 않아도, `S`에 닿기만 하면 `C`도 도달한 것으로 봅니다.
- **typedef.** typedef는 그래프 정점이 아닙니다. typedef를 쓰는 코드는 별칭이 가리키는 타입의 선언을 참조하므로, `typedef Models = List<Model>`의 `Models`를 쓰는 곳이 있으면 `Model`도 도달한 것으로 봅니다. typedef로 질의하면 `notFound`가 나오고, 쓰이지 않는 typedef는 보고하지 않으며, 쓰이지 않는 typedef의 본문에서만 참조하는 선언은 미도달로 보고합니다. 대표 라이브러리가 export한 typedef는 그 대상을 공개 API로 보존합니다.
- **공개 API.** `lib/<package-name>.dart`가 export하는 공개 선언과 공개 멤버는 외부 소비자가 쓰는 API로 보존합니다. 공개 이름을 하나라도 export하는 이 대표 라이브러리 자체도 보존합니다. `src/` 파일을 다시 export하기만 하는 대표 라이브러리는 파일 발견 항목이 되지 않고, 대표 라이브러리가 import·export하는 라이브러리도 도달한 것으로 봅니다(`dead --explain`이 대표 라이브러리에서 시작하는 경로를 보여 줍니다). export한 선언은 소비자가 그 선언을 거쳐 닿는 같은 패키지의 선언(상위 타입과 그 공개 멤버, 공개 시그니처에 나오는 타입)도 고정점에 이를 때까지 함께 보존합니다. `--closed-app`은 이 보존을 모두 끕니다. `dartograph.yaml`, analyzer 플러그인 클래스, builder factory에 따른 보존은 먼저 적용되므로 `--closed-app`에서도 남습니다.
- **그 밖의 공개 라이브러리.** 게시할 수 있는 패키지(`publish_to: none`이 없는 패키지)에 `lib/testing.dart` 같은 다른 최상위 `lib/*.dart` 라이브러리가 있고, 그 안에 보존 루트가 아니어서 보고될 수 있는 공개 선언이나 공개 멤버가 있으면 `public-libraries:` 한계가 그 라이브러리를 셉니다. 대표 라이브러리에서 export하거나 `retained_files`로 보존하세요. annotation, `// dartograph:ignore`, `retained_names`는 이름이 적힌 선언만 보존하고 그 멤버는 보존하지 않습니다. `--workspace`에서는 멤버마다 자기 pubspec과 대표 라이브러리를 기준으로 셉니다.
- **재정의.** 상속받은 멤버를 재정의한 멤버(`@override` 유무와 관계없이)는 보존 루트입니다. 상속받은 getter·setter를 구현하는 인스턴스 필드(`@override final String message;`)도 마찬가지입니다. 상위 타입이나 프레임워크를 거쳐 디스패치되는 호출은 그래프 간선이 아니기 때문입니다. 상속만으로 상위 타입의 계약을 채우는 멤버(`class Both extends BaseImpl implements Contract {}`가 `BaseImpl`에서 받는 `perform()`)도 같은 방식으로 보존합니다. 그래서 `build()`를 재정의한 미사용 위젯처럼 이런 멤버 때문에만 살아 있는 클래스는 `dead`가 보고하지 않습니다. `dead --report-override-only`가 이런 선언을 info 심각도로 나열합니다. 자기 `toJson()` 때문에만 살아 있는 클래스도 함께 나열하는데, SDK의 JSON 인코더가 `toJson()`을 부르므로 `dead`가 보존하는 경우입니다.
- **동적 호출과 네이티브 동작**은 정적 그래프로 완전히 증명할 수 없습니다. `dynamic`이거나 해석되지 않은 수신자에 대한 메서드 호출, 속성 접근, 인덱스, 연산자, 함수 호출이 있으면 그 파일에 `source-unresolved-invocations`가 붙습니다. 그런 호출이 쓰는 멤버는 여전히 미도달로 보고될 수 있습니다.

</details>

<details>
<summary>한계: 브리지 사실</summary>

- `bridges`는 `package:flutter/services.dart`를 직접 import한 경우만 출처(provenance)로 인정합니다. Flutter services를 다시 export하는 배럴을 거친 사용은 사실에서 빼고 `flutter-services-reexports` 한계로 보고합니다.
- `bridges --events`는 정적으로 식별한 EventChannel의 `receiveBroadcastStream()` 호출을, 반환된 스트림을 쓰는지와 관계없이 `stream-listen` 사실로 기록합니다. 호출이 실행된다거나, 리스너가 붙는다거나, 구독이 활성 상태라거나, 이벤트를 받는다는 증명은 아닙니다.

</details>

<details>
<summary>한계: Git 조회</summary>

- Git 조회는 저장소가 설정한 명령을 실행하지 않으므로(보장 참고) git은 작업 트리의 원본 내용을 읽고 stat 캐시를 건드리지 않습니다. 그래서 `--since`와 `affected`는 시각만 바뀐 파일도 변경으로 세고, filter가 정규화하던 파일(Git LFS 등)도 git의 stat 캐시가 낡았으면 변경으로 셉니다. 신뢰하는 checkout이라면 먼저 `git status`를 실행해 stat 캐시를 갱신하세요.
- 부분 클론(promisor 원격이 있는 저장소)에서 Git 조회는 없는 객체를 가져오지 않습니다. 비교할 이력이 로컬에 없으면 `--since`와 `affected`가 종료 코드 2로 끝나므로, 그 이력을 먼저 받아 두세요.
- `impact --format language-traversal`은 저장소 명령을 실행하지 않고도 깨끗한 HEAD임을 확인할 수 있을 때만 `revision`을 기록합니다. stat이 낡은 filter 대상 파일은 수정된 것으로 읽히므로 `revision`을 생략합니다. git 서브모듈이 있는 패키지 루트도 서브모듈 안에서 git을 실행하지 않으므로 `revision`을 자동으로 기록하지 않으며, 문서에 `revision-unverified:` 한계가 붙습니다. 분석한 revision을 기록하려면 `--revision`을 지정하세요.

</details>

<details>
<summary>한계: 분석 캐시 키가 다루는 범위</summary>

- 캐시 키는 표준 소스 디렉터리를 다루며, `lib/build/` 같은 중첩 `build/`도 포함합니다. 패키지 루트의 `build/`와 소스 디렉터리 안에 있는 패키지의 `build/`만 빌드 산출물로 보고 건너뜁니다.
- 키 밖의 파일을 읽으면 결과를 캐시에 쓰지 않고, `cache-external-imports:` 한계가 그 파일 수를 알립니다. 상대 import나 `part`로 읽은 패키지 루트 밖의 파일, 숨김 디렉터리나 루트 `build` 디렉터리의 파일, 의존성이 다시 export하는 `file:` 라이브러리가 여기에 해당합니다.
- 키는 링크를 포함해 실제로 읽은 경로를 따라갑니다. 그래서 건너뛰는 디렉터리 안의 링크는 키에 든 파일을 가리켜도 키 밖입니다. 링크와 캐시에 관한 사례는 [문제 해결](doc/TROUBLESHOOTING.md)에 정리돼 있습니다.

</details>

<details>
<summary>보장: 캐시 안전성, 근거 생략 표시, Git 격리</summary>

- **캐시는 결과를 바꾸지 않습니다.** 분석 캐시는 분석 대상 프로젝트 밖의 OS 사용자 캐시(`~/Library/Caches`, `$XDG_CACHE_HOME`/`~/.cache`, `%LOCALAPPDATA%`) 아래 `dartograph/<project-root-hash>`에 둡니다. 프로젝트나 의존성의 내용, mtime, 패키지 해석, 적용되는 analysis options(`include:`로 닿는 모든 파일 포함), Dart SDK, `analyzer` 버전, 분석 revision 중 하나라도 바뀌면 무효화됩니다. 키에 들어가지 않는 입력은 두 가지로, Blaze 워크스페이스의 기본 옵션과 1 MiB를 넘는 옵션 파일 안의 `include:` 줄입니다. 캐시가 없거나 손상돼도 분석 시간만 더 듭니다.
- **사실 캐시는 조심해서 엽니다.** `--incremental-user-cache`는 파일별 사실 캐시를 같은 디렉터리(`incremental/`, `--workspace`에서는 `incremental-workspace/`)에 둡니다. 분석 대상 프로젝트 안을 가리키는 `--incremental <dir>`은 신뢰하는 저장소에만 쓰세요. 저장소가 그 자리에 위조한 사실을 커밋해 둘 수 있기 때문입니다. dartograph는 심볼릭 링크, FIFO, 소켓이거나 1 GiB를 넘는 사실 캐시 파일을 열지 않고, 사실을 다시 해석한 뒤 `incremental-cache-not-read:`를 보고합니다.
- **근거를 생략했다는 사실은 숨기지 않습니다.** 보존 루트가 20개를 넘는 발견 항목은 출력이 길어지지 않도록 전체 개수, 처음 20개, `retentionRootsTruncated: true`를 기록합니다.
- **Git 조회는 설정된 명령을 실행하지 않습니다.** `--since`, `affected`(와 MCP `since`), `impact --format language-traversal`의 깨끗한 HEAD `revision`, `--record` 원장의 commit 조회는 분석 대상 저장소나 사용자의 git 설정이 지정한 명령을 실행하지 않습니다. filter 드라이버(`clean`·`smudge`·`process`), `core.fsmonitor`, index 다시 쓰기(그에 따른 `post-index-change` 훅), 외부 diff와 textconv, 서브모듈 안의 git 실행, 부분 클론에서 promisor 원격의 객체 가져오기를 모두 막습니다. git에 건너뛰라고 지시할 수 없는 설정이 두 가지 있는데, 이름에 `=`가 들어 있거나 유효한 UTF-8이 아닌 filter 드라이버와 git 2.45 미만에서의 promisor 원격입니다. 이때는 조회를 멈춥니다. `--since`와 `affected`는 원인을 알리고 종료 코드 2로 끝나며, 순회 문서는 `revision`을 생략하고 `revision-unverified:` 한계를 붙이고, 원장 항목에는 commit이 들어가지 않습니다. 전체 목록은 [`SECURITY.md`](SECURITY.md)에 있습니다.

</details>

## 문서

저장소의 설계 문서는 한국어로 작성합니다.

| 문서 | 내용 |
|---|---|
| [`doc/PRD.md`](doc/PRD.md) | 무엇을, 누구를 위해, 어디까지 하고 무엇을 하지 않는지 |
| [`doc/PLAN.md`](doc/PLAN.md) | 단계별 계획 |
| [`doc/RESEARCH.md`](doc/RESEARCH.md) | 확인된 사실, 확인되지 않은 주장, 출처 |
| [`doc/DECISION-analyzer.md`](doc/DECISION-analyzer.md) | analyzer 버전, 정점 ID, 생성 코드, 캐시에 대한 결정 |
| [`doc/USAGE.md`](doc/USAGE.md) | 설치, 명령, 종료 코드, CI 사용법 |
| [`doc/GRAPH-EXCHANGE.md`](doc/GRAPH-EXCHANGE.md) | `bridges` bridge-facts JSON 생산자 스펙 — 필드, 조인 키, limitations |
| [`doc/MCP.md`](doc/MCP.md) | MCP 도구, 리소스, 프롬프트, 오류 코드 |
| [`doc/TROUBLESHOOTING.md`](doc/TROUBLESHOOTING.md) | 자주 만나는 실패와 해결 방법 |
| [`doc/COMPETITIVE-ANALYSIS.md`](doc/COMPETITIVE-ANALYSIS.md) | 대체재 조사와 배포된 갭 목록 |

## 기여와 보안

기여 절차는 [`CONTRIBUTING.md`](CONTRIBUTING.md), 취약점 제보는 [`SECURITY.md`](SECURITY.md)를 참고하세요. 릴리스별 변경 사항은 [`CHANGELOG.md`](CHANGELOG.md)(영어)와 [`CHANGELOG.ko.md`](CHANGELOG.ko.md)(한국어)에 있습니다.

## 라이선스

MIT. **상업적 사용을 포함해 영구 무료입니다.** 이 약속은 각주가 아니라 이 프로젝트의 기능입니다. 약속은 이 README의 첫 화면에 있고, 라이선스를 바꾸지 않겠다는 서약은 `doc/PRD.md`에 기록돼 있습니다.
