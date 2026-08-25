/// م209 — الربطُ الصريح بين «موظفِ الرواتب» و«حسابِ الدخول».
///
///  **الجذرُ المقيس قبل التعديل** (على الإنتاج، لا افتراضاً): النظامان بلا
///  حقلِ ربطٍ إطلاقاً، والجسرُ الوحيد بينهما تساوي الاسم الظاهر حرفياً في
///  `salaries_section.dart`. وقياسُ صفوف `sync_rows` الحيّة أعطى: موظفا
///  رواتبَ اثنان («محمد حسين» و«محمد») مقابل خمسةِ حساباتِ دخول، و**صفرَ**
///  تطابقٍ بالاسم — أي أن مفتاح «إيقاف حساب الدخول بالاسم نفسه» لا يظهر
///  لأحدٍ في الإنتاج كلِّه. الميزةُ لم تكن ناقصةً بل ميتة.
///
///  ولذلك تُثبت الاختباراتُ هنا **الجذر**: أن الربط بياناتٌ صريحةٌ تنجو
///  من إعادة تسمية الطرفين ومن الحفظ فوقها، لا مطابقةَ نصٍّ هشّة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/staff/staff_employee_link.dart';
import 'package:dental_clinic_flutter/features/staff/staff_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late StaffStore store;
  late StaffEmployeeLink link;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m209_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    db.setOwnerUid('u1');
    repos = Repositories(db);
    store = StaffStore(repos.settings);
    link = StaffEmployeeLink(store);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  String addEmployee(String name) {
    final id = genId();
    repos.employees.upsert({
      'id': id,
      'name': name,
      'role': 'تمريض',
      'base_salary': 1000,
      'active': 1,
    });
    return id;
  }

  String addStaff(String name, String username, {String role = 'staff'}) =>
      store.upsert(username: username, name: name, role: role);

  group('م209/١ — الربطُ حقلٌ صريح ينجو مما تكسره المطابقةُ بالاسم', () {
    test('حالةُ الإنتاج نفسُها: اسمان مختلفان ⇒ الربطُ يجدهما والاسمُ لا', () {
      // «محمد حسين» موظفُ رواتب، وحسابُ دخوله المستعمل فعلاً اسمُه «سالم».
      final emp = addEmployee('محمد حسين');
      final acc = addStaff('سالم', 'salem');

      // قبل الربط: لا اقتراحَ بالاسم أصلاً — وهذا هو الجذر.
      expect(link.suggestForEmployee('محمد حسين'), isEmpty);
      expect(link.staffForEmployee(emp), isNull);

      expect(link.link(acc, emp).ok, isTrue);
      final found = link.staffForEmployee(emp);
      expect(found, isNotNull);
      expect(found!['id'], acc);
      expect(found['username'], 'salem');
    });

    test('الربطُ ينجو من تعديل الحساب (upsert يدمج فوق القائم)', () {
      final emp = addEmployee('محمد حسين');
      final acc = addStaff('سالم', 'salem');
      link.link(acc, emp);

      // تعديلٌ كاملٌ من شاشة الإدارة: اسمٌ ودورٌ وصلاحياتٌ جديدة.
      store.upsert(
        id: acc,
        username: 'salem2',
        name: 'سالم الجديد',
        role: 'admin',
        perms: const {'print': true},
      );
      expect(link.staffForEmployee(emp)?['id'], acc,
          reason: 'الحفظُ فوق الحساب لا يجوز أن يمحو الربط');

      // وكذلك الإيقافُ الجزئي (م201) لا يمسّه.
      store.setActive(acc, false);
      expect(link.staffForEmployee(emp)?['id'], acc);
    });

    test('الربطُ ينجو من إعادة تسمية موظف الرواتب', () {
      final emp = addEmployee('محمد حسين');
      final acc = addStaff('سالم', 'salem');
      link.link(acc, emp);
      repos.employees.upsertLocal({'id': emp, 'name': 'م. محمد حسين'},
          base: repos.employees.getById(emp));
      expect(link.staffForEmployee(emp)?['id'], acc);
      expect(repos.employees.getById(emp)?['name'], 'م. محمد حسين');
    });

    test('لا يكتب إلا حقلَ الربط: لا هاشَ ولا صلاحيةَ ولا حالةَ نشاط', () {
      final emp = addEmployee('محمد');
      final acc = addStaff('سالم', 'salem');
      store.setPassword(acc, 'secret123');
      final before =
          Map<String, Object?>.from(store.settings.get(StaffStore.rowKey(acc)) as Map);

      link.link(acc, emp);
      final after =
          Map<String, Object?>.from(store.settings.get(StaffStore.rowKey(acc)) as Map);

      expect(after['hash'], before['hash']);
      expect(after['perms'], before['perms']);
      expect(after['active'], before['active']);
      expect(after['role'], before['role']);
      expect(after[kStaffEmployeeField], emp);
      // الفارقُ حقلٌ واحدٌ لا غير.
      expect(after.keys.toSet().difference(before.keys.toSet()),
          {kStaffEmployeeField});
    });
  });

  group('م209/٢ — حراسةُ ١:١ وفكُّ الربط', () {
    test('موظفٌ واحدٌ لا يُحجز بحسابين', () {
      final emp = addEmployee('محمد');
      final a = addStaff('سالم', 'salem');
      final b = addStaff('علي', 'ali');
      expect(link.link(a, emp).ok, isTrue);
      final res = link.link(b, emp);
      expect(res.ok, isFalse);
      expect(res.status, StaffLinkStatus.employeeTaken);
      expect(res.conflictStaffId, a, reason: 'تقول الواجهةُ مَن يحجزه');
      expect(link.staffForEmployee(emp)?['id'], a);
    });

    test('حسابٌ مرتبطٌ لا يُربط بموظفٍ ثانٍ قبل فكِّه', () {
      final e1 = addEmployee('محمد');
      final e2 = addEmployee('أحمد');
      final acc = addStaff('سالم', 'salem');
      expect(link.link(acc, e1).ok, isTrue);
      expect(link.link(acc, e2).status, StaffLinkStatus.staffTaken);

      link.unlink(acc);
      expect(link.staffForEmployee(e1), isNull);
      expect(link.link(acc, e2).ok, isTrue);
      expect(link.staffForEmployee(e2)?['id'], acc);
    });

    test('فكُّ الربط لا يحذف حساباً ولا موظفاً ولا يوقف شيئاً', () {
      final emp = addEmployee('محمد');
      final acc = addStaff('سالم', 'salem');
      link.link(acc, emp);
      link.unlink(acc);

      expect(store.listAll().length, 1);
      expect(store.listActive().length, 1);
      expect(repos.employees.getAllSorted().length, 1);
      expect(StaffEmployeeLink.isLinked(store.byUsername('salem')), isFalse);
    });

    test('الربطُ بحسابٍ غيرِ موجود يُرفض بلا كتابة', () {
      final emp = addEmployee('محمد');
      expect(link.link('لا-وجود-له', emp).status, StaffLinkStatus.staffNotFound);
      expect(link.staffForEmployee(emp), isNull);
    });
  });

  group('م209/٣ — المطابقةُ بالاسم اقتراحٌ مُطبَّعٌ عربياً لا جسرٌ خفيّ', () {
    test('الهمزةُ والتاءُ المربوطة لا تُسقط الاقتراح (كانت تُسقطه)', () {
      addEmployee('أسامة');
      final acc = addStaff('اسامه', 'osama');
      final s = link.suggestForEmployee('أسامة');
      expect(s.length, 1);
      expect(s.first['id'], acc);
    });

    test('الاقتراحُ يستبعد الحساباتِ المحجوزةَ لموظفين آخرين', () {
      final other = addEmployee('محمد');
      final acc = addStaff('محمد', 'mohamed');
      expect(link.suggestForEmployee('محمد').length, 1);
      link.link(acc, other);
      // صار محجوزاً ⇒ لا يُقترح لموظفٍ آخر يحمل الاسم نفسه.
      expect(link.suggestForEmployee('محمد'), isEmpty);
    });

    test('followerFor يميّز الصريحَ من المقترَح — وهذا ما يحكم التعليمَ سلفاً',
        () {
      final emp = addEmployee('سالم');
      final acc = addStaff('سالم', 'salem');
      final byName = link.followerFor({'id': emp, 'name': 'سالم'});
      expect(byName.account?['id'], acc);
      expect(byName.explicit, isFalse,
          reason: 'تطابقُ اسمٍ ⇒ اقتراحٌ لا يُعلَّم مربّعُه سلفاً');

      link.link(acc, emp);
      final byLink = link.followerFor({'id': emp, 'name': 'سالم'});
      expect(byLink.account?['id'], acc);
      expect(byLink.explicit, isTrue);
    });

    test('المرتبطُ الموقوفُ يُعرض لإعادة التفعيل لا للإيقاف', () {
      final emp = addEmployee('محمد حسين');
      final acc = addStaff('سالم', 'salem');
      link.link(acc, emp);
      store.setActive(acc, false);

      expect(link.followerFor({'id': emp, 'name': 'محمد حسين'}).account, isNull,
          reason: 'موقوفٌ سلفاً فلا يُعرض في حوار الإيقاف');
      final back =
          link.followerFor({'id': emp, 'name': 'محمد حسين'}, wantActive: false);
      expect(back.account?['id'], acc);
      expect(back.explicit, isTrue);
    });
  });

  group('م209/٤ — الحسابُ يعرف موظفَه، والواجهةُ تقولها في المنصّتين', () {
    test('selectableFor يُظهر غيرَ المحجوز ومعه المرتبطُ بهذا الموظف', () {
      final e1 = addEmployee('محمد');
      final e2 = addEmployee('أحمد');
      final a = addStaff('سالم', 'salem');
      final b = addStaff('علي', 'ali');
      link.link(a, e1);
      link.link(b, e2);

      final forE1 = link.selectableFor(e1).map((u) => u['id']).toSet();
      expect(forE1, {a}, reason: 'المرتبطُ به يظهر مُعلَّماً، والمحجوزُ لغيره لا');
      expect(link.linkedEmployeeIds(), {e1, e2});
    });

    test('ورقةُ الرواتب وشاشةُ الحسابات كلتاهما تعرضان الربط', () {
      final sal = File('lib/features/expenses/salaries_section.dart')
          .readAsStringSync();
      final users =
          File('lib/features/staff/staff_users_screen.dart').readAsStringSync();
      // نؤكّد على **النصِّ المعروض** لا على غياب كلمةٍ من الملف.
      expect(sal.contains("Key('emp-login-link-label')"), isTrue);
      expect(sal.contains("Key('emp-login-link')"), isTrue);
      expect(sal.contains("Key('emp-link-dialog')"), isTrue);
      expect(sal.contains("Text('حساب الدخول: غير مرتبط'"), isFalse,
          reason: 'النصُّ مُركَّبٌ في متغيّر label — لا نطالب بصياغةٍ حرفية');
      expect(sal.contains('حساب الدخول: غير مرتبط'), isTrue);
      expect(users.contains("Key('staff-linked-employee')"), isTrue);
      expect(users.contains('موظف الرواتب: '), isTrue);
      // ملفٌّ واحد للمنطق يقرؤه الطرفان (درس م205).
      expect(sal.contains("import '../staff/staff_employee_link.dart'"), isTrue);
      expect(users.contains("import 'staff_employee_link.dart'"), isTrue);
    });

    test('نسخةُ الكمبيوتر تستهلك القسمَ نفسَه بلا نسخةٍ ثانية', () {
      final desk = File('lib/features/desktop/screens/expenses_desktop.dart')
          .readAsStringSync();
      expect(desk.contains('SalariesSection()'), isTrue);
      final all = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          // ملفُّ التعريف نفسُه يحوي مُنشئَه — يُستثنى.
          .where((f) => !f.path.endsWith('staff_employee_link.dart'))
          .where((f) => f.readAsStringSync().contains('StaffEmployeeLink('))
          .map((f) => p.basename(f.path))
          .toSet();
      expect(all, {'salaries_section.dart'},
          reason: 'مُنشئُ الربط في مكانٍ واحد — والباقي يقرأ عبره');
    });
  });
}
