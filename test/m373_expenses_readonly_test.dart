/// اختبارات م373 — المصروفاتُ والرواتبُ في وضع القراءة، والتصديرُ يبقى.
///
///  المرحلةُ الثالثةُ من خطة وضع القراءة. وتحرس قرارَين للمالك:
///   ١) «يتوقّف إضافةُ المصروفات والتعديلُ عليها» — **بإشعارٍ يشرح** لا
///      بزرٍّ يُضغط فلا يحدث شيء (فحدُّ الأخطاء العامُّ يبتلع الاستثناء).
///   ٢) «**يبقى** التصديرُ وحفظُ الصور» — وهذا حارسٌ لا ملاحظة: لو أضاف أحدٌ
///      غداً كتابةَ قاعدةٍ في مسار التصدير (سطرُ «آخرُ تصدير» مثلاً) لصدّه
///      الحارسُ المركزيُّ **فيتعطّل التصديرُ وهو مسموحٌ بقرار المالك**.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/settings/data_export_card.dart';
import 'package:flutter_test/flutter_test.dart';

/// 🔴 تواريخُ **مشتقّةٌ من الساعة** لا مثبَّتة (قنابلُ التاريخ).
void _seedLicense(LocalDb db, {required String status, Duration? expiresIn}) {
  db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES ('license.cache', ?, datetime('now'))",
    [
      jsonEncode({
        'enforce': true,
        'status': status,
        if (expiresIn != null)
          'expires_at': DateTime.now().add(expiresIn).toIso8601String(),
        'features': const <String, Object?>{},
      })
    ],
  );
}

void main() {
  late LocalDb db;
  late Repositories repos;
  late Directory tmp;

  setUp(() {
    db = LocalDb.open(':memory:');
    repos = Repositories(db);
    tmp = Directory.systemTemp.createTempSync('m373_');
  });
  tearDown(() {
    db.db.close();
    tmp.deleteSync(recursive: true);
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م373/أ — المصروفاتُ والرواتبُ مصدودةٌ في منفذ الكتابة', () {
    test('🔴 إضافةُ مصروفٍ تُصدّ', () {
      _seedLicense(db, status: 'none');
      expect(
        () => repos.expenses.upsertLocal({
          'id': 'e1',
          'title': 'كهرباء',
          'amount': 100,
          'date': '2026-01-01',
        }),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );
    });

    test('🔴 حذفُ مصروفٍ وصل الخادمَ يُصدّ', () {
      _seedLicense(db, status: 'active', expiresIn: const Duration(days: 10));
      repos.expenses.upsertLocal({'id': 'e2', 'title': 'ماء', 'amount': 50});
      db.execute("UPDATE expenses SET server_seq = 3 WHERE id = 'e2'");
      _seedLicense(db, status: 'none');
      expect(() => repos.expenses.delete('e2'),
          throwsA(isA<SubscriptionReadOnlyException>()));
    });

    test('🔴 إضافةُ موظّفٍ (الرواتب) تُصدّ', () {
      _seedLicense(db, status: 'none');
      expect(
        () => repos.employees.upsertLocal({'id': 'emp1', 'name': 'سالم'}),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );
    });

    test('🔴 وبياناتُ الموظّفين في الإعدادات (StaffStore) تُصدّ كذلك', () {
      // تعليقُ موظّفٍ وربطُ دخولِه يكتبان عبر مستودع الإعدادات لا
      // `upsertLocal` — ولولا حراسةُ م372 لمرّا.
      _seedLicense(db, status: 'none');
      expect(
        () => repos.settings.set('staff.list', const [{'id': 's1'}]),
        throwsA(isA<SubscriptionReadOnlyException>()),
      );
    });

    test('اشتراكٌ حيٌّ ⇒ المصروفاتُ تُكتب (شاهدُ قبول)', () {
      _seedLicense(db, status: 'active', expiresIn: const Duration(days: 10));
      repos.expenses.upsertLocal({'id': 'ok', 'title': 'إيجار', 'amount': 900});
      expect(repos.expenses.getById('ok'), isNotNull,
          reason: 'لا نمنع عيادةً دافعةً — وهذا أخطرُ من عدم المنع');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م373/ب — 🔴 التصديرُ يبقى عاملاً في وضع القراءة', () {
    /// يزرع بياناتٍ ثمّ يُنهي الاشتراك، ويُصدّر.
    Future<void> seedThenExpire() async {
      _seedLicense(db, status: 'active', expiresIn: const Duration(days: 10));
      repos.patients.upsertLocal({'id': 'p1', 'name': 'مريض'});
      repos.expenses.upsertLocal({'id': 'x1', 'title': 'مواد', 'amount': 20});
      _seedLicense(db, status: 'none'); // انتهى الآن
    }

    test('🔴 تصديرُ JSON ينجح ويكتب ملفاً غيرَ فارغ', () async {
      await seedThenExpire();
      final path = '${tmp.path}/backup.json';
      // لو تسلّلت كتابةُ قاعدةٍ إلى مسار التصدير لرمى الحارسُ هنا.
      await writeBackupTo(repos, path, asJson: true);
      final f = File(path);
      expect(f.existsSync(), isTrue);
      expect(f.lengthSync(), greaterThan(0),
          reason: 'قرارُ المالك: التصديرُ يبقى بعد الانتهاء');
    });

    test('🔴 تصديرُ Excel ينجح كذلك', () async {
      await seedThenExpire();
      final path = '${tmp.path}/backup.xlsx';
      await writeBackupTo(repos, path, asJson: false);
      expect(File(path).lengthSync(), greaterThan(0));
    });

    test('والقراءةُ نفسُها لم تُمسّ — السجلاتُ ظاهرة', () async {
      await seedThenExpire();
      expect(repos.patients.getById('p1'), isNotNull);
      expect(repos.expenses.getById('x1'), isNotNull,
          reason: 'وضعُ القراءة يمنع الكتابةَ لا العرض');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م373/ج — حارسُ مصدرٍ: كلُّ مدخلِ كتابةٍ يشرح قبل أن يمنع', () {
    // الاختباراتُ أعلاه تحرس **طبقةَ البيانات**، وهي حدُّ أمانٍ يمنع التباينَ
    // مع الخادم. لكنّها لا ترى الواجهةَ: فلو حُذف الفحصُ الاستباقيُّ من دالّةٍ
    // لبقيت الكتابةُ مصدودةً — **لكن بصمت**، فيضغط المستخدمُ الزرَّ ولا يحدث
    // شيء (حدُّ الأخطاء العامُّ يسجّل الاستثناءَ ويبتلعه). وذلك «حجبٌ بلا
    // مخرج» بعينه. فهذا الحارسُ يمنع عودةَ الصمت.
    //
    // 🔴 والتعليقاتُ تُنزع قبل الفحص: التعليقُ العربيُّ يذكر اسمَ الدالّة
    // حرفياً، فبقاؤه يجعل الحارسَ ينجح على ملفٍّ نُزع منه الفحصُ فعلاً
    // (درسُ المشروع: `_live()` في حرّاس المصدر).
    String liveSource(String path) => File(path)
        .readAsLinesSync()
        .where((l) {
          final t = l.trimLeft();
          return !t.startsWith('//') && !t.startsWith('///');
        })
        .join('\n');

    /// هل يبدأ جسمُ [fn] بالفحص الاستباقيّ (ضمن أوّل أسطرٍ قليلة)؟
    ///
    /// 🔴 نبحث عن **التعريف** (`Future<void> _x(`) لا عن أوّل ظهورٍ للاسم:
    /// أوّلُ ظهورٍ هو **موضعُ النداء** (`onPressed: () => _x(...)`)، وفحصُه
    /// يجعل الحارسَ يسقط دائماً — وهو ما وقع لي حرفياً عند كتابته.
    void expectGuarded(String src, String fn, String file) {
      final i = src.indexOf('Future<void> $fn');
      expect(i, isNot(-1), reason: '$file: لم أجد تعريفَ الدالّة $fn');
      final body = src.substring(i, (i + 600).clamp(0, src.length));
      expect(body, contains('blockedByReadOnly'),
          reason: '🔴 $file → $fn بلا فحصٍ استباقيّ: الزرُّ سيُضغط فلا '
              'يحدث شيء، والمستخدمُ لا يعرف لماذا ولا ما العمل.');
    }

    test('🔴 مداخلُ المصروفات كلُّها محروسة', () {
      const f = 'lib/features/expenses/expense_list_section.dart';
      final src = liveSource(f);
      for (final fn in ['_itemDialog(', '_delete(']) {
        expectGuarded(src, fn, f);
      }
    });

    test('🔴 مداخلُ الرواتب والموظّفين كلُّها محروسة', () {
      const f = 'lib/features/expenses/salaries_section.dart';
      final src = liveSource(f);
      for (final fn in [
        '_employeeDialog(',
        '_linkLoginDialog(',
        '_suspendEmployee(',
        '_reactivateEmployee(',
        '_deleteEmployee(',
        '_withdrawDialog(',
        '_deleteWithdrawal(',
      ]) {
        expectGuarded(src, fn, f);
      }
    });
  });
}
