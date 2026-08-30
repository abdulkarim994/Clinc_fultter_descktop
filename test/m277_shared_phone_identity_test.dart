/// اختبارات م277 — 🔴 **الهاتفُ وحدَه ليس هويةً.**
///
/// ## البلاغُ وصورتاه
///
/// المالك (2026-08-30، حساب `dam3t7zn995@gmail.com`): «عماد المحمد يلي آخر
/// رقمه 628 فقط عامل تحاليل… بروح عالتانين بدي أعمله تحاليل بقلّي لا يمكن
/// مع أنهم أشخاص تانيين، شو السبب؟ وممكن الإصلاح بشكل حقيقي بدون ترقيع».
///
/// ## والقياسُ قلب التشخيصَ رأساً على عقب
///
/// ظننتُ — ومعي بلاغُه الأوّل — أنّ العلّة في **تشابه الأسماء**. فقرأتُ
/// قاعدته الحقيقية، فإذا الحاجبُ في كلِّ حالةٍ **اسمٌ مختلفٌ تماماً**:
///
/// | المريض | الحاجب | التاريخ |
/// |---|---|---|
/// | «عماد المحمد» 0934619622 | **«محمد علي حسين»** بنفس الرقم | 2026-08-20 |
/// | «محمد احمد المحمد» 0919292258 | **«محمد»** بنفس الرقم | 2026-08-09 |
///
/// وتاريخُ ٢٠٢٦-٠٨-٠٩ هو حرفياً ما ظهر في صورة المالك. فالأسماءُ لم تكن
/// السبب: **الرقمُ المشترك اعتُبر برهانَ هوية**.
///
/// ## 🔴 والقاعدةُ المخروقة قاعدةُ التطبيق نفسِه
///
/// هويةُ المريض هنا مفتاحٌ **مركَّب**: `p:<هاتف>:<اسم>` (`patientKeyFor`).
/// وقائمةُ المرضى تعرض هؤلاء بطاقاتٍ منفصلة. فبوابةٌ تحكم بجزءٍ من المفتاح
/// تخالف كلَّ شاشةٍ أخرى في التطبيق — وهذا هو التناقض، لا حالةٌ طرفية.
///
/// وفي العيادة خطُّ هاتفٍ واحدٍ لأسرةٍ كاملةٍ أمرٌ عاديّ. فتحليلُ ابنٍ كان
/// **يقفل الأسرةَ كلَّها أربعة أشهر بحجبٍ لا يُتجاوَز**.
///
/// ## ولماذا تحذيرٌ لا سماحٌ صامت
///
/// الرقمُ المشترك **معلومةٌ حقيقيةٌ** تستحق أن تُقال — قد يكون خطأَ إدخالٍ
/// في الاسم فعلاً. لكنّها **ظنٌّ لا يقين**، وعقيدةُ هذه الوحدة المكتوبة منذ
/// م187: «حجبٌ قاطعٌ للمؤكَّد، وتحذيرٌ قابلٌ للتجاوز للمظنون». فالتصنيفُ
/// عاد إلى مكانه الصحيح، والرسالةُ صارت **تُسمّي صاحبَ الرقم الآخر** بدل
/// تاريخٍ مجرَّدٍ لا يعرف الطبيبُ مصدره.
library;

import 'dart:convert' show LineSplitter;
import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart'
    show arNorm, normPhone;
import 'package:dental_clinic_flutter/features/settings/analyses3.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

JMap tri({
  required String name,
  required String date,
  String? phone,
  String? patientId,
}) =>
    {
      'id': 'a-$name-$date',
      'isAnalysis': 1,
      'analysisName': kTriAnalysesName,
      'name': name,
      'patient_name': name,
      'date': date,
      'phone': ?phone,
      'patient_id': ?patientId,
    };

TriGate gate(
  List<JMap> rows, {
  required String name,
  required String phone,
  String? patientId,
  String today = '2026-08-30',
  num months = 4,
}) =>
    triRepeatGate(
      scan: scanTriAnalyses(rows,
          patientId: patientId ?? 'p:${normPhone(phone)}:$name',
          patientName: name,
          phone: phone,
          normalize: arNorm,
          normPhone: normPhone),
      today: today,
      repeatMonths: months,
    );

void main() {
  // ══════════════════════════════════════════════════════════════════
  //  أ) الحالةُ المُبلَّغةُ حرفياً — بصفوفٍ منسوخةٍ من قاعدة المالك
  // ══════════════════════════════════════════════════════════════════
  group('م277/أ — 🔴 صفوفُ المالك الحقيقية لا تَحجب بعد اليوم', () {
    /// منسوخةٌ من `sync_rows` لحساب `dam3t7zn995@gmail.com` (قياسٌ لا تأليف).
    final real = <JMap>[
      tri(
          name: 'محمد',
          date: '2026-08-09',
          patientId: 'p:919292258:محمد'), // بلا عمود هاتف — الرقمُ في المعرّف
      tri(name: 'باسم', date: '2026-08-11', patientId: 'p:934619621:باسم'),
      tri(
          name: 'عماد المحمد',
          date: '2026-08-17',
          patientId: 'عماد المحمد'), // معرّفٌ بالاسم المجرَّد (صفٌّ قديم)
      tri(
          name: 'محمد علي حسين',
          date: '2026-08-20',
          phone: '934619622',
          patientId: 'p:934619622:محمد علي حسين'),
    ];

    test('🔴 «عماد المحمد» 622 — كان يُحجب بسبب «محمد علي حسين»', () {
      final g = gate(real, name: 'عماد المحمد', phone: '0934619622');
      expect(g.isBlocked, isFalse,
          reason: 'حجبٌ قاطعٌ لا يُتجاوَز بسبب مريضٍ **اسمُه مختلفٌ تماماً** '
              'يتشارك الرقم — هذا بلاغُ المالك حرفياً');
      expect(g.isWarning, isTrue,
          reason: 'ولا يُسمح صامتاً: الرقمُ المشترك معلومةٌ تُقال');
      expect(g.message.contains('محمد علي حسين'), isTrue,
          reason: 'رسالةٌ لا تقول **من** يحجب تُبقي العطلَ عطلاً في نظر '
              'الطبيب ولو زال الحجب');
    });

    test('🔴 «محمد احمد المحمد» 258 — وتاريخُ صورة المالك ٢٠٢٦-٠٨-٠٩', () {
      final g = gate(real, name: 'محمد احمد المحمد', phone: '0919292258');
      expect(g.isBlocked, isFalse);
      expect(g.message.contains('2026-08-09'), isTrue,
          reason: 'هذا التاريخُ بعينه ظهر في صورة الحجب — فالمطابقةُ '
              'إعادةُ إنتاجٍ لا محاكاة');
      expect(g.message.contains('«محمد»'), isTrue);
    });

    test('و«عماد المحمد» 628 و621: تحذيرُ السميِّ كما كان (لم نُلغِ شيئاً)', () {
      for (final ph in ['0934619628', '0934619621']) {
        final g = gate(real, name: 'عماد المحمد', phone: ph);
        expect(g.isWarning, isTrue, reason: 'الرقم $ph');
        expect(g.message.contains('بنفس الاسم'), isTrue,
            reason: 'صفُّ عمادٍ القديمُ بلا هاتفٍ ⇒ تطابقُ اسمٍ مظنون');
      }
    });

    test('ومريضٌ لا رقمَ له مشتركٌ ولا اسمَ ⇒ مسموحٌ بلا أيِّ نافذة', () {
      final g = gate(real, name: 'محمد احمد المحمد', phone: '0919292256');
      expect(g.isAllowed, isTrue);
    });
  });

  // ══════════════════════════════════════════════════════════════════
  //  ب) القاعدةُ الجديدة مضبوطةٌ في الاتجاهين
  // ══════════════════════════════════════════════════════════════════
  group('م277/ب — 🔴 الحجبُ يبقى لما هو حجبٌ حقاً', () {
    test('🔴 نفسُ الهاتف **ونفسُ الاسم** ⇒ حجبٌ (هو هو)', () {
      final rows = [
        tri(name: 'سعاد علي', date: '2026-08-20', phone: '0911222333'),
      ];
      final g = gate(rows, name: 'سعاد علي', phone: '0911222333');
      expect(g.isBlocked, isTrue,
          reason: '🔴 لو تحوّل هذا إلى تحذيرٍ لسقطت القاعدةُ كلُّها: كلُّ '
              'مريضٍ يعيد تحليلَه بالضغط على «متابعة»');
    });

    test('🔴 ونفسُ المعرّف الكامل ⇒ حجبٌ ولو غاب عمودُ الهاتف', () {
      final rows = [
        tri(name: 'سعاد علي', date: '2026-08-20', patientId: 'p:911222333:سعاد علي'),
      ];
      expect(
          gate(rows,
                  name: 'سعاد علي',
                  phone: '',
                  patientId: 'p:911222333:سعاد علي')
              .isBlocked,
          isTrue);
    });

    test('وهاتفان مختلفان ⇒ لا شيء إطلاقاً (م187 لم يُنقَض)', () {
      final rows = [
        tri(name: 'سعاد علي', date: '2026-08-20', phone: '0911222333'),
      ];
      expect(gate(rows, name: 'سعاد علي', phone: '0911999888').isAllowed,
          isTrue);
    });

    test('🔴 والأسرةُ ذاتُ الخطِّ الواحد: خمسةُ أفرادٍ لا يقفل أحدُهم الباقين',
        () {
      // الحالةُ التي جعلت الحجبَ خطأً في التصميم لا في الحالة الطرفية.
      final rows = [
        tri(name: 'أحمد سالم', date: '2026-08-01', phone: '0912345678'),
      ];
      for (final n in ['فاطمة سالم', 'خالد سالم', 'ليلى سالم', 'سالم أحمد']) {
        final g = gate(rows, name: n, phone: '0912345678');
        expect(g.isBlocked, isFalse,
            reason: 'فردُ أسرةٍ «$n» محجوبٌ أربعةَ أشهرٍ بلا مخرج');
        expect(g.isWarning, isTrue);
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════
  //  ج) الحفرةُ الثانية: مؤكَّدٌ يختفي خلف مظنونٍ أحدث
  // ══════════════════════════════════════════════════════════════════
  group('م277/ج — 🔴 المسحُ يحمل الاثنين والبوابةُ وحدَها تقرّر', () {
    test('🔴 مؤكَّدٌ قديمٌ لا يختفي خلف مظنونٍ أحدث', () {
      // كان المسحُ يُرجع **الأحدثَ وحدَه**: فتحليلُ نفسِ الشخص (مؤكَّد،
      // 08-05) يختفي خلف تحليلِ سميٍّ بلا هاتف (مظنون، 08-25) فيهبط
      // الحجبُ إلى تحذيرٍ يُضغط عليه «متابعة» — ثغرةٌ صامتة.
      final rows = [
        tri(name: 'نور حسن', date: '2026-08-05', phone: '0913000111'),
        tri(name: 'نور حسن', date: '2026-08-25'), // سميٌّ بلا هاتف
      ];
      final g = gate(rows, name: 'نور حسن', phone: '0913000111');
      expect(g.isBlocked, isTrue,
          reason: 'المؤكَّدُ داخل المدة يجب أن يحجب مهما كان أحدثُ منه');
      expect(g.message.contains('2026-08-05'), isTrue,
          reason: 'والتاريخُ المعروضُ تاريخُ الحاجب لا تاريخُ غيره');
    });

    test('🔴 والعكسُ محروسٌ: مؤكَّدٌ **خارج** المدة لا يبتلع تحذيراً داخلها',
        () {
      // تفضيلُ المؤكَّد مطلقاً كان سيقول «مسموح» هنا ويُسقط التحذير.
      final rows = [
        tri(name: 'نور حسن', date: '2026-01-05', phone: '0913000111'),
        tri(name: 'نور حسن', date: '2026-08-25'),
      ];
      final g = gate(rows, name: 'نور حسن', phone: '0913000111');
      expect(g.isAllowed, isFalse,
          reason: 'ضاع تحذيرُ السميِّ الواقعِ داخل المدة');
      expect(g.isWarning, isTrue);
      expect(g.message.contains('2026-08-25'), isTrue);
    });

    test('وكلاهما خارج المدة ⇒ مسموح', () {
      final rows = [
        tri(name: 'نور حسن', date: '2026-01-05', phone: '0913000111'),
        tri(name: 'نور حسن', date: '2026-02-25'),
      ];
      expect(gate(rows, name: 'نور حسن', phone: '0913000111').isAllowed,
          isTrue);
    });
  });

  // ══════════════════════════════════════════════════════════════════
  //  د) الكاتبُ والبوابةُ حكمٌ واحد (§17-٣ · قاعدةُ م189)
  // ══════════════════════════════════════════════════════════════════
  group('م277/د — حرّاسٌ بنيويّون', () {
    test('🔴 لا مصدرَ ثانٍ للقرار: كلُّ المنادين يمرّون بالمسح نفسِه', () {
      var callers = 0;
      for (final f in [
        'lib/features/records/analysis_actions.dart',
        'lib/features/records/record_saver.dart',
      ]) {
        final live = _liveCode(f);
        callers += 'scan: scanTriAnalyses('.allMatches(live).length;
        expect(live.contains('hit: lastTriAnalysisHit('), isFalse,
            reason: 'بقي منادٍ على المسار القديم ⇒ الكاتبُ يحكم بغير حكم '
                'البوابة (قاعدةُ م189 المكتوبة في الملف نفسِه)');
      }
      expect(callers, 3,
          reason: 'ثلاثةُ مواضعَ بالجرد: البوابةُ + الكاتبان. تغيُّرُ العدد '
              'يعني مساراً جديداً لم يُراجَع');
    });

    test('🔴 والتصنيفُ لا يعتمد على الهاتف وحدَه في الشيفرة الحية', () {
      final live = _liveCode('lib/features/settings/analyses3.dart');
      expect(live.contains('strongId || (samePhone && sameName)'), isTrue,
          reason: 'عادت «هويةٌ مؤكَّدة» تُشتقّ من الهاتف وحدَه');
      expect(live.contains('final certain = strongId || samePhone;'), isFalse,
          reason: 'عاد السطرُ الأصليُّ الذي سبّب البلاغ');
    });

    test('و`certain` مشتقٌّ من النوع لا حقلٌ مستقلٌّ يتباعد عنه', () {
      final live = _liveCode('lib/features/settings/analyses3.dart');
      expect(live.contains('bool get certain => kind == TriMatchKind.identity;'),
          isTrue,
          reason: 'حقلٌ مستقلٌّ يُضبط يدوياً يتباعد عن النوع مع أوّل تعديل');
    });
  });
}

/// م244 — الحرّاسُ يقرأون الشيفرةَ الحيّة وحدَها (التعليقُ يُخدع).
String _liveCode(String path) => (const LineSplitter())
    .convert(File(path).readAsStringSync())
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');
