/// 그래프 밖의 실행 계약이나 사용자 지시 때문에 선언을 도달성 루트로
/// 보존하는 이유다.
///
/// 새 버전이 값을 더할 수 있다. 값을 모두 적은 `switch`는 그때 컴파일되지 않으므로
/// 여러 버전을 지원하는 코드는 `_` 분기를 둔다. 새 값은 기존 값의 `index`가 바뀌지
/// 않게 끝에 더하고 CHANGELOG에 소스 호환성 변경으로 적는다.
enum RetentionReason {
  /// 패키지의 `lib/`, `bin/`, `example/` 아래 실행 진입점이다.
  mainEntryPoint,

  /// 패키지의 대표 라이브러리가 외부 소비자에게 공개하는 선언과, 소비자가
  /// import하는 그 대표 라이브러리 자체다.
  publicApi,

  /// 프레임워크나 언어 런타임이 상위 계약을 통해 호출하는 재정의다.
  overrideContract,

  /// 테스트 또는 테스트 전용 API에서 시작하는 참조다.
  visibleForTesting,

  /// 생성 코드가 사용자 선언을 참조하는 출발점이다.
  generatedCode,

  /// VM이나 네이티브 코드가 이름으로 호출할 수 있다.
  vmEntryPoint,

  /// Flutter 플러그인 manifest가 등록 클래스를 이름으로 가리킨다.
  pluginEntryPoint,

  /// `// dartograph:ignore` 인라인 주석이 바로 위 선언의 보고 억제를 지시한다.
  inlineIgnore,

  /// JS 인터롭·네이티브 FFI binding annotation이 외부 런타임 호출 계약을 선언한다.
  externalBinding,

  /// build.yaml이 선언한 builder factory를 build_runner가 이름으로 호출한다.
  buildRunner,

  /// `dartograph.yaml`의 `retained_names`/`retained_files`가 이름·파일 glob으로
  /// 명시한 보존 루트다 — 인라인 `dartograph:ignore`의 설정 파일 판이다.
  configuredRetention,

  /// 현재 analyzer가 선택하지 않은 조건부 라이브러리와 그 의존 파일의 선언이다.
  conditionalConfiguration,

  /// `dart:convert`의 JSON 인코더가 이름으로 호출하는 `toJson()`이다. 그 dynamic
  /// 호출은 SDK 안에 있어 그래프 간선으로 보이지 않는다.
  jsonProtocol,
}

/// 담은 타입의 인스턴스가 있어야 실행되는 멤버의 보존 사유다.
const conditionalRetentionReasons = {
  RetentionReason.overrideContract,
  RetentionReason.jsonProtocol,
};
