/// م191/ب-١ — **الموجة المالية**: الإنفاذ في منطق الفعل لا في إخفاء الزر.
///
/// الجرد كشف أن حراسة التطبيق كلها في طبقة الواجهة و**صفرَ إنفاذٍ في
/// المستودعات**، وأن أخطر الأفعال المالية إمّا محروسةٌ بإخفاء زرٍّ فقط
/// (حذف الدَّين بسلسلته · المسامحة · تعديل الدين · تعديل/حذف بند تحليل)
/// أو **بلا أي فحصٍ إطلاقاً** (إلغاء دفعةٍ مسجَّلة).
///
/// وكشف أخطر من ذلك: **صفر اختبارٍ في الحزمة كلها يثبت أن موظفاً مقيّداً
/// يُمنَع من شيء**. كل الاختبارات القائمة تعمل بجلسةٍ فارغة (`kCurrentStaff
/// = null`) حيث `staffAllowed` يفشل **مفتوحاً** عمداً — فالحراسة كانت
/// تُكتب ولا تُختبر. هذا الملف يسدّ الثغرتين معاً.
///
/// القاعدة المحروسة هنا: دوال المال في `debt_actions.dart` ترفض بنفسها
/// وتُبلّغ المنادي (null / صفر / false) — فأي منادٍ جديد محروسٌ سلفاً،
/// ولا يعتمد المنعُ على وجود زرٍّ مخفيٍّ في شاشةٍ بعينها.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/finance/debt_actions.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show kCurrentStaff;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

/// موظفٌ مقيّد: يقبض الدفعات ولا يديرها (لا تعديل ولا مسامحة ولا حذف).
const _cashier = <String, Object?>{
  'id': 'u-cashier',
  'username': 'cashier',
  'name': 'موظف قبض',
  'role': 'staff',
  'perms': <String, Object?>{'debts.pay': true, 'debts.manage': false},
};

/// موظفٌ يملك إدارة الديون.
const _manager = <String, Object?>{
  'id': 'u-manager',
  'username': 'manager',
  'name': 'موظف إدارة ديون',
  'role': 'staff',
  'perms': <String, Object?>{'debts.pay': true, 'debts.manage': true},
};

/// إدارة — تملك كل شيء بلا تعداد.
const _admin = <String, Object?>{
  'id': 'u-admin',
  'username': 'admin',
  'name': 'الإدارة',
  'role': 'admin',
  'perms': <String, Object?>{},
};

void main() {
  late Directory tmp;
  late ProviderContainer c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m191b_');
    c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    kCurrentStaff = null;
  });
  tearDown(() {
    kCurrentStaff = null;
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  JMap config() => {
        'centerName': 'م',
        'clinics': ['ع1'],
        'services': ['حشو'],
        'payments': ['كاش', 'تحويل'],
      };

  /// دَينٌ عاديٌّ بإجمالي 1000 وسجلٍ أصليٍّ مرتبط.
  String seedDebt() {
    final repos = c.read(reposProvider);
    repos.records.upsertLocal({
      'id': 'rec-1',
      'name': 'سالم',
      'date': '2026-08-01',
      'amount': 1000,
      'clinic': 'ع1',
      'service': 'حشو',
      'payment': 'كاش',
    });
    repos.debts.upsertLocal({
      'id': 'debt-1',
      'name': 'سالم',
      'phone': '0910000000',
      'type': 'regular',
      'recordId': 'rec-1',
      'totalAmount': 1000,
      'total': 1000,
      'paidAmount': 0,
      'remaining': 1000,
      'status': 'open',
      'clinic': 'ع1',
      'installments': const <Object?>[],
    });
    return 'debt-1';
  }

  /// يسدّد قسطاً ويعيد معرّفه — لاختبار إلغاء دفعةٍ مسجَّلة.
  String payOne(String debtId) {
    final repos = c.read(reposProvider);
    payDebtInstallment(repos, config(), repos.debts.getById(debtId)!,
        amount: 200, date: '2026-08-02', payment: 'كاش');
    final d = repos.debts.getById(debtId)!;
    final insts = (d['installments'] as List).cast<Object?>();
    return '${(insts.last as Map)['id']}';
  }

  num remainingOf(String debtId) {
    final d = c.read(reposProvider).debts.getById(debtId);
    return (d?['remaining'] as num?) ?? -1;
  }

  // ═══════════════════════════════════════════════════════════════════
  group('م191/ب-١ — الموظف المقيّد يُمنَع فعلياً (لا إخفاءً)', () {
    test('حذف الدَّين بسلسلته: مرفوضٌ والبيانات كلها باقية', () {
      final id = seedDebt();
      kCurrentStaff = _cashier;

      expect(deleteDebtCascade(c.read(reposProvider), id), 0,
          reason: 'يعيد صفراً — لم يُحذف شيء');

      final repos = c.read(reposProvider);
      expect(repos.debts.getById(id), isNotNull, reason: 'الدَّين باقٍ');
      expect(repos.records.getById('rec-1'), isNotNull,
          reason: 'السجل الأصلي باقٍ — والحذف كان يمحوه معه');
    });

    test('المسامحة بالمتبقي: مرفوضةٌ والمتبقي كما هو', () {
      final id = seedDebt();
      kCurrentStaff = _cashier;

      expect(forgiveDebt(c.read(reposProvider), config(), id), isNull);
      expect(remainingOf(id), 1000, reason: 'لم تُشطب الذمّة');
    });

    test('تعديل بيانات الدين: مرفوضٌ ولا يمسّ الإجمالي ولا الاسم', () {
      final id = seedDebt();
      kCurrentStaff = _cashier;

      final ok = editDebt(c.read(reposProvider), config(), id,
          name: 'اسمٌ مدسوس', phone: '0911111111', notes: '', total: 5);

      expect(ok, isFalse);
      final d = c.read(reposProvider).debts.getById(id)!;
      expect(d['name'], 'سالم');
      expect(d['totalAmount'], 1000);
    });

    test('إلغاء دفعةٍ مسجَّلة: مرفوضٌ والمال يبقى مقبوضاً', () {
      final id = seedDebt();
      final instId = payOne(id); // بجلسةٍ فارغة (مسموح)
      expect(remainingOf(id), 800);

      kCurrentStaff = _cashier;
      expect(
          cancelDebtInstallment(c.read(reposProvider), config(), id, instId),
          isFalse,
          reason: 'كان بلا أي فحص — وهو سيناريو التلاعب بعينه');
      expect(remainingOf(id), 800, reason: 'لم يُعكس شيء');
    });

    test('القبض نفسه يبقى مسموحاً له — المنع دقيقٌ لا شامل', () {
      final id = seedDebt();
      kCurrentStaff = _cashier;

      final repos = c.read(reposProvider);
      payDebtInstallment(repos, config(), repos.debts.getById(id)!,
          amount: 300, date: '2026-08-03', payment: 'كاش');

      expect(remainingOf(id), 700,
          reason: 'debts.pay ممنوحة ⇒ القبض يعمل');
    });
  });

  // ═══════════════════════════════════════════════════════════════════
  group('م191/ب-١ — صاحب الصلاحية والإدارة لا يتأثران', () {
    test('موظفٌ يملك debts.manage: المسامحة والحذف يعملان', () {
      final id = seedDebt();
      kCurrentStaff = _manager;

      expect(forgiveDebt(c.read(reposProvider), config(), id), 0,
          reason: 'الإجمالي = المدفوع (صفر) بعد المسامحة');
      expect(deleteDebtCascade(c.read(reposProvider), id), greaterThan(0));
      expect(c.read(reposProvider).debts.getById(id), isNull);
    });

    test('الإدارة تمرّ بلا تعداد صلاحيات', () {
      final id = seedDebt();
      kCurrentStaff = _admin;
      expect(deleteDebtCascade(c.read(reposProvider), id), greaterThan(0));
    });

    test('بلا جلسة (الطبيب المنفرد والاختبارات): سماحٌ كامل — لم يتغيّر',
        () {
      final id = seedDebt();
      expect(kCurrentStaff, isNull);
      expect(deleteDebtCascade(c.read(reposProvider), id), greaterThan(0),
          reason: 'فشلٌ مفتوحٌ مقصود — وضع الطبيب المنفرد');
    });
  });
}
