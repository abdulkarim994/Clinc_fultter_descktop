/// م330 — 🔴 **بقيةُ المرحلة 0 (خارطة م328): أربعُ ثغراتٍ صغيرةٍ بأثرٍ طويل**
///
/// قراراتُ المالك (2026-09-03): سقفُ سجلِّ التدقيق على الخادم **24 شهراً** ·
/// النسخُ الاحتياطيُّ اليوميُّ عبر **GitHub Actions بأرشيفٍ مشفَّر** ·
/// `Random.secure` في المعرّفات · تثبيتُ إعدادات التشفير · حذفُ جداول النسخ
/// المتروكة بعد تصديرها.
///
/// ## ما يحرسه هذا الملف
///
/// §أ **المعرّفات**: `genId` كان يستعمل `Random()` — مولّدٌ شبهُ عشوائيٍّ
///    ببذرةٍ زمنية. التصادمُ يستلزم نفسَ المللي ثانية ونفسَ 41 بت لاحقة
///    (مهملٌ عملياً)، لكنّ `Random.secure()` يُغلق البابَ بسطرٍ واحد.
/// §ب **التشفير**: إعداداتُ SQLCipher (حجمُ الصفحة · HMAC · KDF · التكرارات)
///    كانت مُتروكةً لافتراضات المكتبة — ترقيةٌ تُغيّرها بصمتٍ تجعل قاعدةً
///    قائمةً غيرَ قابلةٍ للفتح. `PRAGMA cipher_compatibility = 4` يثبّتها
///    على قيم الإصدار الرابع **نفسِها المعمولِ بها اليوم** ⇒ لا قاعدةَ تتغيّر.
/// §ج **الخادم**: هجرتان مكتوبتان في المستودع (تُطبَّقان بإذنٍ منفصل):
///    0086 وظيفةُ pg_cron شهريةٌ تحذف `audit_log` الأقدمَ من 24 شهراً؛
///    0087 حذفُ جداول النسخ الثلاثة المتروكة.
/// §د **النسخُ الاحتياطي**: workflow يوميٌّ يشفّر الأرشيفَ **قبل** رفعه — فالمستودعُ
///    عامّ، وartifact في مستودعٍ عامٍّ يقرؤه أيُّ من يملك حسابَ GitHub.
///
/// ## ولماذا حرّاسٌ نصّيةٌ في §ب–§د
///
/// قيمُ PRAGMA بعد الفتح **متطابقةٌ** قبل التثبيت وبعده (هي الافتراضات)، فلا
/// يُميّزها اختبارُ سلوك — والحارسُ النصّيُّ يمسك **القرارَ** في مصدره. وملفّاتُ
/// SQL والـworkflow لا يشغّلها CI، فالحارسُ يمنع انحرافَها عن الخطة المعتمدة
/// (مدّةُ 24 شهراً · الجداولُ الثلاثةُ بأسمائها · التشفيرُ قبل الرفع).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// أسطرُ الكودِ الحيِّ فقط — التعليقاتُ تحوي الأسماءَ حرفياً (درسُ `liveCode`).
List<String> _live(String path) => File(path).readAsLinesSync().where((l) {
  final t = l.trimLeft();
  return !t.startsWith('//') && !t.startsWith('///');
}).toList();

String _sqlLive(String path) => File(
  path,
).readAsLinesSync().where((l) => !l.trimLeft().startsWith('--')).join('\n');

void main() {
  // ══════════════════════════════════════════════════════════════════════
  //  §أ — المعرّفات من مصدرٍ آمن
  // ══════════════════════════════════════════════════════════════════════
  group('م330/أ — genId من Random.secure', () {
    test('🔴 uid.dart يستعمل Random.secure ولا Random() الخام', () {
      final src = _live('lib/core/utils/uid.dart').join('\n');
      expect(
        src.contains('Random.secure()'),
        isTrue,
        reason:
            '🔴 المولّدُ شبهُ العشوائيِّ ببذرةٍ زمنية يجعل المعرّفاتَ '
            'قابلةً للتوقّع وتقلّ حصانتُها ضدّ التصادم. سطرٌ واحد.',
      );
      expect(
        RegExp(r'\bRandom\(\)').hasMatch(src),
        isFalse,
        reason:
            '🔴 لا Random() خامٌّ في مسار المعرّفات — إلا كسقوطٍ '
            'مُعلَنٍ داخل معالجِ UnsupportedError',
      );
    });

    test('فحصٌ مضادّ: 20,000 معرّفٍ بلا تصادم وبالشكل المعهود', () {
      final seen = <String>{};
      for (var i = 0; i < 20000; i++) {
        final id = genId();
        expect(
          id.length,
          greaterThanOrEqualTo(16),
          reason: 'زمنٌ base36 (8 خانات في 2026) + 8 خانات لاحقة',
        );
        expect(
          RegExp(r'^[0-9a-z]+$').hasMatch(id),
          isTrue,
          reason: 'الأبجديةُ base36 وحدَها — كما في utils/uid.js التوأم',
        );
        expect(seen.add(id), isTrue, reason: '🔴 تصادمٌ في $id');
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ب — إعداداتُ التشفير مثبَّتة
  // ══════════════════════════════════════════════════════════════════════
  group('م330/ب — PRAGMA cipher_compatibility = 4 بعد المفتاح', () {
    test('🔴 bootstrap.dart يثبّت التوافقَ مباشرةً بعد PRAGMA key', () {
      final L = _live('lib/data/db/bootstrap.dart');
      final keyIx = L.indexWhere((l) => l.contains('PRAGMA key ='));
      expect(keyIx, greaterThan(0), reason: 'سطرُ المفتاح موجود');
      final after = L.skip(keyIx + 1).take(3).join('\n');
      expect(
        after.contains('PRAGMA cipher_compatibility = 4'),
        isTrue,
        reason:
            '🔴 بلا تثبيتٍ تبقى إعداداتُ التشفير رهنَ افتراضاتِ المكتبة؛ '
            'ترقيةٌ تُغيّرها بصمتٍ = قاعدةٌ قائمةٌ لا تُفتح. والتثبيتُ يجب أن '
            'يلي المفتاحَ **قبل** أيِّ لمسٍ للملف (journal_mode يلمسه).',
      );
    });

    test(
      '💾 قاعدةٌ أُنشئت بالافتراضات تُفتح بعد التثبيت والقيمُ هي الرابعة',
      () {
        final tmp = Directory.systemTemp.createTempSync('m330_');
        final path = p.join(tmp.path, 'dental_clinic_offline.db');
        final key = 'ab' * 32;
        // إنشاءٌ ثم إغلاق — كما تُنشأ القواعدُ على أجهزة المالك اليوم.
        LocalDb.open(path, encryptionKey: key).close();
        final db = LocalDb.open(path, encryptionKey: key);
        try {
          String pragma(String name) =>
              '${db.query('PRAGMA $name').first.values.first}';
          expect(pragma('cipher_page_size'), '4096');
          expect(pragma('kdf_iter'), '256000');
          expect(pragma('cipher_hmac_algorithm'), 'HMAC_SHA512');
          expect(pragma('cipher_kdf_algorithm'), 'PBKDF2_HMAC_SHA512');
          expect(
            db.query('SELECT COUNT(*) c FROM records').first['c'],
            0,
            reason: 'القاعدةُ تُقرأ فعلاً — لا مفتاحٌ خاطئٌ ولا صفحةٌ مختلفة',
          );
        } finally {
          db.close();
          tmp.deleteSync(recursive: true);
        }
      },
    );
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ج — هجرتا الخادم مطابقتان للقرار
  // ══════════════════════════════════════════════════════════════════════
  group('م330/ج — الهجرتان 0086 و0087 كما قرّر المالك', () {
    test('🔴 0086: وظيفةُ pg_cron شهريةٌ بسقفِ 24 شهراً على audit_log', () {
      final files = Directory('supabase/migrations')
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('0086_'))
          .toList();
      expect(files, hasLength(1), reason: '🔴 هجرةُ 0086 غائبة');
      final sql = _sqlLive(files.single.path);
      expect(
        sql.contains("'audit_log_ttl_monthly'"),
        isTrue,
        reason: 'اسمُ الوظيفة ثابتٌ ليُلغى بسطرٍ واحد',
      );
      expect(
        sql.contains("interval '24 months'"),
        isTrue,
        reason: '🔴 المدّةُ قرارُ المالك: 24 شهراً لا غير',
      );
      expect(
        RegExp(
          r'delete\s+from\s+public\.audit_log',
          caseSensitive: false,
        ).hasMatch(sql),
        isTrue,
      );
      expect(
        sql.contains('cron.unschedule'),
        isTrue,
        reason: 'إعادةُ التطبيق لا تُضاعف الوظيفة',
      );
    });

    test('🔴 0087: حذفُ الجداول الثلاثة المتروكة بأسمائها لا غير', () {
      final files = Directory('supabase/migrations')
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('0087_'))
          .toList();
      expect(files, hasLength(1), reason: '🔴 هجرةُ 0087 غائبة');
      final sql = _sqlLive(files.single.path);
      for (final t in const [
        '_thumb_cleanup_backup_20260730',
        '_bool_flags_backup_20260731',
        '_deleted_test_accounts_20260731',
      ]) {
        expect(
          sql.contains('drop table if exists public.$t'),
          isTrue,
          reason: '🔴 $t من الثلاثة المتّفقِ عليها',
        );
      }
      expect(
        RegExp(r'drop\s+table', caseSensitive: false).allMatches(sql).length,
        3,
        reason: '🔴 ثلاثةُ جداولَ بالضبط — لا رابعَ يتسلّل',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §د — النسخُ الاحتياطيُّ اليوميُّ مشفَّرٌ قبل الرفع
  // ══════════════════════════════════════════════════════════════════════
  group('م330/د — workflow النسخ الاحتياطي', () {
    test('🔴 موجودٌ ويشفّر قبل الرفع ولا يرفع الخامّ', () {
      final f = File('.github/workflows/backup.yml');
      expect(f.existsSync(), isTrue, reason: '🔴 لا workflow للنسخ اليوميّ');
      final y = f.readAsStringSync();
      expect(y.contains('schedule:'), isTrue, reason: 'جدولةٌ يوميةٌ لا يدوية');
      expect(
        y.contains('backup_supabase.sh'),
        isTrue,
        reason: 'السكربتُ المُجرَّبُ الاستعادةَ هو المنفَّذ — لا نسخةٌ ثانية',
      );
      final seal = File('tool/agent/seal_backup.sh').readAsStringSync();
      expect(seal, contains('restore_check.py'));
      expect(seal, contains('openssl enc -d'));
      expect(
        seal.contains('openssl enc -aes-256-cbc -pbkdf2'),
        isTrue,
        reason: '🔴 المستودعُ عامٌّ: artifact غيرُ مشفَّرٍ = بياناتٌ للعموم',
      );
      expect(y.contains('BACKUP_PASSPHRASE'), isTrue);
      expect(y.contains('SUPABASE_MGMT_TOKEN'), isTrue);
      final uploadIx = y.indexOf('upload-artifact');
      final encIx = y.indexOf('bash tool/agent/seal_backup.sh');
      expect(encIx, greaterThan(0));
      final sourceIx = y.indexOf('backup_receipt.py check-source');
      expect(sourceIx, greaterThan(0));
      expect(sourceIx, lessThan(y.indexOf('download-artifact')));
      final receiptIx = y.indexOf(r'backup_receipt.py "${RESTORE_ID:-$GITHUB_RUN_ID}"');
      expect(receiptIx, greaterThan(uploadIx));
      expect(
        uploadIx,
        greaterThan(encIx),
        reason: '🔴 الرفعُ بعد التشفير لا قبله',
      );
      expect(
        RegExp(
          r'path:\s*\S*\.(ndjson|json|tar\.gz)\s*$',
          multiLine: true,
        ).hasMatch(y),
        isFalse,
        reason: '🔴 لا مسارَ رفعٍ لملفٍّ خامّ',
      );
    });
  });
}
