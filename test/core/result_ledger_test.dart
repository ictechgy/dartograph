import 'dart:convert';
import 'dart:io';

import 'package:dartograph/src/core/config_source.dart';
import 'package:dartograph/src/core/result_ledger.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 검증 원장의 경계 계약이다 — append-only, 손상 복구, commit 필터.
void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('dartograph-ledger.');
  });
  tearDown(() => directory.delete(recursive: true));

  test('append and read round-trip preserves every field', () async {
    final ledger = ResultLedger(directory.path);
    await ledger.append(
      LedgerEntry(
        recordedAt: DateTime.utc(2026, 9, 16, 1, 2, 3),
        toolVersion: '9.9.9',
        command: 'dead',
        exitCode: 1,
        commit: 'a' * 40,
        inputs: {'format': 'json', 'since': 'origin/main'},
        failedItems: ['project:lib/a.dart::A'],
      ),
    );

    final result = await ledger.read();

    expect(result.isDamaged, isFalse);
    expect(result.entries, hasLength(1));
    final entry = result.entries.single;
    expect(entry.recordedAt, DateTime.utc(2026, 9, 16, 1, 2, 3));
    expect(entry.toolVersion, '9.9.9');
    expect(entry.command, 'dead');
    expect(entry.exitCode, 1);
    expect(entry.commit, 'a' * 40);
    expect(entry.inputs, {'format': 'json', 'since': 'origin/main'});
    expect(entry.failedItems, ['project:lib/a.dart::A']);
  });

  test('appending never rewrites existing lines', () async {
    final ledger = ResultLedger(directory.path);
    await ledger.append(_entry('dead'));
    final firstLine = await ledger.file.readAsString();

    await ledger.append(_entry('cycles'));
    final contents = await ledger.file.readAsString();

    expect(contents.startsWith(firstLine), isTrue);
    expect((await ledger.read()).entries.map((e) => e.command), [
      'dead',
      'cycles',
    ]);
  });

  test(
    'a truncated final line is skipped and does not swallow the next',
    () async {
      final ledger = ResultLedger(directory.path);
      await ledger.append(_entry('dead'));
      // 쓰기 중단을 흉내 낸다: 개행 없이 잘린 줄을 덧붙인다.
      final contents = await ledger.file.readAsString();
      await ledger.file.writeAsString('$contents{"command":"cyc');

      final damaged = await ledger.read();
      expect(damaged.isDamaged, isTrue);
      expect(damaged.skippedLines, 1);
      expect(damaged.entries.map((e) => e.command), ['dead']);

      // 다음 append는 개행을 먼저 넣어 새 항목을 온전한 줄로 쓴다.
      await ledger.append(_entry('rules'));
      final after = await ledger.read();
      expect(after.skippedLines, 1);
      expect(after.entries.map((e) => e.command), ['dead', 'rules']);
    },
  );

  test(
    'a final line cut inside a multibyte character is one skipped line',
    () async {
      final ledger = ResultLedger(directory.path);
      await ledger.append(_entry('dead'));
      // 한글 경로를 쓰던 중 전원이 끊긴 모양: '한'(ED 95 9C)의 앞 두 바이트만 남는다.
      await ledger.file.writeAsBytes([
        ...utf8.encode('{"command":"'),
        0xed,
        0x95,
      ], mode: FileMode.append);

      final damaged = await ledger.read();

      expect(damaged.skippedLines, 1);
      expect(damaged.entries.map((e) => e.command), ['dead']);
    },
  );

  test('invalid UTF-8 in the middle only loses its own line', () async {
    final ledger = ResultLedger(directory.path);
    await ledger.append(_entry('dead'));
    await ledger.file.writeAsBytes([0xff, 0xfe, 0x0a], mode: FileMode.append);
    await ledger.append(_entry('rules'));

    final damaged = await ledger.read();

    expect(damaged.skippedLines, 1);
    expect(damaged.entries.map((e) => e.command), ['dead', 'rules']);
  });

  test('a line over the byte limit is skipped without buffering it', () async {
    final ledger = ResultLedger(directory.path);
    await ledger.append(_entry('dead'));
    final sink = ledger.file.openWrite(mode: FileMode.append);
    // 상한의 두 배를 넘는 한 줄(개행으로 끝난다)과 그 뒤의 정상 항목.
    final block = List<int>.filled(64 * 1024, 0x78);
    for (var written = 0; written <= ledgerLineLimit * 2; written += 65536) {
      sink.add(block);
    }
    sink.add([0x0a]);
    await sink.close();
    await ledger.append(_entry('rules'));

    final damaged = await ledger.read();

    expect(damaged.skippedLines, 1);
    expect(damaged.entries.map((e) => e.command), ['dead', 'rules']);
  });

  test(
    'an entry over the line limit is shortened before it is written',
    () async {
      final ledger = ResultLedger(directory.path);
      final ids = [
        for (var index = 0; index < 20000; index++)
          'project:lib/src/generated/module_$index.dart::'
              'GeneratedDeclarationNumber$index',
      ];
      final entry = LedgerEntry(
        recordedAt: DateTime.utc(2026, 9, 16),
        toolVersion: '1.0.0',
        command: 'dead',
        exitCode: 1,
        failedItems: ids,
      );
      expect(
        utf8.encode(jsonEncode(entry.toJson())).length,
        greaterThan(ledgerLineLimit),
      );

      final written = await ledger.append(entry);
      await ledger.append(_entry('rules'));

      // 쓴 줄은 읽기 상한 안이고, 덜어 낸 수가 줄에 남는다.
      final lines = await ledger.file.readAsLines();
      expect(
        utf8.encode(lines.first).length,
        lessThanOrEqualTo(ledgerLineLimit),
      );
      expect(written.failedItemsOmitted, greaterThan(0));
      expect(
        written.failedItems.length + written.failedItemsOmitted,
        ids.length,
      );
      expect(written.failedItems, ids.sublist(0, written.failedItems.length));

      final read = await ledger.read();
      expect(read.skippedLines, 0);
      expect(read.entries.map((e) => e.command), ['dead', 'rules']);
      expect(read.entries.first.exitCode, 1);
      expect(read.entries.first.failedItems, written.failedItems);
      expect(read.entries.first.failedItemsOmitted, written.failedItemsOmitted);
    },
  );

  test('an entry within the limit is written as it is', () async {
    final ledger = ResultLedger(directory.path);
    final entry = LedgerEntry(
      recordedAt: DateTime.utc(2026, 9, 16),
      toolVersion: '1.0.0',
      command: 'dead',
      exitCode: 1,
      failedItems: const ['a', 'b'],
    );

    expect(identical(await ledger.append(entry), entry), isTrue);
    expect(
      await ledger.file.readAsString(),
      isNot(contains('failedItemsOmitted')),
    );
  });

  test(
    'an entry that cannot fit even without failed items is refused',
    () async {
      final ledger = ResultLedger(directory.path);
      await ledger.append(_entry('dead'));
      final before = await ledger.file.readAsBytes();
      final entry = LedgerEntry(
        recordedAt: DateTime.utc(2026, 9, 16),
        toolVersion: '1.0.0',
        command: 'dead',
        exitCode: 1,
        inputs: {'baseline': 'x' * (ledgerLineLimit + 1)},
        failedItems: const ['a'],
      );

      await expectLater(
        ledger.append(entry),
        throwsA(isA<LedgerLineLimitException>()),
      );
      expect(await ledger.file.readAsBytes(), before);
    },
  );

  test('an unterminated oversized tail counts as one skipped line', () async {
    final ledger = ResultLedger(directory.path);
    await ledger.append(_entry('dead'));
    await ledger.file.writeAsBytes(
      List<int>.filled(ledgerLineLimit + 1, 0x78),
      mode: FileMode.append,
    );

    final damaged = await ledger.read();

    expect(damaged.skippedLines, 1);
    expect(damaged.entries.map((e) => e.command), ['dead']);
  });

  test(
    'a ledger path that is not a regular file is refused before opening',
    () async {
      await Directory(directory.path).create(recursive: true);
      final ledger = ResultLedger(directory.path);
      final made = await Process.run('mkfifo', [ledger.file.path]);
      expect(made.exitCode, 0, reason: '${made.stderr}');

      // 쓰는 쪽이 없는 FIFO는 열면 영구 대기한다.
      await expectLater(
        ledger.read().timeout(const Duration(seconds: 10)),
        throwsA(isA<NonRegularFileException>()),
      );
    },
    skip: Platform.isWindows ? 'mkfifo is POSIX' : false,
  );

  test('the commit filter selects matching entries only', () async {
    final ledger = ResultLedger(directory.path);
    await ledger.append(_entry('dead', commit: 'a' * 40));
    await ledger.append(_entry('cycles', commit: 'b' * 40));

    expect(
      (await ledger.read(commit: 'b' * 40)).entries.map((e) => e.command),
      ['cycles'],
    );
    expect((await ledger.read(commit: 'c' * 40)).entries, isEmpty);
  });

  test('a missing ledger reads as empty without damage', () async {
    final result = await ResultLedger(p.join(directory.path, 'absent')).read();
    expect(result.entries, isEmpty);
    expect(result.isDamaged, isFalse);
  });

  test('inputs serialize in sorted key order', () {
    final entry = LedgerEntry(
      recordedAt: DateTime.utc(2026, 9, 16),
      toolVersion: '1.0.0',
      command: 'dead',
      exitCode: 0,
      inputs: {'since': 'origin/main', 'depth': '2', 'format': 'json'},
    );
    expect(
      jsonEncode(entry.toJson()),
      contains('"inputs":{"depth":"2","format":"json","since":"origin/main"}'),
    );
  });

  test('fromJson rejects malformed entries', () {
    expect(LedgerEntry.fromJson(null), isNull);
    expect(LedgerEntry.fromJson('x'), isNull);
    expect(LedgerEntry.fromJson({'command': 'dead'}), isNull);
    expect(
      LedgerEntry.fromJson({
        'command': 'dead',
        'exitCode': '1',
        'recordedAt': '2026-09-16T00:00:00.000Z',
      }),
      isNull,
    );
    expect(
      LedgerEntry.fromJson({
        'command': 'dead',
        'exitCode': 1,
        'recordedAt': 'nope',
      }),
      isNull,
    );

    final parsed = LedgerEntry.fromJson({
      'command': 'dead',
      'exitCode': 1,
      'recordedAt': '2026-09-16T00:00:00.000Z',
      'toolVersion': '1.0.0',
    });
    expect(parsed, isNotNull);
    expect(parsed!.inputs, isEmpty);
    expect(parsed.failedItems, isEmpty);
    expect(parsed.commit, isNull);
  });
}

LedgerEntry _entry(String command, {String? commit}) => LedgerEntry(
  recordedAt: DateTime.utc(2026, 9, 16),
  toolVersion: '1.0.0',
  command: command,
  exitCode: 0,
  commit: commit,
);
