/// م212 — الحجزُ (الدور والتقليدي) لا يقترح عياداتِ القراءة-فقط أهدافاً.
///
///  **توقّعُ المالك المؤكَّد:** عند التخفيض (5→1) تصير 4 عياداتٍ قراءةً-
///  فقط، فيجب أن تختفي من خيارات **الحجز الجديد** في النظامين — مع بقاء
///  حجوزاتها القديمة مرئيةً، وتبويبِ الدور المحميّ **للعرض فقط** («يرى
///  ولا يضيف» — قرار المالك).
///
///  **الجذرُ المقيس:** صفرُ ذكرٍ لقائمة القابلة للكتابة في شاشات الحجز
///  الأربع — الكلُّ كان يقرأ القائمةَ الكاملة (`clinicsProvider` /
///  `clinicsOf`) بينما الكتابةُ مرفوضةٌ في المستودع (حارس م192 يرمي
///  `ClinicReadonlyException`) وفي الخادم (`clinic_readonly` per-op) —
///  فالواجهةُ تعِد بما سيُرفض. عائلةُ م205 نفسُها: الشجرةُ بلا إشارات.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final apptTab = File('lib/features/appointments/appointments_tab.dart')
      .readAsStringSync();
  final apptDesk =
      File('lib/features/desktop/screens/appointments_desktop.dart')
          .readAsStringSync();
  final queueScreen =
      File('lib/features/queue/queue_screen.dart').readAsStringSync();
  final queueSheet =
      File('lib/features/queue/queue_add_sheet.dart').readAsStringSync();

  group('م212/١ — نموذجُ الموعد يصفّي بالقابلة للكتابة (المنصّتان)', () {
    test('الهاتف: القائمةُ مُرشَّحة والتحريرُ المحميّ يُخبَر', () {
      expect(apptTab.contains('readonlyClinicsProvider'), isTrue);
      expect(
          apptTab.contains('if (!roSet.contains(c.trim())) c'), isTrue,
          reason: 'قائمةُ النموذج تستبعد المحميّة');
      expect(apptTab.contains('showReadOnlyClinicNotice(context)'), isTrue,
          reason: 'تحريرُ حجزٍ في محميّةٍ يعرض تنبيهَ م210 الموحد');
      // مسودةٌ أو تبويبٌ محميّ لا يُقترح هدفاً، والوحيدةُ تُثبَّت.
      expect(apptTab.contains("if (roSet.contains(wClinic.trim())) wClinic = ''"),
          isTrue);
      expect(
          apptTab.contains(
              'if (wClinic.isEmpty && clinics.length == 1) wClinic = clinics.first'),
          isTrue);
      // الشرطُ في الحفظ على المُرشَّحة لا الكاملة.
      expect(apptTab.contains('if (clinics.length > 1 && wClinic.isEmpty)'),
          isTrue);
      expect(apptTab.contains('if (clinicRequired(cfg) && wClinic.isEmpty)'),
          isFalse, reason: 'الشرطُ القديم على القائمة الكاملة ذهب');
    });

    test('الكمبيوتر: نفسُ القاعدة والنموذجُ يستهلك المُرشَّحة', () {
      expect(apptDesk.contains('readonlyClinicsProvider'), isTrue);
      expect(apptDesk.contains('showReadOnlyClinicNotice(context)'), isTrue);
      expect(apptDesk.contains('clinics: formClinics'), isTrue,
          reason: 'النموذجُ يأخذ القائمةَ المُرشَّحةَ المحسوبة');
      expect(apptDesk.contains('clinics: clinicsOf(ref.read(appConfigProvider))'),
          isFalse, reason: 'لا قائمةَ كاملةً تصل النموذج بعد اليوم');
      // قابلةٌ وحيدة تُثبَّت تلقائياً.
      expect(apptDesk.contains('formClinics.length == 1'), isTrue);
    });

    test('مرشّحاتُ العرض لم تُمَس: التاريخُ يبقى كاملاً', () {
      // مواضعُ العرض في الكمبيوتر ما تزال تقرأ القائمةَ الكاملة —
      // التصفيةُ للحجز الجديد وحده (قرار المالك).
      expect(apptDesk.contains('clinics: ref.watch(clinicsProvider)'), isTrue,
          reason: 'شريطُ التبويبات العلوي (عرض) على القائمة الكاملة');
      expect(queueScreen.contains('ref.watch(clinicsProvider)'), isTrue,
          reason: 'قائمةُ عيادات الدور تعرض الكلَّ (يرى ولا يضيف)');
    });
  });

  group('م212/٢ — لوحةُ الدور المحميّة: يرى ولا يضيف', () {
    test('الزرُّ الدائري يغيب والشريطُ يقول السبب', () {
      expect(queueScreen.contains("Key('queue-readonly-banner')"), isTrue);
      expect(queueScreen.contains('الدورُ للعرض فقط'), isTrue);
      // شرطُ الزر يفحص المحمية إضافةً إلى الصلاحية.
      final fab = queueScreen.indexOf("Key('queue-fab-add')");
      expect(fab, greaterThan(0));
      final before = queueScreen.substring(fab - 600, fab);
      expect(before.contains('readonlyClinicsProvider'), isTrue,
          reason: 'غيابُ الزر مشروطٌ بحماية العيادة المفتوحة');
    });

    test('بطاقةُ العيادة في القائمة تُوسَم قبل الدخول', () {
      expect(queueScreen.contains("' — قراءة فقط'"), isTrue,
          reason: 'الوسمُ على البطاقة لا صدمةٌ بعد الفتح');
    });

    test('ورقةُ الإضافة تصدّ مسارَ المسودة المتجاوزَ للزر', () {
      // مسودةُ «حجز بالدور» من بطاقة المريض تفتح الورقةَ مباشرةً —
      // الحارسُ في _save يصدّها برسالة المفردة الموحدة.
      expect(queueSheet.contains('readonlyClinicsProvider'), isTrue);
      expect(queueSheet.contains('_snack(kReadOnlyClinicTitle)'), isTrue);
      final gate = queueSheet.indexOf("gateStaff(context, 'queue.manage')");
      final guard = queueSheet.indexOf('readonlyClinicsProvider', gate);
      final nameCheck = queueSheet.indexOf('الرجاء إدخال الاسم');
      expect(guard, greaterThan(gate));
      expect(guard, lessThan(nameCheck),
          reason: 'الصدُّ قبل أي تحقق آخر — لا إدخالَ ثم رفض');
    });
  });

  group('م212/٣ — مصدرٌ واحد (درس م205)', () {
    test('التنبيهُ ودجةٌ واحدة تستهلكها الشاشات الثلاث', () {
      final users = <String>[
        'lib/features/settings/settings_screen.dart',
        'lib/features/appointments/appointments_tab.dart',
        'lib/features/desktop/screens/appointments_desktop.dart',
      ];
      for (final f in users) {
        expect(File(f).readAsStringSync().contains('showReadOnlyClinicNotice'),
            isTrue,
            reason: '$f يستهلك المفردةَ المشتركة');
      }
      // ولا نسخةَ ثانية من الحوار: مفتاحُه في ملفٍّ واحد فقط.
      final holders = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .where((f) => f
              .readAsStringSync()
              .contains("Key('clinic-readonly-notice')"))
          .map((f) => f.path.replaceAll('\\', '/'))
          .toList();
      expect(holders, ['lib/features/settings/readonly_notice.dart']);
    });

    test('لا منطقَ حمايةٍ جديداً اختُرع: القوائمُ من مزوّدات م192 القائمة',
        () {
      // الترشيحُ يقرأ readonlyClinicsProvider (المشتق من clinicAccessOf)
      // — لا نسخةَ ثانية من قاعدة الحساب.
      for (final f in [apptTab, apptDesk, queueScreen, queueSheet]) {
        expect(f.contains('clinicAccessOf('), isFalse,
            reason: 'الشاشاتُ تقرأ المزوّدَ لا القاعدةَ مباشرة');
      }
    });
  });
}
