/// م221 (P0-3 + P1-3 من تدقيق م214) — **محيطُ الـRPC لا يثق بوسيط UUID.**
///
///  ثلاثُ دوالٍّ `SECURITY DEFINER` كانت تأخذ معرّفَ مستخدمٍ من المتصل ولا
///  تربطُه بـ`auth.uid()`، و`EXECUTE` ممنوحٌ لـ`authenticated`:
///
///   • **P0-3 — `reset_limits_to_plan(p_user)`**: أيُّ مستخدمٍ مسجَّلٍ كان يمحو
///     تجاوزَ التخزين لحسابٍ آخرَ ويجرّده من `limits_override`. نُزعت المنحة.
///     الأثرُ الوظيفيُّ صفرٌ **مقيساً**: مستدعياها (`activate_code` و
///     `admin_renew_and_reset`) كلاهما `DEFINER` مملوكٌ لـ`postgres`.
///
///   • **P1-3 — `clinic_names(p_uid)` و`admin_user_entity_counts(p_user)`**:
///     قراءةُ عياداتِ حسابٍ آخرَ وعدّاداتِه. الأولى صار لها حارسُ «أنا أو
///     مدير» (لأن `apply_changes` ينادي بها نفسَه)، والثانية صار لها
///     `_admin_guard()` — نفسُ الحارسِ في الـ٤٢ دالة `admin_*` الأخرى.
///
///  **لماذا هذه الحزمةُ ملفّيةٌ لا سلوكية:** التغييرُ كلُّه على القاعدة، ولا
///  سطرَ Dart فيه — والعميلُ لا ينادي أياً من الثلاث مطلقاً (وهذا نفسُه
///  مُحروسٌ هنا: لو نادى أحدُها يوماً بمعرّفِ حسابٍ آخرَ لانكسر صامتاً).
///  فالانحدارُ المخشيُّ اثنان: **ضياعُ سجلِّ الهجرة**، و**تسلّلُ نداءٍ من
///  العميل** إلى دالةٍ صارت محروسة. وكلاهما يُقاس في الملفات بدقةٍ تامّة.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  final migDir = Directory('supabase/migrations');

  group('م221/١ — سجلُّ هجرة 0082 وأدلّتُها', () {
    late String sql;

    setUpAll(() {
      final f = File(p.join(migDir.path,
          '0082_revoke_reset_limits_and_guard_uid_functions.sql'));
      expect(f.existsSync(), isTrue,
          reason: 'سجلُّ الهجرة جزءٌ من المستودع — حذفُه يفقد أثرَ التغيير');
      sql = f.readAsStringSync();
    });

    test('يوثّق البندين بأسماء الدوالِّ الثلاث', () {
      for (final fn in [
        'reset_limits_to_plan',
        'clinic_names',
        'admin_user_entity_counts',
      ]) {
        expect(sql, contains(fn), reason: 'الدالةُ المعنيّة: $fn');
      }
    });

    test('يوثّق برهانَ «أثرٌ وظيفيٌّ صفر» لا يدّعيه', () {
      // المبرّرُ الوحيدُ المقبول للنزع: المستدعيان DEFINER مملوكان لـpostgres.
      expect(sql, contains('activate_code'));
      expect(sql, contains('admin_renew_and_reset'));
      expect(sql, contains('postgres'),
          reason: 'صفةُ المالك هي سببُ أن النزعَ لا يكسر التفعيل');
    });

    test('يوثّق أن حارسَ clinic_names «أنا أو مدير» لا «مدير» وحده', () {
      // لو كان الحارسُ إدارياً محضاً لانكسر apply_changes — وهو المستدعي الأهم.
      expect(sql, contains('apply_changes'),
          reason: 'المستدعي الذي يمنع الحارسَ الإداريَّ المحض');
      expect(sql, contains('_admin_guard'));
      expect(sql, contains('42501'), reason: 'رمزُ الرفض المتوقَّع');
      expect(sql, contains('22023'), reason: 'رمزُ رفضِ المعرّفِ الفارغ');
    });

    test('يوثّق التمثيلَ قبل الاعتماد والبرهانَ الحيَّ بعده', () {
      expect(sql, contains('17'),
          reason: 'مقارنةُ المخرَجات على 17 حساباً: صفرُ اختلاف');
      expect(sql, contains('cross_clinics=BLOCKED(42501)'));
      expect(sql, contains('reset_limits=BLOCKED(42501)'));
      // وأن المسارات العاملةَ أُثبتت سليمةً — لا الرفضُ وحده.
      expect(sql, contains('apply_changes=OK'));
      expect(sql, contains('admin_get_clinics=OK'));
      expect(sql, contains('admin_users_page=OK'));
      expect(sql, contains('probe=OK'));
    });

    test('التسلسلُ متّصلٌ ولا تكرارَ لرقم الهجرة', () {
      final names = migDir
          .listSync()
          .map((e) => p.basename(e.path))
          .where((n) => n.endsWith('.sql'))
          .toList();
      expect(names.where((n) => n.startsWith('0082')).length, 1);
      expect(names.any((n) => n.startsWith('0081')), isTrue,
          reason: 'التسلسلُ متّصلٌ — 0081 سابقتُها');
    });
  });

  group('م221/٢ — العميلُ لا ينادي الدوالَّ المحروسةَ بمعرّفٍ من عنده', () {
    /// كلُّ نصِّ `lib/` مرةً واحدة (أرخصُ من قراءةِ الشجرة لكلِّ حالة).
    late String allLib;

    setUpAll(() {
      final sb = StringBuffer();
      for (final f in Directory('lib').listSync(recursive: true)) {
        if (f is File && f.path.endsWith('.dart')) {
          sb.writeln(f.readAsStringSync());
        }
      }
      allLib = sb.toString();
    });

    test('لا نداءَ rpc لأيٍّ من الثلاث', () {
      for (final fn in [
        'reset_limits_to_plan',
        'admin_user_entity_counts',
      ]) {
        expect(allLib.contains(fn), isFalse,
            reason: 'دالةٌ محروسةٌ الآن — نداؤها من العميل ينكسر بـ42501: $fn');
      }
      // `clinic_names` و`clinic_readonly_set` تُذكران في تعليقاتٍ تشرح
      // مطابقةَ الحارس المحلي للخادم — والمحروسُ هو **النداءُ** لا الذكر.
      expect(allLib.contains(".rpc('clinic_names'"), isFalse);
      expect(allLib.contains('.rpc("clinic_names"'), isFalse);
      expect(allLib.contains(".rpc('admin_user_entity_counts'"), isFalse);
      expect(allLib.contains(".rpc('reset_limits_to_plan'"), isFalse);
    });

    test('حارسُ العيادة المحلي لم يُمَسّ (م192 و م210 و م212 سليمة)', () {
      // م221 خادميٌّ محض: لا يجوز أن يكون قد لمس منطقَ القراءة-فقط.
      expect(File('lib/features/settings/clinic_write_guard.dart').existsSync(),
          isTrue);
      expect(File('lib/data/license/clinic_access.dart').existsSync(), isTrue);
      expect(allLib.contains('clinicIsReadOnly'), isTrue,
          reason: 'حارسُ الكتابة المحلي باقٍ');
    });
  });
}
