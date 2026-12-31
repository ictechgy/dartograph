# impact의 에이전트용 압축 출력

Tier 2 · 2026-12-31 · 소유 저장소: dartograph · 같은 출력: [tsograph #70](https://github.com/ictechgy/tsograph/pull/70)

## 문제

에이전트가 `impact` 결과를 읽을 때 `json`과 `text`는 심볼마다 경로와 근거를 여러 줄로 싣고 한계 원문을 모두 붙여 문맥을
많이 쓴다. `--limit`으로 줄이면 도달 수는 남지만 심볼별 표시는 여전히 길다.

Tier 2인 이유는 `lib/src/cli/dartograph_cli.dart`가 최근 30일에 fix를 3건(#168, #170, #171) 받은 핫스팟이기 때문이다.
이 변경은 네 번째 결함 수정이 아니라 기능 추가다. 형식 해석이 이 파일에 있어 수정을 피할 수 없다.

## 불변식

1. `--format`을 주지 않은 `impact`는 `text`다. 기존 여섯 형식의 출력과 종료 코드는 바뀌지 않는다.
2. 영향 심볼 하나는 한 줄이다. 소스의 제어문자는 이스케이프하므로 줄을 늘리거나 위조하지 못한다.
3. 심볼 줄은 20줄, 또는 `--limit <n>`의 n줄을 넘지 않는다. 넘는 항목은 생략한 수로 알린다.
4. `reached`와 `depth`는 표시한 줄이 아니라 탐색 전체를 센다. `--depth`가 탐색을 자르면 `truncated:depth`를 붙인다.
5. 그래프에 없는 심볼이나 변경 파일은 `not-found:`로 알려 영향 0개와 구분한다. 미발견 심볼은 종료 코드 64다.
6. 한계가 있으면 그 수를 `unknown:` 줄로 알린다. 삭제 가능·안전 판정은 내지 않는다.

## 비목표

- `reach` 명령 추가. dartograph에는 없고, 의존 방향 순회는 `impact --format language-traversal`이 맡는다.
- 교환 JSON 스키마, `fixtures/isthmus_conformance` 벡터, MCP 도구, `impact --before`의 변경.

## 결정

- 렌더링은 `ImpactReporter`에 둔다. 핫스팟 파일에는 형식 이름, 표시 상한, 씨앗 정점과 소스 줄 전달만 더한다.
- 소스 줄은 `query --with-source`가 쓰는 읽기 함수를 다시 쓴다. 읽지 못하면 미리보기만 생략한다.
- 근거 이름은 `language-traversal`과 같다. 구현→계약 투영을 거친 경로는 `candidate`, 나머지는 `direct`다.

## 수용 기준

| 대상 | 확인 |
|---|---|
| 한 줄 출력, 20줄 경계와 생략 수, 근거 등급, 72자 미리보기 | `test/export/impact_reporter_test.dart` |
| CLI 출력, `--limit`, 미발견, 기본 형식 유지 | `test/cli/impact_cli_test.dart` |
| 컴파일한 실행 파일의 종료 코드 | `tool/verify-cli-contract.sh` |

## 복구

`agent` 형식만 지우면 된다. 다른 형식과 저장된 데이터는 이 형식에 의존하지 않는다.
