/// م204 — مزامنةُ اسم المركز والعيادات: إعادةُ التسمية تصل الجهازَ الآخر.
///
///  بلاغ المالك: «غيرت من ملاذ جرب لمحمد حسين، ما تغير عالكمبيوتر شي —
///  أغلقت التطبيق عدة مرات، مزامنة، أي شي، ما يتغير».
///
///  **الجذر المقيس على الإنتاج (لا تخمين):** صفُّ «د.ملاذ رجب» بقي حياً على
///  الخادم ولا أثرَ للاسم الجديد ⇒ الدفعُ نفسه لم يصل. والسبب مركَّب:
///
///   • **الخادم:** حارسُ «إضافة عيادة» (م193) رأى صفَّ الاسم الجديد من
///     إعادة التسمية إضافةً فوق الحدّ (حسابُ المالك: حدُّه 1 وأسماؤه 5 —
///     تجاوزٌ مشروعٌ محفوظ بقاعدة م192) فرفع استثناءً **قتل دفعةَ الدفع
///     كلَّها** ⇒ حَجرٌ بعد 8 محاولات («عناصر تحتاج انتباهاً») ⇒ لا شيء
///     يتزامن. أُصلح في 0078: الحارسُ يعي الدفعة (شاهدةٌ مرافقة تقابل
///     الإضافة) ويرفض العمليةَ وحدها لا الدفعة. **قِيس على حساب المالك
///     الحقيقي في معاملةٍ مُرتجَعة**: إعادةُ التسمية عبرت، والإضافةُ
///     الصِّرفة رُفضت وحدها، والمريضُ المرافق في الدفعة عبر.
///
///   • **العميل:** إعادةُ التسمية كانت diff لقطةٍ كاملة بلا أساسٍ مرجعي —
///     تُسقط الكتابةَ بصمت إن تغيّرت القائمة بمزامنةٍ خلفية بين القراءة
///     والكتابة، وتشذّب الاسمَ قبل حساب مفتاح الشاهدة فتفلت الأسماءُ ذواتُ
///     المسافات الخفية. أُصلحت بالنوايا الصريحة (شاهدةٌ للقيمة المخزَّنة
///     حرفياً + صفُّ الجديد بترتيب القديم).
///
///  هذه الاختبارات تحرس جانبَ العميل: جهازان يتبادلان صفوفَ الإعدادات كما
///  تتبادلها المزامنة، فيتطابقان.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/settings/clinic_admin.dart';
import 'package:dental_clinic_flutter/features/settings/settings_actions.dart';
import 'package:flutter_test/flutter_test.dart';

/// ينقل صفوفَ إعدادات [from] المتسخة إلى [to] كما يفعل السحب: القيمةُ
/// كاملةً بساعتها، والحسمُ آخرُ ساعةٍ تفوز (نفس دلالة _mergeSetting
/// للصفوف غير app.config).
int shipSettings(LocalDb from, LocalDb to) {
  final rows = from.query(
    "SELECT id, value, _hlc, _deleted FROM settings WHERE _dirty = 1 "
    "AND id LIKE 'cfg:%'",
  );
  var shipped = 0;
  for (final r in rows) {
    final id = '${r['id']}';
    final cur = to.queryFirst('SELECT _hlc FROM settings WHERE id = ?', [id]);
    final remoteHlc = '${r['_hlc'] ?? ''}';
    final localHlc = '${cur?['_hlc'] ?? ''}';
    // آخرُ ساعةٍ تفوز — مقارنةً نصيةً تكفي هنا (نفس الجهازين المزيفين).
    if (cur != null && localHlc.compareTo(remoteHlc) >= 0) continue;
    to.execute(
      'INSERT INTO settings (id, value, updated_at, _mod, _hlc, _dirty, _deleted) '
      "VALUES (?, ?, datetime('now'), ?, ?, 0, ?) "
      'ON CONFLICT(id) DO UPDATE SET value = ?, _hlc = ?, _dirty = 0, '
      '_deleted = ?',
      [
        id, r['value'], DateTime.now().millisecondsSinceEpoch, remoteHlc,
        r['_deleted'], //
        r['value'], remoteHlc, r['_deleted'],
      ],
    );
    shipped++;
  }
  return shipped;
}

void main() {
  late LocalDb phone;
  late LocalDb desktop;
  late Repositories phoneR;
  late Repositories desktopR;

  setUp(() {
    phone = LocalDb.open(':memory:');
    desktop = LocalDb.open(':memory:');
    phoneR = Repositories(phone);
    desktopR = Repositories(desktop);
    // حسابٌ مهيَّأ على الهاتف ثم وصل الكمبيوترَ بالمزامنة.
    phoneR.settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['د.عبدالكريم', 'د.ملاذ رجب', 'د.عبدالفتاح'],
    });
    shipSettings(phone, desktop);
  });
  tearDown(() {
    phone.close();
    desktop.close();
  });

  List<String> clinicsOf(Repositories r) {
    final cfg = r.settings.get('app.config') as Map;
    return [for (final c in (cfg['clinics'] as List)) '$c'];
  }

  group('م204/١ — إعادة التسمية تصل الجهاز الآخر', () {
    test('البلاغ حرفياً: هاتفٌ يعيد التسمية والكمبيوتر يرى النتيجة', () {
      final ok = renameClinicNewOnly(phoneR, 'د.ملاذ رجب', 'محمد حسين');
      expect(ok, isTrue);
      expect(clinicsOf(phoneR), contains('محمد حسين'));
      expect(clinicsOf(phoneR), isNot(contains('د.ملاذ رجب')));

      final shipped = shipSettings(phone, desktop);
      expect(
        shipped,
        greaterThanOrEqualTo(2),
        reason: 'شاهدةُ القديم + صفُّ الجديد على الأقل',
      );

      final desk = clinicsOf(desktopR);
      expect(desk, contains('محمد حسين'), reason: 'وصل الكمبيوتر');
      expect(
        desk,
        isNot(contains('د.ملاذ رجب')),
        reason: 'الشاهدة كبست القديم',
      );
      expect(
        desk,
        containsAll(['د.عبدالكريم', 'د.عبدالفتاح']),
        reason: 'الباقي لم يُمس',
      );
    });

    test('الاتجاه المعاكس: كمبيوتر يعيد التسمية والهاتف يرى', () {
      final ok = renameClinicNewOnly(desktopR, 'د.عبدالفتاح', 'د.الدليمي');
      expect(ok, isTrue);
      shipSettings(desktop, phone);
      expect(clinicsOf(phoneR), contains('د.الدليمي'));
      expect(clinicsOf(phoneR), isNot(contains('د.عبدالفتاح')));
    });

    test('الترتيبُ محفوظ: الاسم الجديد في موضع القديم', () {
      renameClinicNewOnly(phoneR, 'د.ملاذ رجب', 'محمد حسين');
      final list = clinicsOf(phoneR);
      expect(
        list.indexOf('محمد حسين'),
        1,
        reason: 'كان القديمُ ثانياً فليبق الجديدُ ثانياً',
      );
    });

    test('الاسمُ القديم يؤرشف (عرضاً تاريخياً) بالنية الصريحة', () {
      renameClinicNewOnly(phoneR, 'د.ملاذ رجب', 'محمد حسين');
      final cfg = phoneR.settings.get('app.config') as Map;
      expect(
        archivedClinicsOf(Map<String, Object?>.from(cfg)),
        contains('د.ملاذ رجب'),
      );
      // ويصل الأرشيفُ الجهازَ الآخر أيضاً.
      shipSettings(phone, desktop);
      final dcfg = desktopR.settings.get('app.config') as Map;
      expect(
        archivedClinicsOf(Map<String, Object?>.from(dcfg)),
        contains('د.ملاذ رجب'),
      );
    });
  });

  group('م204/٢ — المسافة الخفية لا تفلت من الشاهدة', () {
    test('اسمٌ مخزَّن بمسافةٍ زائدة يُعاد تسميته ولا يبقى مزدوجاً', () {
      // نزرع اسماً بمسافةٍ زائدة كما قد يصل من إدخالٍ قديم.
      phoneR.settings.configAddItem(const ['clinics'], 'عيادة قديمة ');
      shipSettings(phone, desktop);
      expect(clinicsOf(desktopR), contains('عيادة قديمة '));

      // إعادةُ تسميةٍ بالاسم المشذَّب — كانت الشاهدةُ القديمة تُحسب على
      // الاسم المشذَّب فلا تطابق الصفَّ المخزَّن ويبقى الاسمان معاً.
      final ok = renameClinicNewOnly(phoneR, 'عيادة قديمة', 'عيادة حديثة');
      expect(ok, isTrue);
      final list = clinicsOf(phoneR);
      expect(list, contains('عيادة حديثة'));
      expect(
        list.where((c) => c.trim() == 'عيادة قديمة'),
        isEmpty,
        reason: 'الشاهدةُ استهدفت القيمةَ المخزَّنة حرفياً',
      );

      shipSettings(phone, desktop);
      final desk = clinicsOf(desktopR);
      expect(desk, contains('عيادة حديثة'));
      expect(desk.where((c) => c.trim() == 'عيادة قديمة'), isEmpty);
    });

    test('التكرارُ بالتشذيب يُرفض: «اسم» و«اسم » واحد', () {
      phoneR.settings.configAddItem(const ['clinics'], 'مركزي ');
      final ok = renameClinicNewOnly(phoneR, 'د.عبدالكريم', 'مركزي');
      expect(ok, isFalse, reason: 'الاسمُ موجودٌ فعلاً وإن اختلف بمسافة');
    });

    test('اسمٌ غيرُ موجود ⇒ فشلٌ صريح لا صمت', () {
      expect(renameClinicNewOnly(phoneR, 'لا وجود له', 'جديد'), isFalse);
      expect(clinicsOf(phoneR).length, 3, reason: 'لا أثرَ جانبياً');
    });
  });

  group('م204/٣ — كامل السجل: البيانات والقائمة معاً', () {
    test('الكسحُ يختم الصفوف والقائمةُ تتغير بالنوايا', () {
      phoneR.records.upsert({
        'id': 'r1',
        'name': 'مريض',
        'clinic': 'د.ملاذ رجب',
        'total': 1000,
        'date': '2026-08-01',
      });
      final touched = renameClinicCascade(phoneR, 'د.ملاذ رجب', 'محمد حسين');
      expect(touched, 1);
      final rec = phoneR.records.getById('r1')!;
      expect(rec['clinic'], 'محمد حسين');
      expect(clinicsOf(phoneR), contains('محمد حسين'));
      expect(clinicsOf(phoneR), isNot(contains('د.ملاذ رجب')));

      shipSettings(phone, desktop);
      expect(clinicsOf(desktopR), contains('محمد حسين'));
    });

    test('قائمةٌ تغيّرت خلف الظهر لا تُسقط الكتابة بصمت', () {
      // مزامنةٌ خلفية تضيف عيادةً بين قراءة الواجهة والكتابة — كان
      // diff اللقطة الكاملة يخلط أو يُسقط؛ النوايا لا تتأثر.
      phoneR.settings.configAddItem(const ['clinics'], 'وصلت بالمزامنة');
      final ok = renameClinicNewOnly(phoneR, 'د.ملاذ رجب', 'محمد حسين');
      expect(ok, isTrue);
      final list = clinicsOf(phoneR);
      expect(list, contains('محمد حسين'));
      expect(
        list,
        contains('وصلت بالمزامنة'),
        reason: 'ما وصل بالمزامنة لا يُمحى بإعادة التسمية',
      );
    });
  });

  group('م204/٤ — اسم المركز ورقةٌ تتزامن', () {
    test('تعديلُ الاسم يصل الجهازَ الآخر وآخرُ ساعةٍ تفوز', () {
      final cfg = phoneR.settings.get('app.config') as Map;
      phoneR.settings.set('app.config', {
        ...Map<String, Object?>.from(cfg),
        'centerName': 'مركز محدَّث',
      }, configBase: Map<String, Object?>.from(cfg));
      shipSettings(phone, desktop);
      final d = desktopR.settings.get('app.config') as Map;
      expect(d['centerName'], 'مركز محدَّث');
    });
  });

  group('م204/٥ — عقودُ الكود: النوايا لا اللقطات', () {
    test('إعادة التسمية لا تستعمل لقطةً كاملة بلا أساس', () {
      final src = [
        'lib/features/settings/clinic_admin.dart',
        'lib/features/settings/settings_actions.dart',
      ];
      for (final f in src) {
        final t = File(f).readAsStringSync().replaceAll('\r\n', '\n');
        final fn = t.contains('renameClinicNewOnly')
            ? t.substring(t.indexOf('bool renameClinicNewOnly'))
            : t.substring(t.indexOf('int renameClinicCascade'));
        // تجاهل قوس إغلاق ترويسة المعاملات المسمّاة بعد تنسيق Dart.
        final body = fn.substring(0, fn.indexOf('\n}\n'));
        expect(body.contains('configRemoveItem'), isTrue, reason: f);
        expect(body.contains('configAddItem'), isTrue, reason: f);
        expect(
          body.contains("set('app.config'"),
          isFalse,
          reason: '$f — اللقطةُ الكاملة هي فئةُ العطل نفسها',
        );
      }
    });

    test('حارسُ الخادم يرفض العملية وحدها ولا يرفع استثناء', () {
      final sql = File(
        'supabase/migrations/0078_clinic_rename_batch_guard.sql',
      ).readAsStringSync();
      expect(sql.contains("'rejected', 'clinics_over_limit'"), isTrue);
      // لا يبقى استثناءُ حدّ العيادات في حارس صفوف العناصر.
      final i = sql.indexOf(
        "v_id like 'cfg:l:clinics:%'",
        sql.indexOf('for op in'),
      );
      final guard = sql.substring(i, i + 2600);
      expect(
        guard.contains('raise exception'),
        isFalse,
        reason: 'الاستثناءُ كان يقتل الدفعةَ كلها ويحجر ما لا علاقة له',
      );
      // والحسابُ قبل الحلقة (لقطةُ ما قبل الدفعة).
      expect(
        sql.indexOf('v_cl_live_start :='),
        lessThan(sql.indexOf('for op in')),
        reason: 'بعد أول شاهدةٍ مطبَّقة يختل العدّ — قيس ورُفض',
      );
    });
  });
}
