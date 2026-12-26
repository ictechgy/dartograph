import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartograph/src/cli/analysis_git.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/hostile_git_support.dart';

/// `git config -z --name-only --list` 출력처럼 키마다 NUL로 끝낸다.
List<int> _listing(List<String> keys) =>
    utf8.encode([for (final key in keys) '$key\u0000'].join());

Matcher _refused(AnalysisGitRefusal refusal) => throwsA(
  isA<AnalysisGitException>().having(
    (exception) => exception.refusal,
    'refusal',
    refusal,
  ),
);

/// 스트림과 종료 코드를 시험이 정하는 프로세스다. 실제 파이프로는 읽기 오류를
/// 만들 수 없다.
final class _ScriptedProcess implements Process {
  _ScriptedProcess({required this.stdout, required this.stderr, int? exit}) {
    if (exit != null) _exit.complete(exit);
  }

  @override
  final Stream<List<int>> stdout;

  @override
  final Stream<List<int>> stderr;

  final _exit = Completer<int>();
  final signals = <ProcessSignal>[];

  @override
  Future<int> get exitCode => _exit.future;

  @override
  IOSink get stdin =>
      IOSink(StreamController<List<int>>()..stream.drain<void>());

  @override
  int get pid => 0;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    signals.add(signal);
    if (!_exit.isCompleted) _exit.complete(-15);
    return true;
  }
}

/// [chunks]를 낸 뒤 [failure]가 있으면 오류로, 없으면 정상으로 끝나는 스트림이다.
Stream<List<int>> _bytes(List<List<int>> chunks, {Object? failure}) async* {
  yield* Stream.fromIterable(chunks);
  if (failure != null) throw failure;
}

void main() {
  group('superviseAnalysisGit', () {
    const limits = AnalysisGitLimits(terminationGrace: Duration(seconds: 1));

    test('returns the bytes of a git whose streams end cleanly', () async {
      final process = _ScriptedProcess(
        stdout: _bytes([utf8.encode('a\n'), utf8.encode('b\n')]),
        stderr: _bytes([utf8.encode('warning\n')]),
        exit: 0,
      );

      final result = await superviseAnalysisGit(process, limits);

      expect(result.exitCode, 0);
      expect(utf8.decode(result.stdout), 'a\nb\n');
      expect(process.signals, isEmpty);
    });

    test('a stdout read error is not the end of the output', () async {
      // 종료 코드가 0이어도, 오류 앞까지 받은 경로 목록은 잘렸을 수 있다.
      final process = _ScriptedProcess(
        stdout: _bytes([
          utf8.encode('lib/a.dart\n'),
        ], failure: const FileSystemException('read failed')),
        stderr: _bytes(const []),
        exit: 0,
      );

      await expectLater(
        superviseAnalysisGit(process, limits),
        _refused(AnalysisGitRefusal.outputUnreadable),
      );
      expect(process.signals, [ProcessSignal.sigterm]);
    });

    test('a stderr read error stops a git that is still running', () async {
      final process = _ScriptedProcess(
        stdout: StreamController<List<int>>().stream,
        stderr: _bytes(
          const [],
          failure: const FileSystemException('read failed'),
        ),
      );

      await expectLater(
        superviseAnalysisGit(process, limits),
        _refused(AnalysisGitRefusal.outputUnreadable),
      );
      expect(process.signals, [ProcessSignal.sigterm]);
    });

    test('stderr is read up to its own limit', () async {
      final chunk = List<int>.filled(1024, 0x2e);
      Future<Object> run(int count) => superviseAnalysisGit(
        _ScriptedProcess(
          stdout: _bytes(const []),
          stderr: _bytes(List.filled(count, chunk)),
          exit: 0,
        ),
        const AnalysisGitLimits(
          stderrLimit: 4096,
          terminationGrace: Duration(seconds: 1),
        ),
      );

      // 상한까지는 버리고 계속 읽는다. 한 바이트라도 넘으면 끝낸다.
      expect(await run(4), isA<Object>());
      await expectLater(
        run(5),
        _refused(AnalysisGitRefusal.outputLimitExceeded),
      );
    });
  });

  group('parseFilterDriverNames', () {
    test('takes everything between filter. and the last key as the name', () {
      expect(
        parseFilterDriverNames(
          _listing([
            'core.bare',
            'filter.lfs.clean',
            'filter.lfs.smudge',
            'filter.lfs.process',
            'filter.lfs.required',
            'filter.evil.name.clean',
            'filter.My Driver.smudge',
            'filter..process',
          ]),
        ),
        // 정렬·중복 제거한다. 대소문자·공백·점·빈 이름을 그대로 둔다.
        ['', 'My Driver', 'evil.name', 'lfs'],
      );
    });

    test('ignores keys that do not name a driver command', () {
      expect(
        parseFilterDriverNames(
          _listing([
            'filter.clean',
            'filter.x.required',
            'filter.x.cleaner',
            'filterx.y.clean',
            'user.name',
          ]),
        ),
        isEmpty,
      );
    });

    test('ignores invalid UTF-8 in other sections', () {
      expect(
        parseFilterDriverNames([
          ...utf8.encode('user.'),
          0xff,
          ...utf8.encode('.name'),
          0,
        ]),
        isEmpty,
      );
    });

    for (final (label, key) in [
      ("'='", utf8.encode('filter.a=b.clean')),
      (
        'invalid UTF-8',
        [...utf8.encode('filter.'), 0xff, 0xfe, ...utf8.encode('.smudge')],
      ),
    ]) {
      test('refuses a driver name with $label', () {
        expect(
          () => parseFilterDriverNames([...key, 0]),
          _refused(AnalysisGitRefusal.unneutralizableFilterDriver),
        );
      });
    }
  });

  group('namesPromisorRemote', () {
    test('finds every key that makes git use a promisor remote', () {
      for (final key in [
        'extensions.partialclone',
        'remote.origin.promisor',
        'remote.a.b.partialclonefilter',
        // 서브섹션 없는 키도 git은 이름이 빈 promisor 원격으로 받는다.
        'remote.promisor',
      ]) {
        expect(
          namesPromisorRemote(_listing(['core.bare', key])),
          isTrue,
          reason: key,
        );
      }
    });

    test('ignores keys that do not make a promisor remote', () {
      expect(
        namesPromisorRemote(
          _listing([
            'remote.origin.url',
            'remote.origin.fetch',
            'remote.x.promisor.url',
            'remotes.x.promisor',
            'core.partialclonefilter',
            'extensions.partialclonex',
          ]),
        ),
        isFalse,
      );
    });
  });

  group('AnalysisGit.run', () {
    late Directory workspace;

    setUp(() async {
      workspace = await Directory.systemTemp.createTemp('analysis-git.');
    });
    tearDown(() => workspace.delete(recursive: true));

    test(
      'returns the exit code and raw stdout of the query',
      () async {
        final repository = await createHostileRepository(
          workspace,
          HostileGitSetting.committedAttributes,
        );

        final head = await AnalysisGit.run(repository.root, const [
          'rev-parse',
          'HEAD',
        ]);
        final missing = await AnalysisGit.run(repository.root, const [
          'rev-parse',
          '--verify',
          '--quiet',
          'refs/heads/missing',
        ]);

        expect(head.exitCode, 0);
        expect(utf8.decode(head.stdout), '${repository.head}\n');
        expect(head.partialClone, isFalse);
        expect(missing.exitCode, 1);
        expect(missing.stdout, isEmpty);
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );

    for (final transport in PromisorTransport.values) {
      test('does not fetch an object missing from a partial clone '
          '(${transport.name})', () async {
        final repository = await createPartialCloneRepository(
          workspace,
          transport,
          MissingObject.baseCommit,
        );

        final result = await AnalysisGit.run(repository.root, const [
          'rev-parse',
          '--verify',
          '--end-of-options',
          'base^{commit}',
        ]);

        expect(repository.commandRan, isFalse);
        expect(result.exitCode, isNot(0));
        expect(result.partialClone, isTrue);
      }, skip: partialCloneSkip);
    }

    test(
      'runs nothing in a partial clone when git cannot skip the fetch',
      () async {
        // 2.45 미만 git은 --no-lazy-fetch도 GIT_NO_LAZY_FETCH도 모른다.
        final oldGit = await createGitWithoutNoLazyFetch(workspace);
        final repository = await createPartialCloneRepository(
          workspace,
          PromisorTransport.uploadPack,
          MissingObject.baseCommit,
        );

        await expectLater(
          AnalysisGit.run(repository.root, const [
            'rev-parse',
            '--verify',
            '--end-of-options',
            'base^{commit}',
          ], executable: oldGit),
          _refused(AnalysisGitRefusal.unavoidableLazyFetch),
        );
        expect(repository.commandRan, isFalse);
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );

    test(
      'still runs with that git outside a partial clone',
      () async {
        final oldGit = await createGitWithoutNoLazyFetch(workspace);
        final repository = await createHostileRepository(
          workspace,
          HostileGitSetting.committedAttributes,
        );

        final head = await AnalysisGit.run(repository.root, const [
          'rev-parse',
          'HEAD',
        ], executable: oldGit);

        expect(head.exitCode, 0);
        expect(utf8.decode(head.stdout), '${repository.head}\n');
        expect(repository.commandRan, isFalse);
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );

    test(
      'runs nothing when the configuration cannot be read',
      () async {
        // 설정에 어떤 드라이버가 있는지 모르면 끌 수도 없다.
        final repository = await createHostileRepository(
          workspace,
          HostileGitSetting.committedAttributes,
        );
        File(
          p.join(repository.root, '.git', 'config'),
        ).writeAsStringSync('[filter\n', mode: FileMode.append);

        await expectLater(
          AnalysisGit.run(repository.root, const ['status', '--porcelain']),
          _refused(AnalysisGitRefusal.configurationUnreadable),
        );
        expect(repository.commandRan, isFalse);
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );

    test('ignores repository-selecting GIT_* variables of the parent', () {
      final environment = analysisGitEnvironment({
        'PATH': '/usr/bin',
        'HOME': '/home/me',
        'GIT_DIR': '/elsewhere/.git',
        'GIT_WORK_TREE': '/elsewhere',
        'GIT_INDEX_FILE': '/elsewhere/.git/index',
        'GIT_CONFIG_PARAMETERS': "'core.fsmonitor=evil'",
        'GIT_EXTERNAL_DIFF': 'evil',
        'git_ssh_command': 'evil',
        'GITHUB_TOKEN': 'kept: not a git variable',
      });

      expect(environment, {
        'PATH': '/usr/bin',
        'HOME': '/home/me',
        'GITHUB_TOKEN': 'kept: not a git variable',
        'GIT_NO_LAZY_FETCH': '1',
        'GIT_ALLOW_PROTOCOL': '',
        'GIT_TERMINAL_PROMPT': '0',
        'GIT_OPTIONAL_LOCKS': '0',
        'LC_ALL': 'C',
      });
    });

    test(
      'the child git sees the isolated environment and a closed stdin',
      () async {
        // 가짜 git이 자기 환경과 stdin을 그대로 돌려준다. 부모 테스트 프로세스의
        // 환경에는 PATH가 있으므로 상속 여부와 고정 값을 함께 본다.
        final probe = File(p.join(workspace.path, 'probe-git'))
          ..writeAsStringSync(
            '#!/bin/sh\n'
            'cat\n'
            'printf "%s|%s|%s|%s|%s|%s" "\${GIT_DIR-unset}" '
            '"\${GIT_ALLOW_PROTOCOL-unset}" "\$GIT_TERMINAL_PROMPT" '
            '"\$GIT_OPTIONAL_LOCKS" "\$GIT_NO_LAZY_FETCH" "\$LC_ALL"\n',
          );
        Process.runSync('chmod', ['+x', probe.path]);

        final result = await AnalysisGit.run(workspace.path, const [
          'status',
        ], executable: probe.path);

        expect(result.exitCode, 0);
        expect(utf8.decode(result.stdout), 'unset||0|0|1|C');
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );

    test(
      'stops a git that does not finish and reports the time limit',
      () async {
        final marker = File(p.join(workspace.path, 'survived'));
        final slow = File(p.join(workspace.path, 'slow-git'))
          ..writeAsStringSync(
            '#!/bin/sh\n'
            'sleep 30\n'
            'echo late > "${marker.path}"\n',
          );
        Process.runSync('chmod', ['+x', slow.path]);
        final watch = Stopwatch()..start();

        await expectLater(
          AnalysisGit.run(
            workspace.path,
            const ['status'],
            executable: slow.path,
            limits: const AnalysisGitLimits(
              timeout: Duration(milliseconds: 300),
              terminationGrace: Duration(seconds: 2),
            ),
          ),
          _refused(AnalysisGitRefusal.timedOut),
        );

        // 30초를 기다리지 않고, 자식도 살아남아 뒤늦게 쓰지 않는다.
        expect(watch.elapsed, lessThan(const Duration(seconds: 15)));
        expect(marker.existsSync(), isFalse);
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );

    test(
      'kills a git that ignores the termination signal',
      () async {
        final stubborn = File(p.join(workspace.path, 'stubborn-git'))
          ..writeAsStringSync(
            '#!/bin/sh\n'
            "trap '' TERM\n"
            'while :; do sleep 1; done\n',
          );
        Process.runSync('chmod', ['+x', stubborn.path]);
        final watch = Stopwatch()..start();

        await expectLater(
          AnalysisGit.run(
            workspace.path,
            const ['status'],
            executable: stubborn.path,
            limits: const AnalysisGitLimits(
              timeout: Duration(milliseconds: 300),
              terminationGrace: Duration(milliseconds: 500),
            ),
          ),
          _refused(AnalysisGitRefusal.timedOut),
        );
        expect(watch.elapsed, lessThan(const Duration(seconds: 15)));
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );

    test(
      'refuses output over the limit instead of returning a truncated list',
      () async {
        final loud = File(p.join(workspace.path, 'loud-git'))
          ..writeAsStringSync(
            '#!/bin/sh\n'
            'while :; do printf "%01024d" 0; done\n',
          );
        Process.runSync('chmod', ['+x', loud.path]);

        await expectLater(
          AnalysisGit.run(
            workspace.path,
            const ['status'],
            executable: loud.path,
            limits: const AnalysisGitLimits(stdoutLimit: 64 * 1024),
          ),
          _refused(AnalysisGitRefusal.outputLimitExceeded),
        );
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );

    test(
      'stops a git that writes to stderr without end',
      () async {
        final marker = File(p.join(workspace.path, 'survived'));
        final loud = File(p.join(workspace.path, 'loud-stderr-git'))
          ..writeAsStringSync(
            '#!/bin/sh\n'
            'i=0\n'
            'while [ \$i -lt 4096 ]; do\n'
            '  printf "%01024d" 0 >&2\n'
            '  i=\$((i+1))\n'
            'done\n'
            'sleep 30\n'
            'echo late > "${marker.path}"\n',
          );
        Process.runSync('chmod', ['+x', loud.path]);
        final watch = Stopwatch()..start();

        await expectLater(
          AnalysisGit.run(
            workspace.path,
            const ['status'],
            executable: loud.path,
            limits: const AnalysisGitLimits(stderrLimit: 64 * 1024),
          ),
          _refused(AnalysisGitRefusal.outputLimitExceeded),
        );

        // 제한 시간(2분)을 기다리지 않고 끝내고, 자식도 뒤늦게 쓰지 않는다.
        expect(watch.elapsed, lessThan(const Duration(seconds: 15)));
        expect(marker.existsSync(), isFalse);
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );

    test(
      'a foreign GIT_DIR of the parent cannot be observed by the query',
      () async {
        // 실제 git으로 확인한다: 자식 환경에 GIT_DIR가 남아 있으면 -C보다 먼저
        // 적용돼 다른 저장소의 HEAD가 나온다. 환경 구성은 순수 함수라, 부모에
        // GIT_DIR가 있던 것처럼 만든 환경으로 같은 git을 직접 띄워 대조한다.
        final repository = await createHostileRepository(
          workspace,
          HostileGitSetting.committedAttributes,
        );
        final foreign = Directory(p.join(workspace.path, 'foreign'))
          ..createSync();
        Future<String> git(
          List<String> arguments,
          Map<String, String> environment,
        ) async {
          final result = await Process.run(
            'git',
            arguments,
            environment: environment,
            includeParentEnvironment: false,
          );
          return '${result.stdout}'.trim();
        }

        final parent = {
          ...Platform.environment,
          'GIT_CONFIG_GLOBAL': '/dev/null',
          'GIT_CONFIG_NOSYSTEM': '1',
        };
        await git(['init', '-q', foreign.path], parent);
        await git([
          '-C',
          foreign.path,
          '-c',
          'user.name=t',
          '-c',
          'user.email=t@example.invalid',
          'commit',
          '-q',
          '--allow-empty',
          '-m',
          'foreign',
        ], parent);
        final foreignHead = await git([
          '-C',
          foreign.path,
          'rev-parse',
          'HEAD',
        ], parent);
        final hooked = {...parent, 'GIT_DIR': p.join(foreign.path, '.git')};

        // 대조군: 걸러 내지 않으면 다른 저장소가 읽힌다.
        expect(
          await git(['-C', repository.root, 'rev-parse', 'HEAD'], hooked),
          foreignHead,
        );
        expect(
          await git([
            '-C',
            repository.root,
            'rev-parse',
            'HEAD',
          ], analysisGitEnvironment(hooked)),
          repository.head,
        );
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );

    test(
      'runs nothing for a driver name that cannot be overridden',
      () async {
        final repository = await createRepositoryWithFilterName(
          workspace,
          'a=b'.codeUnits,
        );

        await expectLater(
          AnalysisGit.run(repository.root, const ['status', '--porcelain']),
          _refused(AnalysisGitRefusal.unneutralizableFilterDriver),
        );
        expect(repository.commandRan, isFalse);
      },
      skip: Platform.isWindows ? 'the fixture plants POSIX sh scripts' : false,
    );
  });
}
