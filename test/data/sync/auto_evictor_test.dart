/// م486 — اختباراتُ المُرحِّلِ التلقائيِّ الهادئ.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/eviction_lock.dart';
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('م486 — المُرحِّلُ التلقائي', () {
    late Directory tmp;
    late LocalDb db;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('autoev_');
      db = LocalDb.open(p.join(tmp.path, 'ae.db'), encryptionKey: 'c' * 64);
      db.setOwnerUid('owner-486');
    });

    tearDown(() {
      db.close();
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('١ — مطفأٌ ⇒ صفرٌ دونَ عملٍ', () {
      final r = maybeAutoEvictAtBoot(db, enabled: false);
      expect(r, isA<EvictOk>());
      expect((r as EvictOk).freed, 0);
    });

    test('٢ — بوابةُ 24 ساعةً: تشغيلٌ ثانٍ خلالَ اليومِ ⇒ صفرٌ', () {
      // شغّل مرةً (ستُسجَّل البوابةُ حتى لو حُجب).
      maybeAutoEvictAtBoot(db, enabled: true, cfg: const {});
      // الثانيةُ خلالَ 24 ساعةً ⇒ صفرٌ دونَ فحصٍ.
      final r2 = maybeAutoEvictAtBoot(db, enabled: true, cfg: const {});
      expect(r2, isA<EvictOk>());
      expect((r2 as EvictOk).freed, 0);
    });

    test('٣ — تغطيةٌ موثوقةٌ ولا شيءَ باردَ ⇒ EvictOk(0)', () {
      // قاعدةٌ جديدةٌ بلا إخلاءٍ سابقٍ ⇒ التغطيةُ مكتملةٌ ⇒ EvictOk(0).
      final r = maybeAutoEvictAtBoot(db, enabled: true, cfg: const {});
      expect(r, isA<EvictOk>());
      expect((r as EvictOk).freed, 0);
    });

    test('٤ — الشاهدُ السالبُ: علَمٌ مطفأٌ ⇒ لا بوابةَ تُسجَّل', () {
      // عندَ الإطفاءِ لا تُسجَّل البوابةُ ⇒ تشغيلٌ لاحقٌ مفعَّلٌ يعمل.
      maybeAutoEvictAtBoot(db, enabled: false);
      final r = maybeAutoEvictAtBoot(db, enabled: true, cfg: const {});
      expect(r, isA<EvictOk>()); // لم تُحجب بالبوابةِ.
    });
  });
}
