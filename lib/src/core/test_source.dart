/// 실제 패키지 소유 경로를 먼저 떼어내 workspace와 단일 패키지의 범위를 맞춘다.
/// 일반 lib/test/ 같은 경로 조각은 테스트 디렉터리로 추측하지 않는다.
bool isTestSourceUri(
  String? source, {
  Iterable<String> packageRoots = const [],
}) {
  final relative = packageRelativeSourcePath(
    source,
    packageRoots: packageRoots,
  );
  return relative != null &&
      const [
        'test/',
        'integration_test/',
        'example/test/',
        'example/integration_test/',
      ].any(relative.startsWith);
}

/// `project:` [source]를 소유 패키지 기준 상대 경로로 바꾼다.
///
/// [packageRoots]는 스캔 루트 기준 패키지 디렉터리(`pkgs/a`)다. 가장 긴 소유
/// 경로를 뗀다. 소유 패키지가 없으면 스캔 루트 기준 경로 그대로다. `project:`
/// 소스가 아니면 null이다.
String? packageRelativeSourcePath(
  String? source, {
  Iterable<String> packageRoots = const [],
}) {
  if (source == null || !source.startsWith('project:')) return null;
  final relative = source.substring('project:'.length);
  var owner = '';
  for (final root in packageRoots) {
    if (root.length > owner.length && relative.startsWith('$root/')) {
      owner = root;
    }
  }
  return owner.isEmpty ? relative : relative.substring(owner.length + 1);
}
