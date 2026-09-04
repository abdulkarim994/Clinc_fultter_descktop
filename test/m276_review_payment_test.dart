/// اختبارات م276/د — سجلُّ «مراجعة» **بلا نوعِ دفع**.
///
/// ## البلاغ
///
/// «عند اختيار مراجعة من زيارة جديدة / زيارة سريعة — الكاش والتحويل رمادي
/// بدون خيار… حالياً بضيف صفر كاش وهذا خطأ، ما لازم يضيف شي بنوع الدفع».
///
/// ## والعِلَّةُ: الواجهةُ صادقةٌ والكاتبُ لا يسمعها
///
/// م253/م254 أقفلا الحقلَ وأظهرا شارةً «لا دفع — مراجعة». لكنّ
/// `saveNewRecord` ظلّ يكتب `f.payment` — وقيمتُه الافتراضيةُ «كاش» —
/// فيُخزَّن صفٌّ بقيمةٍ **صفرٍ** ونوعِ دفعٍ **«كاش»**. فما يراه الطبيبُ على
/// الشاشة يخالف ما في القاعدة، والفرقُ يظهر متأخّراً في تقريرٍ مُصدَّر أو
/// في تصفيةِ «كاش» فيجد صفوفاً بصفر.
///
/// ## 🔴 والشرطُ الحاكم: **لا فلسَ يتحرّك**
///
/// أخطرُ ما في تعديلِ حقلِ دفعٍ أن يزحزح رقماً. و`home_logic` يتخطّى
/// معالجاتِ التوثيق **قبل** أيِّ جمع، فالصفرُ لم يكن يدخل مجموعَ «كاش»
/// أصلاً — لكنَّ «لم يكن يدخل» ادّعاءٌ يُثبَت لا يُقال. فنصفُ هذا الملف
/// **إثباتُ تساوٍ حقلاً بحقل** بين قاعدتين متطابقتين إلا في هذا الحرف:
/// واحدةٌ فيها الصفُّ القديم «كاش» والأخرى فيها الجديد الفارغ.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/locked_services.dart'
    show kReviewService;
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart'
    show Repositories;
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart'
    show financialStatement;
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:dental_clinic_flutter/features/records/record_saver.dart'
    hide JMap;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

typedef JMap = Map<String, Object?>;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m276_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  JMap config() => {
        'centerName': 'مركز الاختبار',
        'doctorPct': 50,
        'clinics': ['الصفوة'],
        'services': ['حشو', kReviewService],
        'payments': ['كاش', 'تحويل'],
      };

  // 🔴 قاعدةٌ **مستقلّةٌ** لكلِّ نداء: أوّلُ صياغةٍ أعطت الحاويتين المجلدَ
  // نفسَه، فبذرت الثانيةُ فوق الأولى وصار العدُّ ٤ بدل ٢ — مقارنةٌ بين
  // قاعدتين مختلفتي المحتوى لا بين سلوكين.
  var dbSeq = 0;
  ProviderContainer container() {
    final dir = Directory('${tmp.path}/db${dbSeq++}')..createSync();
    return ProviderContainer(overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(dir.path),
    ]);
  }

  /// يبذر يوماً واقعياً: دخلٌ كاشٌ + دخلٌ تحويلٌ + **مراجعةٌ بصفر**.
  void seed(ProviderContainer c) {
    final repos = c.read(reposProvider);
    final today = getCurrentDate();
    saveNewRecord(
        repos,
        config(),
        SaveRecordInput(
            name: 'سعاد',
            date: today,
            amount: 1200,
            clinic: 'الصفوة',
            service: 'حشو',
            payment: 'كاش'));
    saveNewRecord(
        repos,
        config(),
        SaveRecordInput(
            name: 'مازن',
            date: today,
            amount: 800,
            clinic: 'الصفوة',
            service: 'حشو',
            payment: 'تحويل'));
    saveNewRecord(
        repos,
        config(),
        SaveRecordInput(
            name: 'سعاد',
            date: today,
            amount: 0,
            clinic: 'الصفوة',
            service: kReviewService,
            // 🔴 الواجهةُ تُرسل الافتراضيَّ «كاش» لأن الحقلَ مقفولٌ ولا
            // يستطيع المستخدمُ تفريغَه — فالكاتبُ هو من يجب أن يتجاهله.
            payment: 'كاش'));
  }

  JMap reviewRow(Repositories repos) => repos.records
      .getAll()
      .firstWhere((r) => '${r['service']}' == kReviewService);

  group('م276/د — 🔴 لا نوعَ دفعٍ يُكتب لسجلِّ التوثيق', () {
    test('🔴 الصفُّ المحفوظ فارغُ الدفع رغم أن الواجهة أرسلت «كاش»', () {
      final c = container();
      addTearDown(c.dispose);
      seed(c);
      final r = reviewRow(c.read(reposProvider));
      expect('${r['payment'] ?? ''}', '',
          reason: 'صفٌّ يقول «كاش» عن دفعةٍ لم تقع — بلاغُ المالك حرفياً');
      expect(jsNumOr0(r['amount']), 0);
      expect(jsTruthy(r['isDebt']), isFalse,
          reason: 'ولا يصير ديناً بصفر (حارسُ م253 لا يُنقَض)');
    });

    test('وبقيةُ السجلات لم تُمسّ: كلٌّ يحمل دفعَه', () {
      final c = container();
      addTearDown(c.dispose);
      seed(c);
      final rows = c.read(reposProvider).records.getAll();
      expect(
          rows
              .where((r) => '${r['service']}' == 'حشو')
              .map((r) => '${r['payment']}')
              .toSet(),
          {'كاش', 'تحويل'},
          reason: 'الإصلاحُ خصَّ التوثيقَ وحدَه — أيُّ تعميمٍ يُفقد النظامَ '
              'تصنيفَ دخله');
    });
  });

  group('م276/د — 🔴 إثباتُ التساوي المالي: لا فلسَ تحرّك', () {
    /// يعيد بصمةً ماليةً شاملةً لليوم: كلُّ ما يقرأ `payment`.
    JMap fingerprint(Repositories repos) {
      final recs = repos.records.getAll();
      final pros = repos.prosthetics.getAll();
      final debts = repos.debts.getAll();
      final rows = todayLedgerRows(recs, pros, debts);
      final t = ledgerTotals(rows);
      final today = getCurrentDate();
      return {
        'ledger.count': t.count,
        'ledger.value': t.value,
        'ledger.paid': t.paid,
        'ledger.remaining': t.remaining,
        'ledger.expense': t.expense,
        'ledger.net': t.net,
        'ledger.paidBy': Map<String, num>.from(t.paidBy),
        'ledger.expenseBy': Map<String, num>.from(t.expenseBy),
        'ledger.netCash': t.netOf('كاش'),
        'ledger.netXfer': t.netOf('تحويل'),
        'ledger.payOptions': ledgerPayOptions(rows),
        'today.income': [
          for (final g in todayIncomeByClinic(recs, pros))
            '${g.clinic}=${g.total}',
        ],
        'range.income': [
          for (final g in incomeByClinicRange(recs, pros,
              from: today, to: today))
            '${g.clinic}=${g.total}',
        ],
        'range.cashOnly': [
          for (final g in incomeByClinicRange(recs, pros,
              from: today, to: today, payment: 'كاش'))
            '${g.clinic}=${g.total}',
        ],
        'statement': [
          for (final g in financialStatement(recs, pros, debts,
              from: today, to: today))
            '${g.clinic}=${g.total}',
        ],
      };
    }

    /// القاعدةُ نفسُها بالضبط، إلا أنّ صفَّ المراجعة يحمل السلوكَ القديم.
    JMap fingerprintWithLegacyRow() {
      final c = container();
      addTearDown(c.dispose);
      seed(c);
      final repos = c.read(reposProvider);
      final r = reviewRow(repos);
      repos.records.upsertLocal({...r, 'payment': 'كاش'});
      expect('${reviewRow(repos)['payment']}', 'كاش',
          reason: 'لم يُثبَّت الصفُّ القديم ⇒ المقارنةُ تقارن نفسَها بنفسها '
              'فتنجح دائماً بلا معنى');
      return fingerprint(repos);
    }

    test('🔴 كلُّ رقمٍ ماليٍّ متطابقٌ حرفاً بحرف قبل الإصلاح وبعده', () {
      final legacy = fingerprintWithLegacyRow();

      final c2 = container();
      addTearDown(c2.dispose);
      seed(c2);
      final fixed = fingerprint(c2.read(reposProvider));

      expect(fixed.keys.toSet(), legacy.keys.toSet());
      for (final k in legacy.keys) {
        expect(fixed[k], legacy[k],
            reason: '🔴 تغيّر «$k» بتغيير حرفٍ لا مالَ فيه — '
                'قديم=${legacy[k]} · جديد=${fixed[k]}');
      }
      // ولا يكون التطابقُ بسبب فراغِ البصمة: لا بدّ أنّ فيها مالاً.
      expect(legacy['ledger.paid'], 2000,
          reason: 'البصمةُ لا تحمل مالاً ⇒ التساوي بلا قيمة');
      expect((legacy['ledger.paidBy']! as Map)['كاش'], 1200);
      expect((legacy['ledger.paidBy']! as Map)['تحويل'], 800);
    });

    test('🔴 ولا تظهر «مراجعة» في قائمة طرق الدفع للتصفية', () {
      final c = container();
      addTearDown(c.dispose);
      seed(c);
      final repos = c.read(reposProvider);
      final opts = ledgerPayOptions(todayLedgerRows(
          repos.records.getAll(),
          repos.prosthetics.getAll(),
          repos.debts.getAll()));
      expect(opts.contains(''), isFalse,
          reason: 'خيارُ تصفيةٍ فارغُ الاسم في القائمة = زرٌّ بلا معنى');
    });
  });

  group('م276/د — حرّاسٌ بنيويّون', () {
    test('🔴 لا نداءَ ثانٍ يكتب `f.payment` خامّاً في مسار الصفوف', () {
      // شاهدٌ سالب: إصلاحُ فرعٍ وترْكُ توأمِه هو النمطُ الذي تكرّر
      // (§17-٣). فالفحصُ **عدُّ** المواضع لا وجودُ الإصلاح.
      final live = File('lib/features/records/record_saver.dart')
          .readAsLinesSync()
          .where((l) {
            final t = l.trimLeft();
            return !t.startsWith('//') && !t.startsWith('///');
          })
          .join('\n');
      expect(live.contains("'payment': f.isDebt ? 'دين' : f.payment,"), isFalse,
          reason: 'بقي فرعٌ يكتب الدفعَ بلا نظرٍ إلى «مراجعة»');
      final n = 'payment'.allMatches(live).length;
      expect(n, greaterThan(0));
      expect(live.contains("final payMethod = isDoc ? '' :"), isTrue,
          reason: 'مصدرُ الحقيقة الواحد لنوع الدفع اختفى');
      expect("'payment': payMethod,".allMatches(live).length, 2,
          reason: 'المسارانِ (سجلٌ عاديٌّ وتركيبة) يقرآن المصدرَ نفسَه — '
              'لا واحدٌ منهما');
    });
  });
}
