/// G3 — جدوى فتح القاعدة المشفّرة في Isolate خلفيّ (اتصالٌ ثانٍ بالمفتاح نفسه).
/// تشغيل: flutter test --no-pub test/perf/g3_isolate_probe.dart
library;

import 'dart:io';
import 'dart:isolate';

import 'package:dental_clinic_flutter/data/db/bootstrap.dart';
import 'package:dental_clinic_flutter/data/db/db_key.dart' show pragmaKeyLiteral;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const _key = '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';

Map<String, Object> _readInWorker(String path) {
  final sw = Stopwatch()..start();
  final db = sqlite3.open(path);
  final cipher = db.select('PRAGMA cipher_version');
  if (cipher.isEmpty) throw StateError('no sqlcipher in isolate');
  db.execute("PRAGMA key = ${pragmaKeyLiteral(_key)};");
  db.execute('PRAGMA cipher_compatibility = 4;');
  final openMs = sw.elapsedMilliseconds;
  final n = db.select('SELECT COUNT(*) c FROM probe_rows').first['c'] as int;
  final sum = db
      .select("SELECT SUM(json_extract(data,'\$.amount')) s FROM probe_rows")
      .first['s'];
  final total = sw.elapsedMilliseconds;
  db.close();
  return {'rows': n, 'sum': sum ?? 0, 'openMs': openMs, 'totalMs': total};
}

void main() {
  test('Isolate.run opens encrypted DB with same key and reads rows', () async {
    final dir = Directory.systemTemp.createTempSync('g3_iso_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = p.join(dir.path, 'iso.db');
    final main = openBootstrappedDb(path, encryptionKey: _key);
    main.execute(
        'CREATE TABLE IF NOT EXISTS probe_rows(id TEXT PRIMARY KEY, data TEXT)');
    main.execute('BEGIN');
    final st = main.prepare('INSERT INTO probe_rows VALUES(?,?)');
    for (var i = 0; i < 50000; i++) {
      st.execute(['r$i', '{"amount":${i % 100}}']);
    }
    st.close();
    main.execute('COMMIT');

    final spawn = Stopwatch()..start();
    final r = await Isolate.run(() => _readInWorker(path));
    final wall = spawn.elapsedMilliseconds;
    // الاتصال الرئيسيّ ما زال حيّاً (WAL: قارئٌ متزامن).
    final mainCount =
        main.select('SELECT COUNT(*) c FROM probe_rows').first['c'] as int;
    // ignore: avoid_print
    print('G3_PROBE rows=${r['rows']} sum=${r['sum']} workerOpenMs=${r['openMs']} '
        'workerTotalMs=${r['totalMs']} wallIncludingSpawnMs=$wall mainRows=$mainCount');
    expect(r['rows'], 50000);
    expect(mainCount, 50000);
    // مفتاحٌ خاطئ يجب أن يفشل (الشاهد السالب).
    expect(
        () => Isolate.run(() {
              final d = sqlite3.open(path);
              d.execute("PRAGMA key = ${pragmaKeyLiteral('ff' * 32)};");
              d.select('SELECT COUNT(*) FROM probe_rows');
            }),
        throwsA(anything));
    main.close();
  });
}
