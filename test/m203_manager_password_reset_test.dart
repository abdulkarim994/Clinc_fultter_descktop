/// م203 — الشقُّ العميل من «إعادة تعيين كلمة مرور المدير»: الكلمةُ الجديدة
/// تعمل، والرمزُ يعمل مرةً واحدة، والجلساتُ القديمة تُخرَج.
///
///  طلب المالك: «بعد إعادة التعيين يجب إبطال جلسات المدير القديمة إذا كان
///  ذلك مناسباً لنظام الأمان الحالي، وإجبار المدير على تسجيل الدخول بكلمة
///  المرور الجديدة، والتأكد من أن كلمة المرور الجديدة تعمل على الهاتف
///  والكمبيوتر».
///
///  والآليةُ المقيسة: كلمةُ المرور هاشُ PBKDF2 في الحقل `hash` داخل صفٍّ
///  **مُزامَن** `settings/staff:<id>`. فالصفُّ يصل كل جهاز بالمزامنة، وكلمةُ
///  المرور تعمل على المنصّتين بحكم البناء لا بحكم إضافةٍ خاصة.
///
///  وما كان ناقصاً: **الجلسة القائمة تنجو من تغيير كلمة المرور.** حارسُ م180
///  كان يُخرج من حُذف حسابُه أو أُوقف فقط. فأضفنا بصمةَ `pwdAt`: تُبصَم عند
///  كل تعيينٍ (من التطبيق أو من اللوحة)، ويقارنها الحارسُ ببصمةِ الجلسة —
///  فمن غُيِّرت كلمتُه لا يبقى داخلاً بجلسةٍ فُتحت بالكلمة القديمة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/settings_repository.dart';
import 'package:dental_clinic_flutter/features/auth/password_hash.dart';
import 'package:dental_clinic_flutter/features/staff/staff_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late LocalDb db;
  late StaffStore store;

  setUp(() {
    db = LocalDb.open(':memory:');
    db.setOwnerUid('u1');
    store = StaffStore(SettingsRepository(db));
  });
  tearDown(() => db.close());

  String addAdmin(String username, String password) {
    final id = store.upsert(
      username: username,
      name: 'المدير',
      role: 'admin',
      perms: const {},
    );
    store.setPassword(id, password);
    return id;
  }

  group('م203/١ — الكلمةُ الجديدة تعمل والقديمة تسقط', () {
    test('تعيينٌ مباشر: الجديدة تُقبل والقديمة تُرفض', () {
      final id = addAdmin('admin', 'old-pass');
      expect(store.login('admin', 'old-pass').status, StaffLoginStatus.ok);

      store.adminResetPassword(id, 'new-pass');

      expect(store.login('admin', 'new-pass').status, StaffLoginStatus.ok);
      expect(store.login('admin', 'old-pass').status,
          StaffLoginStatus.wrongPassword,
          reason: 'القديمةُ لا تعمل بعد إعادة التعيين');
    });

    test('البصمةُ المكتوبة مغلَّفٌ صالح لا نصٌّ صريح', () {
      // 🔴 كلمةٌ بحروفٍ عربية: لا تظهر في base64 أصلاً — فالفحصُ حتميٌّ
      // لا رهانَ نرد. (كانت 'p1' تصادف وجودها في ~2% من الأملاح العشوائية
      // فتسقط الحزمةُ بلا عطلٍ حقيقي — تشويشُ بوّابةِ الخضار.)
      const pwd = 'سرّ-١';
      final id = addAdmin('admin', pwd);
      final row = SettingsRepository(db).get('staff:$id') as Map;
      final hash = '${row['hash']}';
      expect(hash.startsWith('pbkdf2\$sha256\$120000\$'), isTrue);
      expect(hash.contains(pwd), isFalse, reason: 'لا نصَّ صريحاً أبداً');
      expect(hash.length, 90, reason: 'نفس طول صفوف الإنتاج المقيسة');
      expect(verifyPassword(pwd, hash), isTrue);
    });

    test('مغلَّفٌ منكسر (هاشٌ فارغ) يُرفض — كان يقبل أي كلمة', () {
      // العطلُ الموثَّق في password_hash.dart: مغلَّفٌ بهاشٍ فارغ كان
      // يُقبل بأي كلمة. الحارسُ قائم — ونتحقق منه هنا أيضاً، ويحرسه
      // تعبيرٌ نظامي في الهجرة 0077 فلا يُكتب من اللوحة أصلاً.
      expect(verifyPassword('أي-شيء', 'pbkdf2\$sha256\$1\$c2FsdA==\$'),
          isFalse);
      expect(verifyPassword('', ''), isFalse);
    });
  });

  group('م203/٢ — بصمةُ pwdAt تُبطل الجلسات القائمة', () {
    test('تُبصَم عند كل تعيين وتتغيّر', () async {
      final id = addAdmin('admin', 'p1');
      final first = '${(SettingsRepository(db).get('staff:$id') as Map)['pwdAt']}';
      expect(first, isNot('null'));
      expect(first, isNot(''));

      await Future<void>.delayed(const Duration(milliseconds: 5));
      store.adminResetPassword(id, 'p2');
      final second =
          '${(SettingsRepository(db).get('staff:$id') as Map)['pwdAt']}';
      expect(second, isNot(first),
          reason: 'بصمةٌ ثابتة تعني جلسةً تنجو من تغيير الكلمة');
    });

    test('الحارسُ يقارن البصمتين: اختلافٌ ⇒ خروج', () {
      // نُحاكي منطق الحارس نفسه: الجلسةُ لقطةٌ قديمة، والصفُّ الحيّ أحدث.
      final id = addAdmin('admin', 'p1');
      final session =
          Map<String, Object?>.from(store.listAll().single);
      store.adminResetPassword(id, 'p2');
      final live = store.listActive().single;

      final changed =
          '${live['pwdAt'] ?? ''}' != '${session['pwdAt'] ?? ''}';
      expect(changed, isTrue, reason: 'الحارسُ يُخرج عند هذا الاختلاف');
    });

    test('بلا تغييرٍ لا خروج (لا إخراجٌ عبثي)', () {
      addAdmin('admin', 'p1');
      final session = Map<String, Object?>.from(store.listAll().single);
      final live = store.listActive().single;
      expect('${live['pwdAt'] ?? ''}' == '${session['pwdAt'] ?? ''}', isTrue);
    });

    test('حسابٌ قديم بلا بصمةٍ على الطرفين ⇒ لا خروج (توافقٌ للخلف)', () {
      // صفٌّ كُتب قبل م203: لا pwdAt في الصف ولا في الجلسة ⇒ متساويان.
      final id = store.upsert(
        username: 'legacy',
        name: 'قديم',
        role: 'admin',
        perms: const {},
      );
      final row = SettingsRepository(db).get('staff:$id') as Map;
      expect(row['pwdAt'], isNull, reason: 'لم تُعيَّن كلمةُ مرورٍ بعد');
      final session = Map<String, Object?>.from(store.listAll().single);
      final live = store.listActive().single;
      expect('${live['pwdAt'] ?? ''}' == '${session['pwdAt'] ?? ''}', isTrue,
          reason: 'لا يُخرَج مستخدمٌ قائم بمجرد الترقية');
    });

    test('الحارسُ في app_shell يفحص البصمة فعلاً', () {
      final src = File('lib/features/shell/app_shell.dart').readAsStringSync();
      expect(src.contains("live.single['pwdAt']"), isTrue);
      expect(src.contains('pwdChanged'), isTrue);
      expect(src.contains('if (live.isEmpty || pwdChanged)'), isTrue,
          reason: 'الخروجُ للحالتين: حُذف/أُوقف، أو غُيِّرت كلمتُه');
    });
  });

  group('م203/٣ — رمزُ الاسترداد: يعمل مرةً واحدة', () {
    test('الرمزُ الصحيح يعيد التعيين ثم يُستهلَك', () {
      final id = addAdmin('admin', 'p1');
      final code = store.setRecoveryCode(id);
      expect(code, isNotEmpty);

      // رمزٌ خطأ لا يفعل شيئاً.
      expect(store.resetPasswordWithRecovery(id, 'AAAA-AAAA-AAAA-AAAA', 'x'),
          isFalse);
      expect(store.login('admin', 'p1').status, StaffLoginStatus.ok,
          reason: 'الكلمةُ القديمة ما زالت عاملة — لم يُعَد التعيين');

      // والصحيحُ يعمل.
      expect(store.resetPasswordWithRecovery(id, code, 'p2'), isTrue);
      expect(store.login('admin', 'p2').status, StaffLoginStatus.ok);
      // ثم يُستهلَك: لا يعمل ثانيةً.
      expect(store.resetPasswordWithRecovery(id, code, 'p3'), isFalse,
          reason: 'استعمالٌ واحد — وإلا صار الرمزُ كلمةَ مرورٍ دائمة');
      expect(store.login('admin', 'p2').status, StaffLoginStatus.ok);
    });

    test('الرمزُ يُخزَّن مُجزّأً لا صريحاً، ويُقبل بأي تشكيل', () {
      final id = addAdmin('admin', 'p1');
      final code = store.setRecoveryCode(id);
      final row = SettingsRepository(db).get('staff:$id') as Map;
      final stored = '${row['recovery']}';
      expect(stored.startsWith('pbkdf2\$'), isTrue);
      expect(stored.contains(code.replaceAll('-', '')), isFalse,
          reason: 'الرمزُ نفسه لا يُخزَّن');
      // وأحرفٌ صغيرة وبلا شُرَط تُقبل (تطبيعٌ قبل التحقق).
      expect(store.verifyRecoveryCode(id, code.toLowerCase()), isTrue);
      expect(store.verifyRecoveryCode(id, code.replaceAll('-', '')), isTrue);
    });

    test('تعيينُ كلمةٍ جديدة مباشرةً لا يُبقي رمزاً معلَّقاً على الخادم', () {
      // العقدُ في الهجرة 0077: `p_hash` يُسقط `recovery`. نتحقق من نصّها.
      final sql = File('supabase/migrations/0077_admin_reset_staff_secret.sql')
          .readAsStringSync();
      expect(sql.contains("v_val - 'recovery'"), isTrue,
          reason: 'بيانان يفتحان الحساب خطرٌ — أحدهما يسقط');
    });
  });

  group('م203/٤ — عقودُ الهجرة: أمانٌ ونطاقٌ ضيّق', () {
    test('حرّاسُ الدالة: صلاحيةُ لوحة وحصرٌ بالحساب وتدقيق', () {
      final sql = File('supabase/migrations/0077_admin_reset_staff_secret.sql')
          .readAsStringSync();
      expect(sql.contains('public._admin_guard()'), isTrue);
      expect(sql.contains('where user_id = p_user and entity = '), isTrue,
          reason: 'الصفُّ مقيَّدٌ بالحساب فلا يُغيَّر حسابٌ آخر بالخطأ');
      expect(sql.contains('public.admin_audit'), isTrue);
      expect(sql.contains("'staff_password_reset'"), isTrue);
      expect(sql.contains("'staff_recovery_issued'"), isTrue);
      // ولا سرَّ في التدقيق.
      final auditStart = sql.indexOf('insert into public.admin_audit');
      final audit = sql.substring(auditStart, auditStart + 900);
      expect(audit.contains('p_hash is not null'), isTrue);
      expect(audit.contains("'hash'"), isFalse,
          reason: 'لا بصمةَ ولا ملحَ في سجل التدقيق');
      expect(audit.contains('p_recovery,'), isFalse);
    });

    test('لا تلمس الدالةُ اسمَ الدخول ولا الدور ولا الصلاحيات', () {
      final sql = File('supabase/migrations/0077_admin_reset_staff_secret.sql')
          .readAsStringSync();
      final i = sql.indexOf('if p_hash is not null then');
      final body = sql.substring(i, sql.indexOf('-- ساعةٌ تفوز'));
      for (final field in ["'username'", "'role'", "'perms'", "'active'"]) {
        expect(body.contains('jsonb_build_object($field'), isFalse,
            reason: '$field لا يُكتب — فلا صلاحيةٌ تُفقد بالخطأ');
      }
      expect(body.contains("jsonb_build_object('hash', p_hash)"), isTrue);
      expect(body.contains("jsonb_build_object('pwdAt'"), isTrue);
    });

    test('قراءةُ اللوحة لا تُصدّر أي سرّ', () {
      final sql = File('supabase/migrations/0077_admin_reset_staff_secret.sql')
          .readAsStringSync();
      final i = sql.indexOf('function public.admin_list_staff');
      final fn = sql.substring(i, sql.indexOf('revoke all on function', i));
      expect(fn.contains("->>'hash'"), isFalse,
          reason: 'اللوحة لا ترى بصمةَ كلمة المرور إطلاقاً');
      expect(fn.contains("->>'recovery'"), isFalse);
      expect(fn.contains("? 'recovery'"), isTrue, reason: 'الوجودُ فقط');
    });

    test('ساعةٌ تفوز حتماً: أكبرُ من الآن ومن ساعة الصف بعدّادٍ أعلى', () {
      final sql = File('supabase/migrations/0077_admin_reset_staff_secret.sql')
          .readAsStringSync();
      expect(sql.contains('v_ms := greatest('), isTrue);
      expect(sql.contains("|| ':panel'"), isTrue);
      expect(sql.contains(') + 1;'), isTrue,
          reason: 'عدّادٌ أعلى ⇒ يفوز ولو تساوت الملي ثانية');
    });
  });
}
