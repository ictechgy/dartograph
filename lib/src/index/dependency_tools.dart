import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../core/config_source.dart';
import 'analysis_options_includes.dart';
import 'project_files.dart';

/// package config를 읽는 상한이다(색인의 package config 상한과 같다).
const _packageConfigSizeLimit = 16 * 1024 * 1024;

/// 선언 패키지가 `package:` import 없이도 사용되는 도구 계약을 제공하는지 본다.
///
/// 다섯 가지 근거를 확인한다 — 패키지 pubspec의 `executables`(CLI 도구)와
/// `flutter.fonts`·`flutter.assets`(자산 제공 패키지 — `cupertino_icons`처럼
/// Flutter가 패키지 이름으로 폰트·자산을 찾아 앱 소스에 import가 없다),
/// `build.yaml`의 `builders`·`post_process_builders`(build_runner 진입점),
/// analysis_options의 `include: package:<name>/`(lint 세트)와
/// `analyzer.plugins`(custom_lint 류 플러그인). 확인은 대상 저장소의
/// `.dart_tool/package_config.json`이 가리키는 의존 패키지 루트를 읽는다.
///
/// 반환값은 (tool-like으로 확인된 이름 집합, 관측 한계 문구 목록)이다.
/// package_config를 읽을 수 없으면 도구 인지를 건너뛰었다는 한계를 함께 담는다
/// — import가 전혀 해석되지 않는 상황에서의 미사용 발견은 근거가 약하다는 사실을
/// 숨기지 않는다.
({Set<String> toolLike, List<String> limitations}) detectToolLikeDependencies(
  String root,
  Set<String> declared,
) {
  final limitations = <String>[];
  if (declared.isEmpty) return (toolLike: const {}, limitations: limitations);
  // pub 워크스페이스 멤버는 자체 package_config를 두지 않는다 — 가장 가까운
  // 조상 설정이 pub이 실제로 쓰는 파일이다(멤버에서 잘못된 missing 보고 방지).
  final configFile =
      File(p.join(root, '.dart_tool', 'package_config.json')).existsSync()
      ? File(p.join(root, '.dart_tool', 'package_config.json'))
      : nearestPackageConfigFile(root);
  final toolLike = <String>{};
  final packageRoots = <String, String>{};
  if (configFile != null) {
    try {
      // 정규 파일만, 상한까지만 읽는다 — 장치·FIFO나 과도한 파일이 감사를
      // 멈추지 않고 아래 `package-config-unreadable` 한계가 된다.
      final document =
          (jsonDecode(
                    readBoundedFileSync(
                      configFile,
                      _packageConfigSizeLimit,
                      tooLargeMessage: 'package config exceeds the size limit',
                    ),
                  )
                  as Map)
              .cast<String, Object?>();
      final configUri = configFile.uri;
      for (final entry in document['packages']! as List<Object?>) {
        final map = (entry! as Map).cast<String, Object?>();
        final name = map['name'];
        final rootUri = map['rootUri'];
        if (name is! String || rootUri is! String) continue;
        if (!declared.contains(name)) continue;
        final resolved = configUri.resolveUri(Uri.parse(rootUri));
        if (resolved.scheme != 'file') continue;
        packageRoots[name] = resolved.toFilePath();
      }
    } on Object {
      limitations.add(
        'package-config-unreadable: dependency tool detection was skipped',
      );
      return (toolLike: toolLike, limitations: limitations);
    }
  } else {
    limitations.add(
      'package-config-missing: dependency tool detection was skipped; '
      'run dart pub get',
    );
    return (toolLike: toolLike, limitations: limitations);
  }
  // analysis_options의 lint 계약(include·analyzer.plugins)을 한 번만 읽는다.
  final optionsNames = _analysisOptionPackages(root);
  for (final name in declared) {
    if (optionsNames.contains(name)) {
      toolLike.add(name);
      continue;
    }
    final packageRoot = packageRoots[name];
    if (packageRoot == null) continue;
    final pubspec = File(p.join(packageRoot, 'pubspec.yaml'));
    try {
      final document = loadYaml(readConfigurationSync(pubspec));
      if (document is YamlMap) {
        final executables = document['executables'];
        if ((executables is YamlMap && executables.isNotEmpty) ||
            _shipsFlutterAssets(document)) {
          toolLike.add(name);
          continue;
        }
      }
    } on Object {
      // 의존 패키지 pubspec을 못 읽어도 감사는 계속한다 — build.yaml과
      // analysis_options 근거가 남아 있다.
    }
    final buildYaml = File(p.join(packageRoot, 'build.yaml'));
    try {
      if (buildYaml.existsSync()) {
        final build = loadYaml(readConfigurationSync(buildYaml));
        if (build is YamlMap &&
            ((build['builders'] is YamlMap &&
                    (build['builders']! as YamlMap).isNotEmpty) ||
                (build['post_process_builders'] is YamlMap &&
                    (build['post_process_builders']! as YamlMap).isNotEmpty))) {
          toolLike.add(name);
        }
      }
    } on Object {
      // 위와 같다 — 한 근거의 읽기 실패가 다른 근거를 가리지 않는다.
    }
  }
  return (toolLike: toolLike, limitations: limitations);
}

/// 패키지 pubspec이 Flutter 폰트나 자산을 선언하는지 본다.
///
/// 폰트·자산은 `fontPackage`·`package:` 인자나 자산 경로로 찾으므로 Dart import로
/// 드러나지 않는다. 비어 있지 않은 목록일 때만 계약으로 본다.
bool _shipsFlutterAssets(YamlMap pubspec) {
  final flutter = pubspec['flutter'];
  if (flutter is! YamlMap) return false;
  bool nonEmptyList(Object? value) => value is YamlList && value.isNotEmpty;
  return nonEmptyList(flutter['fonts']) || nonEmptyList(flutter['assets']);
}

/// [root] 패키지에 적용되는 analysis options가 선언한 `package:` include와
/// analyzer plugin 이름이다.
///
/// analyzer가 고르는 옵션 파일에서 출발한다 — 패키지에 자기 파일이 없으면 가장
/// 가까운 조상의 `analysis_options.yaml`이다(pub workspace 멤버가 루트 옵션을
/// 물려받는 표준 배치). 거기서 상대 경로·`file:` `include:`를 끝까지 따라가며
/// 만나는 모든 파일의 선언을 모은다. 패키지 루트의 파일 하나만 보면 루트 옵션이나
/// 공유 옵션 파일로만 쓰는 lint 패키지가 `unused-dev-dependency`로 보고된다.
/// `package:` include는 그 패키지를 쓴다는 선언일 뿐이라 안으로 따라가지 않는다 —
/// 따라가면 lint 세트가 다시 include하는 패키지까지 직접 쓴 것으로 센다.
Set<String> _analysisOptionPackages(String root) {
  final File? nearest;
  try {
    nearest = nearestAnalysisOptionsFile(root);
  } on Object {
    return const {};
  }
  if (nearest == null) return const {};
  final names = <String>{};
  final seen = <String>{};
  final pending = [nearest];
  while (pending.isNotEmpty) {
    final file = pending.removeLast();
    if (!seen.add(p.normalize(file.absolute.path))) continue;
    final Object? document;
    try {
      document = loadYaml(readConfigurationSync(file));
    } on Object {
      // 읽지 못한 파일은 건너뛴다 — 다른 파일의 근거는 남는다.
      continue;
    }
    if (document is! YamlMap) continue;
    names.addAll(_optionPackages(document));
    for (final include in _includeValues(document)) {
      if (include.startsWith('package:')) continue;
      try {
        pending.add(
          include.startsWith('file:')
              ? File.fromUri(Uri.parse(include))
              : File(p.normalize(p.join(file.parent.absolute.path, include))),
        );
      } on Object {
        // 풀 수 없는 include 값은 따라가지 않는다.
      }
    }
  }
  return names;
}

/// 옵션 문서의 `include:` 값들이다(문자열 하나 또는 목록).
List<String> _includeValues(YamlMap document) => switch (document['include']) {
  String single => [single],
  YamlList list => list.whereType<String>().toList(),
  _ => const <String>[],
};

/// 옵션 문서 하나가 선언한 `package:` include와 analyzer plugin 이름이다.
Set<String> _optionPackages(YamlMap document) {
  final names = <String>{};
  // include는 단일 URI 또는 URI 목록 둘 다 허용된다 — lint 세트 패키지는
  // `package:` import 없이 도구 계약으로만 쓰인다.
  for (final include in _includeValues(document)) {
    if (!include.startsWith('package:')) continue;
    final uri = Uri.tryParse(include);
    if (uri != null && uri.pathSegments.isNotEmpty) {
      names.add(uri.pathSegments.first);
    }
  }
  final analyzer = document['analyzer'];
  if (analyzer is YamlMap) {
    final plugins = analyzer['plugins'];
    if (plugins is YamlList) {
      for (final plugin in plugins) {
        if (plugin is String) names.add(plugin);
        if (plugin is YamlMap && plugin.keys.isNotEmpty) {
          names.add('${plugin.keys.first}');
        }
      }
    }
    if (plugins is String) names.add(plugins);
  }
  return names;
}
