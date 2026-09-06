/// م201 — إيقافُ الموظف بدل حذفه، وحمايةُ المسحوبات، وقصرُ العمليات المالية
/// على الإدارة.
///
///  بلاغ المالك: «عند حذف موظف لديه مبالغ مسحوبة من راتبه، يجب عدم التعامل
///  مع الحذف بطريقة تؤدي إلى فقدان أو تشويه السجل المالي»، وقرارُه:
///  «اجعل إيقاف الموظف هو الخيار المفضّل للحفاظ على السجل التاريخي».
///
///  **ما وجدتُه بالقياس قبل التعديل:**
///   • العمود `active INTEGER DEFAULT 1` موجودٌ في المخطط ومسجَّلٌ في أعمدة
///     المستودع — لكنه يُكتب ثابتاً `1` **ولا يُقرأ في أي استعلام**. فالإيقاف
///     لم يكن ممكناً وإن بدا مهيَّأً. (ولذلك: **بلا هجرة**.)
///   • حوارُ الحذف كان يقول «تبقى سحوباته كسجلٍّ تاريخي» **بلا عددٍ ولا
///     مبلغ**، ولا يفحص وجودَ مسحوبات أصلاً.
///   • المسحوباتُ تصير **يتيمةً وغيرَ قابلةٍ للوصول**: تبقى في المجاميع
///     والتقارير وتختفي من واجهة الرواتب، ولا يمكن حذفها (زرُّها داخل ورقة
///     الموظف المحذوف).
///   • **ثغرةُ تحكّمٍ حقيقية:** الحذف ثم إعادة الإضافة يمنح معرّفاً جديداً
///     فتُصفَّر حصةُ السحب الشهرية التي وُجد `validateWithdrawal` لفرضها.
///   • وتناقضٌ صارخ: حذفُ **سحبٍ واحد** يطلب توقيع الإدارة، وحذفُ الموظف
///     الحامل لعشرين سحباً لا يطلب شيئاً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/expenses/salaries_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m201_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    db.setOwnerUid('u1');
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  String addEmployee(String name, double salary) {
    final id = genId();
    repos.employees.upsert({
      'id': id,
      'name': name,
      'role': 'تمريض',
      'base_salary': salary,
      'active': 1,
    });
    return id;
  }

  void addWithdrawal(String empId, double amount, String date) {
    repos.expenses.upsert({
      'id': genId(),
      'category': 'salary_withdrawal',
      'employee_id': empId,
      'title': 'سحب',
      'amount': amount,
      'date': date,
    });
  }

  group('م201/١ — الإيقاف يعمل فعلاً (العمود كان ميتاً)', () {
    test('الموقوف يغيب عن القائمة اليومية ويظهر في قائمة الإدارة', () {
      final a = addEmployee('سامر', 300000);
      final b = addEmployee('هدى', 250000);
      expect(repos.employees.getAllSorted().length, 2);

      repos.employees.setActive(a, false);

      // العملُ اليومي: النشطون وحدهم.
      final daily = repos.employees.getAllSorted();
      expect(daily.length, 1);
      expect('${daily.single['id']}', b);
      // الإدارة: الجميع.
      expect(repos.employees.getAllSorted(includeInactive: true).length, 2);
      // وقائمةُ الموقوفين وحدهم.
      final susp = repos.employees.getSuspended();
      expect(susp.length, 1);
      expect('${susp.single['name']}', 'سامر');
    });

    test('إعادةُ التفعيل تُرجعه كما كان', () {
      final a = addEmployee('سامر', 300000);
      repos.employees.setActive(a, false);
      expect(repos.employees.getAllSorted(), isEmpty);
      repos.employees.setActive(a, true);
      expect(repos.employees.getAllSorted().length, 1);
      expect(repos.employees.getSuspended(), isEmpty);
    });

    test('صفٌّ قديم بلا قيمة active يُعدّ نشطاً (توافقٌ للخلف)', () {
      final id = genId();
      db.execute(
        'INSERT INTO employees(id, name, base_salary, _deleted, _mod) '
        'VALUES (?, ?, ?, 0, ?)',
        [id, 'قديم', 100000, DateTime.now().millisecondsSinceEpoch],
      );
      expect(repos.employees.getAllSorted().length, 1,
          reason: 'الغيابُ ليس إيقافاً — لا يختفي موظفٌ قائم بالترقية');
      expect(repos.employees.isSuspended(repos.employees.getById(id)), isFalse);
    });

    test('الإيقاف لا يمسّ الراتب ولا المسحوبات ولا المجاميع', () {
      final a = addEmployee('سامر', 300000);
      addWithdrawal(a, 50000, '2026-08-05');
      addWithdrawal(a, 30000, '2026-08-09');
      final before = repos.expenses.categoryTotal('2026-08', 'salary_withdrawal');

      repos.employees.setActive(a, false);

      expect(repos.expenses.salaryWithdrawn('2026-08', a), 80000);
      expect(repos.expenses.salaryWithdrawals('2026-08', a).length, 2);
      expect(repos.expenses.categoryTotal('2026-08', 'salary_withdrawal'),
          before,
          reason: 'المالُ حقيقةٌ محاسبية — الإيقاف قرارُ عرضٍ لا محاسبة');
      final row = repos.employees.getById(a)!;
      expect(row['base_salary'], 300000);
    });
  });

  group('م201/٢ — الحذف يعرف ما يحذفه (كان أعمى)', () {
    test('عددُ ومجموعُ كل المسحوبات بلا قيدِ شهر', () {
      final a = addEmployee('سامر', 300000);
      addWithdrawal(a, 50000, '2026-06-10');
      addWithdrawal(a, 30000, '2026-07-03');
      addWithdrawal(a, 20000, '2026-08-01');
      final w = repos.expenses.salaryWithdrawalsAll(a);
      expect(w.count, 3, reason: 'ثلاثةٌ عبر ثلاثة أشهر — لا شهرٌ واحد');
      expect(w.total, 100000);
      // ومسحوباتُ الشهر المعروض وحدها أقل — ولذلك لم تكفِ للتحذير.
      expect(repos.expenses.salaryWithdrawn('2026-08', a), 20000);
    });

    test('موظفٌ بلا مسحوبات ⇒ صفرٌ صريح لا خطأ', () {
      final a = addEmployee('جديد', 100000);
      final w = repos.expenses.salaryWithdrawalsAll(a);
      expect(w.count, 0);
      expect(w.total, 0);
      expect(repos.expenses.salaryWithdrawalIds(a), isEmpty);
    });

    test('خيارُ «حذف المسحوبات» يحذفها كلها ويُنقص المجاميع', () {
      final a = addEmployee('سامر', 300000);
      addWithdrawal(a, 50000, '2026-08-05');
      addWithdrawal(a, 30000, '2026-08-09');
      expect(repos.expenses.categoryTotal('2026-08', 'salary_withdrawal'),
          80000);

      for (final id in repos.expenses.salaryWithdrawalIds(a)) {
        repos.expenses.delete(id);
      }
      repos.employees.delete(a);

      expect(repos.expenses.salaryWithdrawalsAll(a).count, 0);
      expect(repos.expenses.categoryTotal('2026-08', 'salary_withdrawal'), 0);
    });

    test('خيارُ «الإبقاء على المسحوبات» يُبقيها في السجل المالي', () {
      final a = addEmployee('سامر', 300000);
      addWithdrawal(a, 50000, '2026-08-05');
      repos.employees.delete(a);

      // الموظف اختفى، والمال باقٍ — وهذا هو الخيار الذي طلبه المالك صريحاً.
      expect(repos.employees.getAllSorted(includeInactive: true), isEmpty);
      expect(repos.expenses.categoryTotal('2026-08', 'salary_withdrawal'),
          50000);
      expect(repos.expenses.salaryWithdrawalsAll(a).count, 1,
          reason: 'مربوطةٌ بالمعرّف فتبقى قابلةً للتفتيش');
    });

    test('ثغرةُ تصفير حصة السحب: الإيقاف يحفظ المعرّف والحذف يفقده', () {
      final a = addEmployee('سامر', 100000);
      addWithdrawal(a, 100000, '2026-08-05'); // استنفد راتب الشهر
      expect(
        validateWithdrawal(
          amount: 1,
          remaining: salaryRemainingPolicy(
            carryover: false,
            baseSalary: 100000,
            withdrawnThisMonth: repos.expenses.salaryWithdrawn('2026-08', a),
            monthsElapsed: 1,
            cumulativeWithdrawn: 100000,
          ),
        ),
        isNotNull,
        reason: 'لا متبقٍّ ⇒ السحب مرفوض',
      );

      // الإيقافُ يحفظ المعرّف ⇒ الحصةُ تبقى مستنفدة.
      repos.employees.setActive(a, false);
      expect(repos.expenses.salaryWithdrawn('2026-08', a), 100000);

      // أما الحذفُ وإعادةُ الإضافة فتمنح معرّفاً جديداً بحصةٍ صفرية.
      repos.employees.delete(a);
      final b = addEmployee('سامر', 100000);
      expect(b, isNot(a));
      expect(repos.expenses.salaryWithdrawn('2026-08', b), 0,
          reason: 'هذه هي الثغرة — ولذلك الإيقافُ هو الخيار المفضَّل');
    });
  });

  group('م201/٣ — الحرّاس في الكود: الإدارة فقط، وحمايةُ الضغط الخاطئ', () {
    test('العمليات الأربع محكومةٌ بحارس الإدارة', () {
      final sal = File('lib/features/expenses/salaries_section.dart')
          .readAsStringSync();
      // حذفُ الموظف · تعديلُ الرواتب · حذفُ المسحوبات.
      final del = sal.indexOf('Future<void> _deleteEmployee');
      expect(sal.substring(del, del + 400).contains('_adminOnly(context)'),
          isTrue);
      final dlg = sal.indexOf('Future<void> _employeeDialog');
      expect(sal.substring(dlg, dlg + 700).contains('_adminOnly(context)'),
          isTrue, reason: 'تعديلُ الراتب كان بمفتاح «عرض» الرواتب');
      final wd = sal.indexOf('Future<void> _deleteWithdrawal');
      // م373 — النافذةُ 500 ← 700 **مواءمةً لشقيقتها أعلاه، لا إضعافاً**:
      // الادّعاءُ المحروسُ هو «حارسُ الإدارة موجودٌ قرب رأس الدالّة»، وحذفُه
      // ما زال يُسقط الاختبارَ كما كان. أمّا الرقمُ فبروكسي هشّ: سطرُ تعليقٍ
      // يُضاف فوقه كان يُسقط الاختبارَ بفارق **أربعة محارف** — ورسالةُ الفشل
      // تشير إلى «حارس الإدارة» بينما السببُ تعليقٌ لا علاقةَ له به.
      expect(sal.substring(wd, wd + 700).contains('_adminOnly(context)'),
          isTrue);
      // حذفُ المصروفات.
      final exp = File('lib/features/expenses/expense_list_section.dart')
          .readAsStringSync();
      expect(exp.contains('staffIsAdmin(cur)'), isTrue);
      expect(exp.contains('هذه العملية للإدارة فقط'), isTrue);
    });

    test('الوضعُ الفردي (بلا نظام موظفين) هو المالك فيُسمح له', () {
      final sal = File('lib/features/expenses/salaries_section.dart')
          .readAsStringSync();
      expect(sal.contains('kCurrentStaff == null || staffIsAdmin(kCurrentStaff)'),
          isTrue, reason: 'القاعدة المتبعة في التطبيق كله');
    });

    test('حوارُ الحذف يعرض المبلغ ويخيّر ويحمي ثلاث ثوانٍ', () {
      final sal = File('lib/features/expenses/salaries_section.dart')
          .readAsStringSync();
      expect(sal.contains('هذا الموظف لديه مبالغ مسحوبة من الراتب'), isTrue,
          reason: 'نصُّ المالك حرفياً');
      expect(sal.contains("Key('emp-delete-amount')"), isTrue);
      expect(sal.contains("Key('emp-delete-keep')"), isTrue);
      expect(sal.contains("Key('emp-delete-purge')"), isTrue);
      expect(sal.contains('static const int _armSeconds = 3'), isTrue,
          reason: 'حمايةٌ من الضغط الخاطئ — لا حذفَ بمجرد الضغط');
      // والزرّان معطَّلان قبل انقضاء المهلة.
      expect(sal.contains('armed ? () => Navigator.pop(context, \'keep\') : null'),
          isTrue);
      // وتوقيعُ الإدارة مطلوبٌ للحذف كما هو للسحب الواحد.
      final del = sal.indexOf('Future<void> _deleteEmployee');
      expect(sal.substring(del, del + 2600).contains('requestAdminSignature'),
          isTrue);
    });

    test('الإيقافُ هو الفعلُ الأساسي والحذفُ في قائمةٍ فرعية', () {
      final sal = File('lib/features/expenses/salaries_section.dart')
          .readAsStringSync();
      expect(sal.contains("Key('emp-suspend')"), isTrue);
      expect(sal.contains("Key('emp-reactivate')"), isTrue);
      expect(sal.contains("Key('emp-more')"), isTrue,
          reason: 'الحذفُ مُبعَدٌ داخل قائمة، لا زرٌّ مجاور');
      expect(sal.contains("Key('emp-show-suspended')"), isTrue,
          reason: 'إيقافٌ بلا سبيلٍ للوصول إليه فخّ');
      expect(sal.contains("Key('emp-suspended-badge')"), isTrue);
    });

    test('إيقافُ حساب الدخول المرافق يُعرض سؤالاً لا يُنفَّذ خفيةً', () {
      final sal = File('lib/features/expenses/salaries_section.dart')
          .readAsStringSync();
      expect(sal.contains("Key('emp-suspend-login')"), isTrue);
      // م209 — كان هنا تأكيدٌ على عبارة «لا حقلَ ربطٍ بينهما»: وصفٌ صادقٌ
      // يومَ كُتب، أبطلَه م209 حين أضاف الحقلَ الصريح. والشرطُ الذي وُجد
      // الاختبارُ لأجله باقٍ كما هو: الفعلُ يُعرض سؤالاً ولا يُنفَّذ خفيةً،
      // والمطابقةُ بالاسم — حين لا رابطَ — تُصرَّح بأنها تخمين.
      expect(sal.contains('تطابقٌ بالاسم لا ربطٌ صريح'), isTrue,
          reason: 'الاقتراحُ يُصرَّح بأنه اقتراح');
      expect(sal.contains('follower.explicit'), isTrue,
          reason: 'الربطُ الصريح هو ما يُعلَّم مربّعُه سلفاً، لا الاسم');
      final store = File('lib/features/staff/staff_store.dart')
          .readAsStringSync();
      expect(store.contains('void setActive(String id, bool active)'), isTrue);
      // ولا تكتب إلا `active` — فلا صلاحيةٌ تُفقد.
      final i = store.indexOf('void setActive(String id, bool active)');
      final fn = store.substring(i, i + 320);
      expect(fn.contains("'active': active"), isTrue);
      expect(fn.contains("'perms'"), isFalse);
    });
  });
}
