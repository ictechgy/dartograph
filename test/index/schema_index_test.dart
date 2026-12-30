import 'dart:io';

import 'package:dartograph/src/core/config_source.dart';
import 'package:dartograph/src/index/analyzer_graph_index.dart';
import 'package:dartograph/src/index/schema_index.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// `schema` persistence 생산자의 표면·게이트·한계 계약이다.
void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('schema-index.');
  });
  tearDown(() => root.delete(recursive: true));

  Future<void> write(String relative, String content) async {
    final file = File(p.join(root.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  /// 사실을 비교하기 쉬운 `channel[.method]@line` 문자열로 줄인다.
  List<String> summarize(SchemaIndexResult result) => [
    for (final fact in result.facts)
      '${fact['dynamic'] == true ? '~' : ''}${fact['channel']}'
          '${fact['method'] == null ? '' : '#${fact['method']}'}'
          '@${(fact['location']! as Map)['line']}',
  ];

  test('sqflite SQL·테이블·컬럼 인자를 읽는다', () async {
    await write('lib/repo.dart', r'''
import 'package:sqflite/sqflite.dart';

class Repo {
  Repo(this.db);
  final Database db;
  Future<void> load() async {
    await db.rawQuery('SELECT * FROM users u JOIN orders o ON o.uid = u.id');
    await db.query('users', columns: ['id', 'name', 'COUNT(*)']);
    await db.insert('audit_log', {'actor': 'me'});
    await db.update('users', {'name': 'x'}, where: 'id = ?');
    await db.delete('sessions');
    await db.execute('CREATE TABLE IF NOT EXISTS settings (k TEXT)');
  }
}
''');

    final result = await indexSchema(root.path);

    // 같은 위치의 사실은 channel 순으로 정렬된다.
    expect(summarize(result), [
      'orders@7',
      'users@7',
      'users@8',
      'users#id@8',
      'users#name@8',
      'audit_log@9',
      'audit_log#actor@9',
      'users@10',
      'users#name@10',
      'sessions@11',
      'settings@12',
    ]);
    expect(result.facts.first['symbol'], {
      'qualifiedName': 'Repo.load',
      'usr': 'project:lib/repo.dart::Repo.load',
    });
    expect(result.facts.first['location'], {
      'path': 'lib/repo.dart',
      'line': 7,
      'column': 23,
    });
    expect(result.facts.first['kind'], 'relation-use');
    expect(result.limitations, isEmpty);
  });

  test('흔한 메서드 이름은 import 게이트와 테이블 이름 모양이 있어야 사실이 된다', () async {
    await write('lib/no_import.dart', r'''
class Client {
  void query(String s) {}
  void run() {
    query('users');
    this.query('orders');
  }
}
''');
    await write('lib/with_import.dart', r'''
import 'package:sqflite/sqflite.dart';

void run(Database db, dynamic http, Map<String, int> counts) {
  http.delete('https://example.com/a b');
  counts.update('users', (v) => v + 1);
}
''');

    final result = await indexSchema(root.path);

    // import 없는 파일의 query는 다른 API다. 모양이 URL인 리터럴과 맵이 아닌
    // 두 번째 인자를 요구하지 않는 update 오판을 막는다.
    expect(summarize(result), ['users@5']);
    // `counts.update('users', fn)`은 sqflite update 모양(두 인자)이라 여전히
    // 관계로 읽힌다 — import 게이트 안의 남은 오탐 여지로 고정해 둔다.
    expect(
      result.facts.single['location'],
      containsPair('path', 'lib/with_import.dart'),
    );
  });

  test('구별되는 raw 메서드는 pubspec 의존성만으로도 게이트를 통과한다', () async {
    await write('pubspec.yaml', '''
name: app
dependencies:
  sqflite: any
''');
    await write('lib/helper.dart', r'''
import 'db.dart';

Future<void> run(Db db) async {
  await db.rawQuery('SELECT * FROM users');
  await db.query('orders');
}
''');

    final result = await indexSchema(root.path);

    // rawQuery는 이름 자체가 근거지만 흔한 query는 파일 import가 필요하다.
    expect(summarize(result), ['users@4']);
  });

  test('상수 SQL은 호출 위치에서 한 번만 사실이 되고 다른 함수의 지역 상수와 섞이지 않는다', () async {
    await write('lib/repo.dart', r"""
import 'package:sqflite/sqflite.dart';

const selectUsers = 'SELECT * FROM users';
const table = 'a';

void run(Database db, String name) {
  db.rawQuery(selectUsers);
  db.rawQuery('DELETE FROM $name WHERE id = 1');
  db.query(name);
}

void other() {
  const table = 'b';
}

void again(Database db) {
  db.query(table);
}
""");

    final result = await indexSchema(root.path);

    // again의 table은 어휘 범위상 최상위 상수다 — other의 지역 상수는 보이지 않는다.
    expect(summarize(result), [
      'users@7',
      "~'DELETE FROM \$name WHERE id = 1'@8",
      '~name@9',
      'a@17',
    ]);
    expect(result.facts[1]['channelPrefix'], 'DELETE FROM ');
    expect(
      result.limitations,
      contains(startsWith('dynamic-relation-names: 2 ')),
    );
  });

  test('테이블 이름은 사용 지점의 어휘 범위에서 가장 가까운 선언으로 푼다', () async {
    await write('lib/shadow.dart', r"""
import 'package:sqflite/sqflite.dart';

const table = 'users';

String get getter => 'orders';

void otherFunction() {
  const getter = 'users';
  print(getter);
}

void viaGetter(Database db) {
  db.query(getter);
}

void viaCatch(Database db) {
  try {
    throw 'orders';
  } on String catch (table) {
    db.query(table);
  }
}

void viaParameter(Database db, String table) {
  db.query(table);
}

void viaPattern(Database db, Object value) {
  if (value case String table) {
    db.query(table);
  }
  final (table, _) = ('orders', 1);
  db.query(table);
}

void viaLoop(Database db) {
  for (final table in ['orders', 'payments']) {
    db.query(table);
  }
}

void viaLocal(Database db) {
  const table = 'sessions';
  db.query(table);
}

void viaMutableLocal(Database db) {
  var table = 'sessions';
  table = 'orders';
  db.query(table);
}

void viaTopLevel(Database db) {
  db.query(table);
}
""");
    await write('lib/classes.dart', r"""
import 'package:sqflite/sqflite.dart';

class A {
  String get table => 'users';
  Future<void> q(Database db) => db.query(table);
}

class B {
  final table = 'orders';
  Future<void> q(Database db) => db.query(table);
}

class C {
  Future<void> q(Database db) => db.query(table);
}

enum Kind {
  table;

  Future<void> q(Database db) => db.query(table);
}
""");

    final result = await indexSchema(root.path);
    final byLine = {
      for (final fact in result.facts)
        '${(fact['location']! as Map)['path']}:'
                '${(fact['location']! as Map)['line']}':
            '${fact['dynamic'] == true ? '~' : ''}${fact['channel']}',
    };

    expect(byLine, {
      // 다른 클래스의 필드·선언이 없는 이름은 끌어오지 않는다.
      'lib/classes.dart:5': '~table',
      'lib/classes.dart:10': 'orders',
      'lib/classes.dart:14': '~table',
      'lib/classes.dart:20': '~table',
      // getter·catch 변수·매개변수·패턴 변수·루프 변수가 가리면 값을 모른다.
      'lib/shadow.dart:13': '~getter',
      'lib/shadow.dart:20': '~table',
      'lib/shadow.dart:25': '~table',
      'lib/shadow.dart:30': '~table',
      'lib/shadow.dart:33': '~table',
      'lib/shadow.dart:38': '~table',
      // 지역 상수는 그 함수 안에서만, 최상위 상수는 가려지지 않은 곳에서 쓴다.
      'lib/shadow.dart:44': 'sessions',
      'lib/shadow.dart:50': '~table',
      'lib/shadow.dart:54': 'users',
    });
    expect(
      result.limitations,
      contains(startsWith('dynamic-relation-names: 10 ')),
    );
  });

  group('인스턴스 필드의 테이블 이름', () {
    /// `선언.메서드` 이름별 채널이다(동적은 `~`).
    Future<Map<String, String>> channels() async {
      final result = await indexSchema(root.path);
      return {
        for (final fact in result.facts)
          '${(fact['symbol']! as Map)['qualifiedName']}':
              '${fact['dynamic'] == true ? '~' : ''}${fact['channel']}',
      };
    }

    test('하위 타입이 재정의하면 물려준 메서드의 값을 확정하지 않는다', () async {
      await write('lib/people.dart', r"""
import 'package:sqflite/sqflite.dart';

class People {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class Invoices extends People {
  @override
  String get table => 'invoices';
}

class Plain {
  final table = 'plain';
  Future<void> run(Database db) => db.query(table);
}

class PlainChild extends Plain {
  Future<void> more(Database db) => db.delete('sessions');
}

class Alone {
  final table = 'alone';
  Future<void> run(Database db) => db.query(table);
}

class Fixed {
  static const table = 'fixed';
  Future<void> run(Database db) => db.query(table);
}

class FixedChild extends Fixed {
  String get table => 'other';
}
""");

      expect(await channels(), {
        // Invoices 객체에서 People.run은 invoices를 읽는다.
        'People.run': '~table',
        // 재정의 없는 하위 타입, 하위 타입 없는 클래스, static 상수는 그대로다.
        'Plain.run': 'plain',
        'PlainChild.more': 'sessions',
        'Alone.run': 'alone',
        'Fixed.run': 'fixed',
      });
    });

    test('다른 파일·mixin·별칭·mixin 적용을 거친 재정의도 본다', () async {
      await write('lib/base.dart', r"""
import 'package:sqflite/sqflite.dart';

class Remote {
  final table = 'remote';
  Future<void> run(Database db) => db.query(table);
}

class Mixed {
  final table = 'mixed';
  Future<void> run(Database db) => db.query(table);
}

class Aliased {
  final table = 'aliased';
  Future<void> run(Database db) => db.query(table);
}

class Applied {
  final table = 'applied';
  Future<void> run(Database db) => db.query(table);
}

mixin Shared {
  final table = 'shared';
  Future<void> run(Database db) => db.query(table);
}

class Outside {
  final table = 'outside';
  Future<void> run(Database db) => db.query(table);
}
""");
      await write('lib/children.dart', r"""
import 'package:other/other.dart';

import 'base.dart' as base;

class RemoteChild extends base.Remote {
  @override
  String get table => 'elsewhere';
}

mixin Renamed {
  String get table => 'renamed';
}

// Renamed는 Mixed와 아무 관계가 없지만 MixedChild 안에서 Mixed.table을 덮는다.
class MixedChild extends base.Mixed with Renamed {}

typedef Alias = base.Aliased;

class AliasedChild extends Alias {
  @override
  final table = 'through_alias';
}

class AppliedChild = base.Applied with Renamed;

enum Kind with base.Shared {
  one;

  @override
  String get table => 'kinds';
}

// 프로젝트 밖 mixin의 멤버는 볼 수 없다.
class OutsideChild extends base.Outside with ExternalMixin {}
""");

      expect(await channels(), {
        'Remote.run': '~table',
        'Mixed.run': '~table',
        'Aliased.run': '~table',
        'Applied.run': '~table',
        'Shared.run': '~table',
        'Outside.run': '~table',
      });
    });

    test('별칭이나 접두사로 쓴 프로젝트 밖 mixin도 재정의할 수 있다', () async {
      await write('pubspec.yaml', 'name: app\n');
      await write('lib/base.dart', r"""
import 'package:sqflite/sqflite.dart';

class ByAlias {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class ByPrefix {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class ByChain {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class ByOtherFile {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class ByBarrel {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class Direct {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}
""");
      // 이름이 같은 프로젝트 선언이다. 아래 파일들은 이 파일을 import하지 않는다.
      await write('lib/local.dart', 'class External {}\n');
      await write('lib/alias.dart', r"""
import 'package:ext/ext.dart' as ext;

import 'base.dart';

typedef Renamed = ext.External;
typedef Again = Renamed;

class A extends ByAlias with Renamed {}

class C extends ByChain with Again {}
""");
      await write('lib/prefix.dart', r"""
import 'package:ext/ext.dart' as ext;

import 'base.dart';

// 같은 파일에 같은 이름의 선언이 있어도 접두사는 다른 패키지를 가리킨다.
class External {}

class B extends ByPrefix with ext.External {}
""");
      await write('lib/other_file.dart', r"""
import 'package:ext/ext.dart';

import 'base.dart';

class D extends ByOtherFile with External {}
""");
      await write('lib/barrel.dart', "export 'package:ext/ext.dart';\n");
      await write('lib/through_barrel.dart', r"""
import 'barrel.dart';
import 'base.dart';

class E extends ByBarrel with External {}
""");
      await write('lib/direct.dart', r"""
import 'package:ext/ext.dart';

import 'base.dart';

class F extends Direct with Unknown {}
""");

      expect(await channels(), {
        'ByAlias.run': '~table',
        'ByPrefix.run': '~table',
        'ByChain.run': '~table',
        'ByOtherFile.run': '~table',
        'ByBarrel.run': '~table',
        'Direct.run': '~table',
      });
    });

    test('상위 타입이 같은 이름을 이미 깔고 있어도 하위 타입의 새 적용은 본다', () async {
      await write('pubspec.yaml', 'name: app\n');
      await write('lib/a.dart', r"""
import 'package:ext/ext.dart' as ext;
import 'package:sqflite/sqflite.dart';

// 이름만 같은 프로젝트 선언이다. 아래 `ext.External`은 다른 패키지의 mixin이다.
class External {}

typedef Renamed = ext.External;

class OverLocal extends External {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class UnderLocal extends OverLocal with ext.External {}

class Applied extends Object with ext.External {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class AppliedAgain extends Applied with ext.External {}

class Aliased extends Object with Renamed {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class AliasedAgain extends Aliased with Renamed {}

class Deep extends Object with ext.External {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class Middle extends Deep {}

class DeepAgain extends Middle with ext.External {}

// 대조군: mixin이 필드를 선언한 타입 아래에만 있으면 필드가 이긴다.
class Once extends Object with ext.External {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class OnceChild extends Once {}

class AliasedOnce extends Object with Renamed {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class AliasedOnceChild extends AliasedOnce {}
""");

      expect(await channels(), {
        'OverLocal.run': '~table',
        'Applied.run': '~table',
        'Aliased.run': '~table',
        'Deep.run': '~table',
        'Once.run': 'people',
        'AliasedOnce.run': 'people',
      });
    });

    // 프로젝트 밖 상위 타입과 이름이 같은 프로젝트 선언이 하위 타입일 때다. 사례마다
    // 따로 스캔한다. `B().run(db)`는 mixin이 재정의한 `invoices`를 읽는다.
    const outsideSuper = <String, Map<String, String>>{
      '접두사로 쓴 상위 타입': {
        'lib/a.dart': r"""
import 'package:ext/ext.dart' as ext;
import 'package:sqflite/sqflite.dart';

class A extends ext.B {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class B extends A with ext.External {}
""",
      },
      '별칭을 거친 mixin': {
        'lib/a.dart': r"""
import 'package:ext/ext.dart' as ext;
import 'package:sqflite/sqflite.dart';

typedef Renamed = ext.External;

class A extends ext.B {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class B extends A with Renamed {}
""",
      },
      '접두사로 쓴 인터페이스와 mixin': {
        'lib/a.dart': r"""
import 'package:ext/ext.dart' as ext;
import 'package:sqflite/sqflite.dart';

class A extends Object with ext.M implements ext.B {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class M extends A with ext.External {}

class B extends A with ext.External {}
""",
      },
      '다른 파일에서 접두사 없이 쓴 상위 타입': {
        'lib/a.dart': r"""
import 'package:ext/ext.dart';
import 'package:sqflite/sqflite.dart';

class A extends B {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}
""",
        'lib/b.dart': r"""
import 'package:ext/ext.dart' as ext;

import 'a.dart';

class B extends A with ext.External {}
""",
      },
      '프로젝트 밖 상위 타입을 거친 긴 사슬': {
        'lib/a.dart': r"""
import 'package:ext/ext.dart' as ext;
import 'package:sqflite/sqflite.dart';

class Root extends ext.B {}

class A extends Root {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class Middle extends A {}

class B extends Middle with ext.External {}
""",
      },
    };
    for (final MapEntry(key: name, value: files) in outsideSuper.entries) {
      test('프로젝트 밖 상위 타입과 이름이 같은 하위 타입의 mixin도 본다: $name', () async {
        await write('pubspec.yaml', 'name: app\n');
        for (final MapEntry(key: path, value: content) in files.entries) {
          await write(path, content);
        }
        expect(await channels(), {'A.run': '~table'});
      });
    }

    test('프로젝트의 상위 타입이 적용한 mixin은 여전히 필드 아래다', () async {
      await write('pubspec.yaml', 'name: app\n');
      await write('lib/a.dart', r"""
import 'package:ext/ext.dart' as ext;
import 'package:sqflite/sqflite.dart';

class Root extends ext.B with ext.External {}

class A extends Root {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class Child extends A {}
""");

      expect(await channels(), {'A.run': 'people'});
    });

    test('프로젝트의 선언으로 풀리는 mixin은 그 멤버만 본다', () async {
      await write('pubspec.yaml', 'name: app\n');
      await write('lib/base.dart', r"""
import 'package:sqflite/sqflite.dart';

class SameFile {
  final table = 'same_file';
  Future<void> run(Database db) => db.query(table);
}

mixin Local {}

class SameFileChild extends SameFile with Local {}

class Imported {
  final table = 'imported';
  Future<void> run(Database db) => db.query(table);
}

class Prefixed {
  final table = 'prefixed';
  Future<void> run(Database db) => db.query(table);
}

class Exported {
  final table = 'exported';
  Future<void> run(Database db) => db.query(table);
}

class InPart {
  final table = 'in_part';
  Future<void> run(Database db) => db.query(table);
}

class Hidden {
  final table = 'hidden';
  Future<void> run(Database db) => db.query(table);
}
""");
      await write('lib/mixins.dart', r"""
mixin Logging {
  void log() {}
}
""");
      await write('lib/barrel.dart', "export 'src/deep.dart' show Deep;\n");
      await write('lib/src/deep.dart', 'mixin Deep {}\nmixin Kept {}\n');
      await write('lib/children.dart', r"""
import 'package:app/mixins.dart';
import 'package:flutter/widgets.dart';

import 'barrel.dart';
import 'base.dart';
import 'mixins.dart' as m;

part 'children_part.dart';

mixin Sibling {}

typedef Renamed = m.Logging;

class ImportedChild extends Imported with Logging {}

class PrefixedChild extends Prefixed with m.Logging, Renamed {}

class ExportedChild extends Exported with Deep {}

// barrel이 `show Deep`으로 가린 이름은 어디서 오는지 모른다.
class HiddenChild extends Hidden with Kept {}
""");
      await write('lib/children_part.dart', r"""
part of 'children.dart';

class InPartChild extends InPart with Sibling, Logging {}
""");

      expect(await channels(), {
        'SameFile.run': 'same_file',
        'Imported.run': 'imported',
        'Prefixed.run': 'prefixed',
        'Exported.run': 'exported',
        'InPart.run': 'in_part',
        'Hidden.run': '~table',
      });
    });

    test('이름이 같은 두 선언은 선언한 파일로 가른다', () async {
      await write('lib/a.dart', r"""
import 'package:sqflite/sqflite.dart';

class Dao {
  final table = 'first';
  Future<void> run(Database db) => db.query(table);
}
""");
      await write('lib/b.dart', r"""
import 'package:sqflite/sqflite.dart';

class Dao {
  final table = 'second';
  Future<void> other(Database db) => db.query(table);
}

class Child extends Dao {}
""");

      // `Child`는 같은 파일의 `Dao`를 잇고 재정의하지 않는다.
      expect(await channels(), {'Dao.run': 'first', 'Dao.other': 'second'});
    });

    test('이름이 같은 두 선언 중 재정의된 쪽만 확정하지 않는다', () async {
      await write('lib/a.dart', r"""
import 'package:sqflite/sqflite.dart';

class Dao {
  final table = 'first';
  Future<void> run(Database db) => db.query(table);
}
""");
      await write('lib/b.dart', r"""
import 'package:sqflite/sqflite.dart';

class Dao {
  final table = 'second';
  Future<void> other(Database db) => db.query(table);
}

class Child extends Dao {
  @override
  final table = 'child';
}
""");

      expect(await channels(), {'Dao.run': 'first', 'Dao.other': '~table'});
    });

    test('풀지 못한 참조는 이름이 같은 선언 모두의 하위 타입일 수 있다', () async {
      await write('pubspec.yaml', 'name: app\n');
      await write('lib/a.dart', r"""
import 'package:sqflite/sqflite.dart';

class Dao {
  final table = 'first';
  Future<void> run(Database db) => db.query(table);
}
""");
      await write('lib/b.dart', r"""
import 'package:sqflite/sqflite.dart';

class Dao {
  final table = 'second';
  Future<void> other(Database db) => db.query(table);
}
""");
      // 다른 패키지를 거쳐 온 `Dao`가 어느 선언인지 구문만으로는 모른다.
      await write('lib/c.dart', r"""
import 'package:other/other.dart';

class Child extends Dao {
  @override
  final table = 'child';
}
""");

      expect(await channels(), {'Dao.run': '~table', 'Dao.other': '~table'});
    });

    const sameName = <String, Map<String, String>>{
      '다른 파일의 같은 이름 선언이 하위 타입을 잇는다': {
        'lib/one.dart': r"""
import 'package:ext/ext.dart' as ext;
import 'package:sqflite/sqflite.dart';

class Mid {}

class A extends Mid {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class B extends A with ext.External {}
""",
        'lib/two.dart': r"""
import 'one.dart' as base;

class Mid extends base.B {}
""",
      },
      '다른 파일의 같은 이름 선언이 프로젝트 밖 타입을 잇는다': {
        'lib/one.dart': r"""
import 'package:ext/ext.dart' as ext;
import 'package:sqflite/sqflite.dart';

class Mid {}

class A extends Mid {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}

class B extends A with ext.External {}
""",
        'lib/two.dart': r"""
import 'package:ext/base.dart' as base;

class Mid extends base.B {}
""",
      },
      '상위 타입과 이름이 같은 하위 타입이 재정의한다': {
        'lib/base.dart': r"""
import 'package:sqflite/sqflite.dart';

class A {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}
""",
        'lib/sub.dart': r"""
import 'base.dart' as base;

class A extends base.A {
  @override
  final table = 'invoices';
}
""",
      },
      '상위 타입과 이름이 같은 하위 타입이 재수출을 거쳐 재정의한다': {
        'lib/base.dart': r"""
import 'package:sqflite/sqflite.dart';

class A {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}
""",
        'lib/barrel.dart': "export 'base.dart';\n",
        'lib/sub.dart': r"""
import 'package:app/barrel.dart' as base;

class A extends base.A {
  @override
  final table = 'invoices';
}
""",
      },
      '상위 타입과 이름이 같은 하위 타입이 프로젝트 밖 mixin을 쓴다': {
        'lib/base.dart': r"""
import 'package:sqflite/sqflite.dart';

class A {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}
""",
        'lib/sub.dart': r"""
import 'package:ext/ext.dart' as ext;

import 'base.dart' as base;

class A extends base.A with ext.External {}
""",
      },
      '호스트에 선언한 타입을 part가 잇는다': {
        'lib/host.dart': r"""
import 'package:sqflite/sqflite.dart';

part 'piece.dart';

class A {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}
""",
        'lib/piece.dart': r"""
part of 'host.dart';

class Child extends A {
  @override
  final table = 'invoices';
}
""",
        // 이름만 같은 다른 라이브러리의 선언이다.
        'lib/other.dart': 'class A {}\n',
      },
    };
    for (final MapEntry(key: name, value: files) in sameName.entries) {
      test('선언은 파일과 이름으로 가린다: $name', () async {
        await write('pubspec.yaml', 'name: app\n');
        for (final MapEntry(key: path, value: content) in files.entries) {
          await write(path, content);
        }
        expect(await channels(), {'A.run': '~table'});
      });
    }

    for (final (uri, path) in const [
      ('piece.dart', 'piece.dart'),
      ('모델.dart', '모델.dart'),
      ('child part.dart', 'child part.dart'),
      ('child%20part.dart', 'child part.dart'),
    ]) {
      test('part의 private 재정의는 파일 이름과 무관하게 본다: $uri', () async {
        await write('pubspec.yaml', 'name: app\n');
        await write('lib/host.dart', """
import 'package:sqflite/sqflite.dart';

part '$uri';

class A {
  final _table = 'people';
  Future<void> run(Database db) => db.query(_table);
}
""");
        await write('lib/$path', r"""
part of 'host.dart';

class Child extends A {
  @override
  final _table = 'invoices';
}
""");
        expect(await channels(), {'A.run': '~_table'});
      });
    }

    test('다른 라이브러리의 같은 이름 private 멤버는 재정의가 아니다', () async {
      await write('pubspec.yaml', 'name: app\n');
      await write('lib/host.dart', r"""
import 'package:sqflite/sqflite.dart';

class A {
  final _table = 'people';
  Future<void> run(Database db) => db.query(_table);
}
""");
      await write('lib/모델.dart', r"""
import 'host.dart';

class Child extends A {
  final _table = 'invoices';
}
""");
      expect(await channels(), {'A.run': 'people'});
    });

    test('프로젝트 밖의 같은 이름 타입을 이은 선언은 자기 필드를 그대로 읽는다', () async {
      await write('pubspec.yaml', 'name: app\n');
      await write('lib/a.dart', r"""
import 'package:ext/ext.dart' as ext;
import 'package:sqflite/sqflite.dart';

class A extends ext.A {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}
""");

      expect(await channels(), {'A.run': 'people'});
    });

    test('하위 타입이 없는 같은 이름 선언은 서로 영향을 주지 않는다', () async {
      await write('pubspec.yaml', 'name: app\n');
      await write('lib/base.dart', r"""
import 'package:sqflite/sqflite.dart';

class A {
  final table = 'people';
  Future<void> run(Database db) => db.query(table);
}
""");
      // 이름만 같은 다른 선언이다 — `base.dart`의 `A`를 잇지 않는다.
      await write('lib/other.dart', r"""
import 'package:sqflite/sqflite.dart';

class Unrelated {}

class A extends Unrelated {
  final table = 'invoices';
  Future<void> other(Database db) => db.query(table);
}
""");

      expect(await channels(), {'A.run': 'people', 'A.other': 'invoices'});
    });

    test('같은 파일의 최상위 상수는 물려받은 getter보다 먼저 잡힌다', () async {
      // Dart의 식별자 찾기는 어휘 범위가 먼저다. 클래스 범위에는 직접 선언한
      // 멤버만 있어서, 아래 Child.run의 `table`은 `this.table`이 아니라 최상위
      // 상수다(실행하면 users가 나온다).
      await write('lib/lexical.dart', r"""
import 'package:sqflite/sqflite.dart';

const table = 'users';

class Base {
  String get table => 'orders';
  Future<void> own(Database db) => db.query(table);
}

class Child extends Base {
  Future<void> run(Database db) => db.query(table);
}

mixin Named {
  String get table => 'mixed';
}

class WithMixin with Named {
  Future<void> run(Database db) => db.query(table);
}
""");

      expect(await channels(), {
        'Base.own': '~table',
        'Child.run': 'users',
        'WithMixin.run': 'users',
      });
    });
  });

  test('컬럼 이름은 원문 그대로, 관계 이름만 세그먼트를 escape한다', () async {
    await write('lib/entities.dart', r"""
import 'package:drift/drift.dart';
import 'package:floor/floor.dart';

@Entity(tableName: 'a.b%')
class Odd {
  @ColumnInfo(name: 'a.b%')
  final String dotted;
  @ColumnInfo(name: 'price%C3%A4')
  final String encoded;
  @ColumnInfo(name: 'bad\u0001name')
  final String control;
  Odd(this.dotted, this.encoded, this.control);
}

class Totals extends Table {
  @override
  String get tableName => 'totals.v1';
  IntColumn get total => integer().named('total.%')();
  TextColumn get label => text().named('label%2E')();
}
""");

    final result = await indexSchema(root.path);

    expect(summarize(result), [
      'a%2Eb%25@4',
      'a%2Eb%25#a.b%@7',
      'a%2Eb%25#price%C3%A4@9',
      'totals%2Ev1@15',
      'totals%2Ev1#total.%@18',
      'totals%2Ev1#label%2E@19',
    ]);
    expect(result.limitations, [startsWith('invalid-relation-names: 1 ')]);
  });

  test('sqlite3·postgres·drift custom 쿼리의 SQL 인자를 읽는다', () async {
    await write('lib/sqlite.dart', r'''
import 'package:sqlite3/sqlite3.dart';

void run(Database db) {
  db.execute('INSERT INTO events (id) VALUES (1)');
  db.select('SELECT * FROM events');
}
''');
    await write('lib/pg.dart', r'''
import 'package:postgres/postgres.dart';

Future<void> run(Connection conn) async {
  await conn.execute(Sql.named('SELECT * FROM accounts WHERE id = @id'));
  await conn.execute('TRUNCATE ledger');
}
''');
    await write('lib/db.dart', r'''
import 'package:drift/drift.dart';

abstract class AppDb {
  Future<void> wipe() => customStatement('DELETE FROM todo_items');
  Future<void> customStatement(String sql);
}
''');

    final result = await indexSchema(root.path);

    expect(summarize(result), [
      'todo_items@4',
      'accounts@4',
      'ledger@5',
      'events@4',
      'events@5',
    ]);
  });

  test('drift Table은 재정의 이름·snake_case·named 컬럼을 싣는다', () async {
    await write('lib/tables.dart', r'''
import 'package:drift/drift.dart';

class TodoItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text().named('headline')();
  late final isDone = boolean()();
  Set<Column> get primaryKey => {id};
}

class Categories extends Table {
  @override
  String get tableName => 'category_table';
  IntColumn get parentId => integer()();
}

class HTTPLogs extends Table {
  IntColumn get id => integer()();
}
''');

    final result = await indexSchema(root.path);

    expect(summarize(result), [
      'todo_items@3',
      'todo_items#id@4',
      'todo_items#headline@5',
      'todo_items#is_done@6',
      'category_table@10',
      'category_table#parent_id@13',
      '~HTTPLogs@16',
    ]);
    // 선언 사실은 테이블 클래스·컬럼 getter·필드 자신이 주인이다.
    expect(
      [for (final fact in result.facts) (fact['symbol']! as Map)['usr']],
      [
        'project:lib/tables.dart::TodoItems',
        'project:lib/tables.dart::TodoItems.id',
        'project:lib/tables.dart::TodoItems.title',
        'project:lib/tables.dart::TodoItems.isDone',
        'project:lib/tables.dart::Categories',
        'project:lib/tables.dart::Categories.parentId',
        'project:lib/tables.dart::HTTPLogs',
      ],
    );
    expect(
      result.limitations,
      contains(startsWith('drift-name-derivation-unverified: 1 ')),
    );
  });

  test('build.yaml이 drift 명명 규칙을 바꾸면 파생 이름을 싣지 않는다', () async {
    await write('build.yaml', '''
targets:
  \$default:
    builders:
      drift_dev:
        options:
          case_from_dart_to_sql: preserve
''');
    await write('lib/tables.dart', r'''
import 'package:drift/drift.dart';

class TodoItems extends Table {
  IntColumn get id => integer().named('id')();
  IntColumn get createdAt => integer()();
}
''');

    final result = await indexSchema(root.path);

    // 테이블 이름을 모르면 컬럼 귀속도 불확실하다 — 동적 테이블 사실 하나만 남는다.
    expect(summarize(result), ['~TodoItems@3']);
    expect(
      result.limitations,
      contains(contains('build.yaml sets case_from_dart_to_sql to preserve')),
    );
  });

  test('읽지 못한 build.yaml은 schema를 멈추지 않고 drift 파생만 뺀다', () async {
    await write('lib/tables.dart', r'''
import 'package:drift/drift.dart';

class TodoItems extends Table {
  IntColumn get id => integer().named('id')();
  IntColumn get createdAt => integer()();
}
''');
    final build = File(p.join(root.path, 'build.yaml'));
    // UTF-8이 아닌 바이트와 설정 상한(1 MiB)을 넘는 문서다. graph 색인은 같은
    // 파일을 build-yaml-unparsed 한계로 낮추는데 schema만 종료 2가 됐다.
    final unreadable = [
      [0xFF, 0xFE, ...'targets: {}\n'.codeUnits],
      '# ${'x' * configurationSizeLimit}\n'.codeUnits,
    ];
    for (final bytes in unreadable) {
      await build.writeAsBytes(bytes);

      final result = await indexSchema(root.path);

      expect(summarize(result), ['~TodoItems@3']);
      expect(
        result.limitations,
        contains(contains('(build.yaml could not be parsed)')),
      );
    }
  });

  test(
    'build.yaml 별칭은 공유 노드를 한 번만 훑고 별칭 안의 키도 찾는다',
    () async {
      await write('lib/tables.dart', r'''
import 'package:drift/drift.dart';

class TodoItems extends Table {
  IntColumn get id => integer().named('id')();
  IntColumn get createdAt => integer()();
}
''');
      // 단계마다 앞 단계 별칭이 10개다. 고유 노드는 12개지만 논리 노드는
      // 10^12개라, 공유 노드를 다시 훑으면 1 KiB 남짓한 파일로 끝나지 않는다.
      final levels = [
        'l0: &l0 [${List.filled(10, 'x').join(', ')}]',
        for (var level = 1; level < 12; level++)
          'l$level: &l$level '
              '[${List.filled(10, '*l${level - 1}').join(', ')}]',
      ];
      await write('build.yaml', '${levels.join('\n')}\n');

      final bomb = await indexSchema(root.path);

      // 키가 없으므로 기본 snake_case 파생 그대로다.
      expect(summarize(bomb), [
        'todo_items@3',
        'todo_items#id@4',
        'todo_items#created_at@5',
      ]);

      // 이미 본 공유 노드를 건너뛰어도 첫 발견 의미는 같다.
      await write('build.yaml', '''
targets:
  a: &shared {options: {case_from_dart_to_sql: none}}
  b: *shared
''');

      final aliased = await indexSchema(root.path);

      expect(
        aliased.limitations,
        contains(contains('build.yaml sets case_from_dart_to_sql to none')),
      );
    },
    // 수정 후에는 수 밀리초다. 넉넉한 상한은 부하가 큰 CI에서도 흔들리지 않게 한다.
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('장치를 가리키는 링크 입력은 schema를 FormatException으로 멈춘다', () async {
    await write('lib/repo.dart', r'''
import 'package:sqflite/sqflite.dart';

void run(Database db) => db.rawQuery('SELECT * FROM users');
''');
    // /dev/null은 길이 0·즉시 EOF라 수정 전 코드도 멈추지 않는 안전한
    // 대역이다. /dev/zero라면 build.yaml·pubspec 읽기가 메모리를 채우고,
    // 사실이 난 파일의 해석(analyzer)은 package_config를 상한 없이 읽는다.
    for (final target in const [
      'build.yaml',
      'pubspec.yaml',
      'lib/x.dart',
      'lib/schema.drift',
      '.dart_tool/package_config.json',
    ]) {
      final link = Link(p.join(root.path, target));
      await link.parent.create(recursive: true);
      await link.create('/dev/null');

      await expectLater(
        indexSchema(root.path),
        throwsFormatException,
        reason: target,
      );
      await link.delete();
    }
  }, skip: Platform.isWindows);

  test('UTF-8이 아닌 pubspec은 의존성 게이트만 비운다', () async {
    await File(
      p.join(root.path, 'pubspec.yaml'),
    ).writeAsBytes([0xFF, 0xFE, ...'name: app\n'.codeUnits]);
    await write('lib/repo.dart', r'''
import 'package:sqflite/sqflite.dart';

void run(Database db) => db.rawQuery('SELECT * FROM users');
''');

    final result = await indexSchema(root.path);

    // import 게이트는 그대로라 sqflite 사실은 남는다.
    expect(summarize(result), ['users@3']);
  });

  test('floor Entity·ColumnInfo·ignore·Query·DatabaseView를 읽는다', () async {
    await write('lib/entities.dart', r'''
import 'package:floor/floor.dart';

@Entity(tableName: 'people')
class Person {
  @primaryKey
  final int id;
  @ColumnInfo(name: 'full_name')
  final String name;
  @ignore
  final String cache;
  static const version = 1;
  Person(this.id, this.name, this.cache);
}

@entity
class Pet {
  final int id;
  Pet(this.id);
}

@dao
abstract class PersonDao {
  @Query('SELECT * FROM people WHERE id = :id')
  Future<Person?> find(int id);
}

@DatabaseView('SELECT full_name FROM people', viewName: 'person_names')
class PersonName {
  final String name;
  PersonName(this.name);
}
''');

    final result = await indexSchema(root.path);

    expect(summarize(result), [
      'people@3',
      'people#id@6',
      'people#full_name@8',
      'Pet@15',
      'Pet#id@17',
      'people@23',
      'person_names@27',
      'people@27',
    ]);
    expect(result.facts[5]['symbol'], {
      'qualifiedName': 'PersonDao.find',
      'usr': 'project:lib/entities.dart::PersonDao.find',
    });
    // annotation 위치의 테이블 사실은 클래스, 컬럼 사실은 필드가 주인이다.
    expect(
      [for (final fact in result.facts) (fact['symbol']! as Map)['usr']],
      [
        'project:lib/entities.dart::Person',
        'project:lib/entities.dart::Person.id',
        'project:lib/entities.dart::Person.name',
        'project:lib/entities.dart::Pet',
        'project:lib/entities.dart::Pet.id',
        'project:lib/entities.dart::PersonDao.find',
        'project:lib/entities.dart::PersonName',
        'project:lib/entities.dart::PersonName',
      ],
    );
    expect(
      result.limitations.where((l) => l.startsWith('missing-relation-usrs')),
      isEmpty,
    );
  });

  test('.drift 파일은 SQL로 읽고 명명 쿼리 라벨을 건너뛴다', () async {
    await write('lib/queries.drift', '''
CREATE TABLE notes (id INT, body TEXT);
allNotes: SELECT * FROM notes n JOIN tags t ON t.note_id = n.id;
''');

    final result = await indexSchema(root.path);

    expect(summarize(result), ['notes@1', 'notes@2', 'tags@2']);
    expect(result.facts.first, isNot(contains('symbol')));
    expect(
      result.limitations,
      contains(startsWith('missing-relation-symbols: 3 ')),
    );
    expect(
      result.limitations,
      contains(startsWith('missing-relation-usrs: 3 ')),
    );
  });

  test('CTE 이름·함수 인자 FROM·DISTINCT FROM 피연산자는 관계 사실이 아니다', () async {
    await write('lib/queries.drift', '''
recentTable: SELECT * FROM recent;
recentOrders: WITH recent AS (SELECT * FROM orders) SELECT * FROM recent;
''');
    await write('lib/pg.dart', r'''
import 'package:postgres/postgres.dart';

Future<void> run(Connection conn) async {
  await conn.execute(Sql.named('SELECT EXTRACT(YEAR FROM created_at) FROM events WHERE kind IS DISTINCT FROM @kind'));
}
''');

    final result = await indexSchema(root.path);

    // CTE 이름은 그것을 정의한 문장 안에서만 관계가 아니다 — 앞 문장의 recent는
    // 관계다.
    expect(summarize(result), ['events@4', 'recent@1', 'orders@2']);
    // 비교 연산자의 `@kind`는 읽지 못한 관계 피연산자가 아니다.
    expect(
      result.limitations,
      isNot(contains(startsWith('dynamic-relation-names:'))),
    );
  });

  test('usr는 같은 루트 impact 그래프의 정점 ID이고 그래프 밖 파일은 센다', () async {
    await write('pubspec.yaml', 'name: schema_usr\n');
    await write('lib/repo.dart', r'''
import 'package:sqflite/sqflite.dart';

const auditSql = 'SELECT * FROM audit_log';

class Repo {
  Repo(this.db) {
    db.rawQuery('SELECT * FROM warmup');
  }
  final Database db;
  late final pending = db.rawQuery('SELECT * FROM jobs');
  Future<void> get recent => db.rawQuery('SELECT * FROM recent');
  Future<void> load() async {
    void local() => db.rawQuery('SELECT * FROM nested');
    local();
  }
}
''');
    // 표준 소스 디렉터리 밖이라 그래프에 정점이 없다 — 신원을 지어내지 않는다.
    await write('tool/seed.dart', r'''
import 'package:sqflite/sqflite.dart';

void seed(Database db) => db.rawQuery('SELECT * FROM seeds');
''');

    final result = await indexSchema(root.path);

    String? usrOf(String channel) {
      final fact = result.facts.singleWhere((f) => f['channel'] == channel);
      return (fact['symbol'] as Map?)?['usr'] as String?;
    }

    // 생성자·지역 함수는 그래프 정점이 아니라 클래스·메서드에 귀속한다.
    expect(usrOf('warmup'), 'project:lib/repo.dart::Repo');
    expect(usrOf('jobs'), 'project:lib/repo.dart::Repo.pending');
    expect(usrOf('recent'), 'project:lib/repo.dart::Repo.recent');
    expect(usrOf('nested'), 'project:lib/repo.dart::Repo.load');
    expect(usrOf('audit_log'), 'project:lib/repo.dart::auditSql');
    expect(usrOf('seeds'), isNull);
    expect(
      (result.facts.singleWhere((f) => f['channel'] == 'seeds')['symbol']!
          as Map)['qualifiedName'],
      'seed',
    );
    expect(
      result.limitations,
      contains(startsWith('missing-relation-usrs: 1 ')),
    );

    final graph = await AnalyzerGraphIndex().index(root.path);
    final ids = {for (final node in graph.graph.snapshot().nodes) node.id};
    final usrs = {
      for (final fact in result.facts)
        if ((fact['symbol'] as Map?)?['usr'] case final String usr) usr,
    };
    expect(usrs, hasLength(5));
    expect(usrs.difference(ids), isEmpty);
  });

  test('게이트 없는 리터럴은 대문자 SQL만 읽고 나머지는 계수한다', () async {
    await write('lib/misc.dart', r'''
import 'x.dart';

void f(String t) {
  print('Select an option from the menu');
  final legacy = 'SELECT * FROM legacy_table';
  final lower = 'select * from ignored';
  final dynamicSql = 'UPDATE $t SET x = 1';
  final multi = 'SELECT * '
      'FROM joined_table';
}
''');

    final result = await indexSchema(root.path);

    expect(summarize(result), [
      'legacy_table@5',
      "~'UPDATE \$t SET x = 1'@7",
      'joined_table@8',
    ]);
    expect(
      result.limitations,
      contains(startsWith('skipped-sql-literals: 2 ')),
    );
  });

  test('비관계 저장소와 지원 밖 SQL 패키지는 사실 없이 한계로 남긴다', () async {
    await write('lib/store.dart', r'''
import 'package:isar/isar.dart';
import 'package:hive/hive.dart';

void f(dynamic isar) => isar.users.where();
''');
    await write('lib/mysql.dart', r'''
import 'package:mysql1/mysql1.dart';

void g(dynamic conn) => conn.query('select * from users');
''');

    final result = await indexSchema(root.path);

    expect(result.facts, isEmpty);
    expect(
      result.limitations,
      containsAll([
        'non-relational-stores: 1 Dart source file(s) import non-SQL '
            'persistence packages outside the relation join: hive (1), isar (1)',
        'unsupported-db-packages: 1 Dart source file(s) import SQL packages '
            'outside the supported surface: mysql1 (1)',
      ]),
    );
  });

  test('위치는 UTF-8 byte 열이고 동적 channel은 공백을 접는다', () async {
    await write('lib/repo.dart', '''
import 'package:sqflite/sqflite.dart';

void run(Database db, String t) {
  /* 한글 */ db.rawQuery('SELECT * FROM users');
  db.rawQuery(
    t
      + 'x',
  );
}
''');

    final result = await indexSchema(root.path);

    expect(result.facts.first['location'], {
      'path': 'lib/repo.dart',
      'line': 4,
      // `  /* 한글 */ db.rawQuery(`는 27 bytes다 — 한글 두 글자가 6 bytes를 차지한다.
      'column': 28,
    });
    expect(result.facts.last['channel'], "t + 'x'");
  });

  test('postgres도 import한 파일에서 sqflite query 테이블 인자를 잃지 않는다', () async {
    await write('lib/sync.dart', r'''
import 'package:sqflite/sqflite.dart';
import 'package:postgres/postgres.dart';

void run(Database db, Connection conn, String sql) {
  db.query('users', columns: ['id']);
  conn.query('SELECT * FROM accounts');
  conn.query(sql);
}
''');

    final result = await indexSchema(root.path);

    // 테이블 이름 모양의 리터럴은 sqflite, SQL 리터럴·비리터럴은 postgres SQL로 읽는다.
    expect(summarize(result), [
      'users@5',
      'users#id@5',
      'accounts@6',
      '~sql@7',
    ]);
  });

  test('파라미터·비리터럴 선언이 상수 이름을 가리면 상수 값으로 귀속하지 않는다', () async {
    await write('lib/repo.dart', r'''
import 'package:sqflite/sqflite.dart';

const table = 'users';
const other = 'orders';

void run(Database db, String table) {
  db.query(table);
}

void pick(Database db) {
  final other = choose();
  db.query(other);
}

String choose() => 'x';
''');

    final result = await indexSchema(root.path);

    expect(summarize(result), ['~table@7', '~other@12']);
  });

  test('요약한 인자 식 안의 리터럴 조각은 다시 읽지 않는다', () async {
    await write('lib/repo.dart', r'''
import 'package:sqflite/sqflite.dart';

void run(Database db, String t) {
  db.rawQuery('SELECT * FROM ' + t);
  db.rawQuery('${'SELECT * FROM users'}');
}
''');

    final result = await indexSchema(root.path);

    expect(summarize(result), [
      "~'SELECT * FROM ' + t@4",
      "~'\${'SELECT * FROM users'}'@5",
    ]);
    expect(
      result.limitations,
      contains(startsWith('dynamic-relation-names: 2 ')),
    );
  });

  test('self-join은 같은 위치의 동일 사실을 한 번만 낸다', () async {
    await write('lib/repo.dart', r'''
import 'package:sqflite/sqflite.dart';

void run(Database db) =>
    db.rawQuery('SELECT * FROM users u JOIN users u2 ON u.id = u2.id');
''');

    final result = await indexSchema(root.path);

    expect(summarize(result), ['users@4']);
  });

  test('sqflite SQL의 드문 문법도 관계를 빠뜨리지 않는다', () async {
    await write('lib/repo.dart', r'''
import 'package:sqflite/sqflite.dart';

void run(Database db) {
  db.rawQuery(r"SELECT * FROM users WHERE p LIKE '%\' ORDER BY id");
  db.rawUpdate("UPDATE OR REPLACE accounts SET a = 1");
  db.execute("CREATE VIRTUAL TABLE docs USING fts5(body)");
  db.rawQuery("SELECT * FROM (orders JOIN items ON 1 = 1), notes");
  db.rawQuery("SELECT * FROM plain");
}
''');

    final result = await indexSchema(root.path);

    expect(summarize(result), [
      'users@4',
      'accounts@5',
      'docs@6',
      'items@7',
      'notes@7',
      'orders@7',
      'plain@8',
    ]);
  });

  test('동적 channel 절단은 서로게이트 쌍을 쪼개지 않는다', () async {
    // 요약은 `t + '` 5글자로 시작한다 — 154글자를 더하면 astral 문자의 상위
    // 서로게이트가 160번째 code unit이 되어 단순 절단이 짝을 쪼갠다.
    final padding = 'a' * 154;
    await write('lib/repo.dart', '''
import 'package:sqflite/sqflite.dart';

void run(Database db, String t) => db.rawQuery(t + '$padding\u{10000}');
''');

    final result = await indexSchema(root.path);

    final channel = result.facts.single['channel']! as String;
    expect(channel.length, 159);
    expect(channel.codeUnits.last, isNot(inInclusiveRange(0xD800, 0xDBFF)));
  });

  test('projectRootPath는 위치를 공유 루트 기준으로 재기준화한다', () async {
    await write('packages/app/lib/repo.dart', r'''
import 'package:sqflite/sqflite.dart';

void run(Database db) => db.rawQuery('SELECT * FROM users');
''');

    final result = await indexSchema(
      p.join(root.path, 'packages', 'app'),
      projectRootPath: root.path,
    );

    expect(
      (result.facts.single['location']! as Map)['path'],
      'packages/app/lib/repo.dart',
    );
    await expectLater(
      () => indexSchema(root.path, projectRootPath: p.join(root.path, 'x')),
      throwsA(isA<FileSystemException>()),
    );
  });
}
