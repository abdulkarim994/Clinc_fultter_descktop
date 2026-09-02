/// م320/ب — 🔴 **شاهدٌ سالب: مقارِنُ فكِّ التعادل يفترق بين الطرفين**
///
/// ## الادّعاءُ الذي يهدمه
///
/// `01-CHANGES §2/د` يقول حرفياً:
///
/// > «🔴 وفكُّ التعادلِ **حتميٌّ بالاسم**: `List.sort` في Dart غيرُ مستقرّ،
/// > فبلا ذلك تختلف الصفحةُ بين تشغيلين على نفسِ البيانات ويستحيل إثباتُ
/// > التكافؤ.»
///
/// وهذا صحيحٌ لجانبِ **الأسماء** وحدَه. أمّا جانبُ **العرض** فيفكُّ التعادلَ
/// **بالتاريخ**:
///
/// ```dart
/// // activityPageNames  (اختيارُ الصفحة — patients_logic.dart:434)
/// final c = byName[b]!.compareTo(byName[a]!);
/// return c != 0 ? c : a.compareTo(b);              // ← بالاسم تصاعداً
///
/// // filterClinicPatients (عرضُ الشاشة — patients_logic.dart:1038)
/// final c = b.agg.lastActivity.compareTo(a.agg.lastActivity);
/// return c != 0 ? c : b.agg.lastDate.compareTo(a.agg.lastDate);  // ← بالتاريخ تنازلاً
/// ```
///
/// ## لماذا هذا ليس تجميلاً
///
/// برهانُ «لا بطاقةَ تُفوَّت» (§2/ز) يقوم ضمناً على أنّ **الترتيبَ الكلّيَّ
/// واحدٌ على الطرفين**. وباختلافِ فاكِّ التعادل: اسمان متعادلان على **حدِّ
/// الصفحة** ⇒ جانبُ الأسماء يُبقي الأسبقَ أبجدياً، وجانبُ العرضِ كان
/// سيُقدّم الأحدثَ تاريخاً. ⇒ **البطاقةُ التي يضعها ترتيبُ الشاشةِ داخلَ
/// أوّلِ `limit` قد لا تكون في الصفحة المجلوبة.**
///
/// (والأثرُ العمليُّ مُخفَّفٌ لا منعدم: م315 يُنمّي الصفحةَ حتى `totalNames`
/// فلا اختفاءَ **دائم** — لكنّ ترتيبَ الصفحة الأولى يفترق عن ترتيبِ الشاشة
/// غيرِ المرقّمة، وهو عينُ نقضِ ادّعاءِ التكافؤ.)
///
/// ## ولماذا لم تسقط الحزمةُ الخضراء
///
/// كشفُه يحتاج عيّنةً فيها **تعادلٌ في مفتاح النشاط عند حدِّ الصفحة**، ومولّدُ
/// م222 يُسنِد طوابعَ متمايزةً غالباً — وهو عينُ الدرس المكتوب في §5/٢:
/// «**العيّنةُ التي لا تُنتج الحالةَ لا تختبرها**». فهذا الشاهدُ يزرع
/// التعادلَ صراحةً بدل انتظارِه.
///
/// **هذا الاختبارُ يجب أن يسقط اليوم.**
/// والإصلاح: مقارِنٌ **واحدٌ في دالّةٍ واحدة** يناديها الطرفان — نفسُ علاج
/// `activityKeyOf` في م309، فاتَه هذا الموضع.
library;

import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';

/// بطاقةٌ نحيفةٌ بمفتاحِ نشاطٍ وتاريخٍ مضبوطين يدوياً.
ClinicPatientRow _row(String name, {required num activity, required String date}) {
  final agg = PatientAgg(name, 'ع1')
    ..lastActivity = activity
    ..lastDate = date;
  return ClinicPatientRow(
    agg: agg,
    hasDebt: false,
    hasPros: false,
    hasReport: false,
    phones: '',
  );
}

/// صفُّ ترتيبٍ خامٌّ كما يُرجعه `clinicOrderRows` — الاسمُ والتاريخُ
/// و`_activityAt` بلا حساب.
({String name, Object? date, Object? activityAt}) _orderRow(
  String name, {
  required num activity,
  required String date,
}) =>
    (name: name, date: date, activityAt: activity);

void main() {
  group('م320/ب — الترتيبُ الكلّيُّ يجب أن يكون واحداً على الطرفين', () {
    // ثلاثةُ مرضى · حدُّ الصفحة **٢** · و«ب» و«ج» **متعادلان** في مفتاح
    // النشاط عند الحدِّ بالضبط — وهو الموضعُ الوحيدُ الذي يظهر فيه الفرق.
    //
    //   أ : نشاطٌ 100  · تاريخٌ قديم
    //   ب : نشاطٌ  50  · 2026-08-01     ← الأسبقُ أبجدياً
    //   ج : نشاطٌ  50  · 2026-09-01     ← الأحدثُ تاريخاً
    const limit = 2;

    final orderRows = [
      _orderRow('أ', activity: 100, date: '2026-05-01'),
      _orderRow('ب', activity: 50, date: '2026-08-01'),
      _orderRow('ج', activity: 50, date: '2026-09-01'),
    ];

    final cards = [
      _row('أ', activity: 100, date: '2026-05-01'),
      _row('ب', activity: 50, date: '2026-08-01'),
      _row('ج', activity: 50, date: '2026-09-01'),
    ];

    test('🔴 أسماءُ الصفحة = أوائلُ ما يعرضه ترتيبُ الشاشة', () {
      // جانبُ الصفحة: مَن يُجلب من القاعدة.
      final page = activityPageNames(orderRows, limit: limit);

      // جانبُ العرض: ما ترسمه الشاشةُ فعلاً بترتيبها هي.
      final shown = filterClinicPatients(
        cards,
        query: '',
        phoneMode: false,
        sortBy: 'activity',
      );
      final screenTop = <String>[];
      for (final r in shown) {
        if (!screenTop.contains(r.agg.name)) screenTop.add(r.agg.name);
        if (screenTop.length == limit) break;
      }

      expect(
        page,
        screenTop,
        reason: '🔴 اختيارُ الصفحة يفكُّ التعادلَ **بالاسم تصاعداً** '
            '(`a.compareTo(b)`) بينما العرضُ يفكُّه **بالتاريخ تنازلاً** '
            '(`b.agg.lastDate.compareTo(a.agg.lastDate)`) ⇒ الصفحةُ تجلب '
            '«ب» والشاشةُ كانت ستعرض «ج» في المرتبة نفسِها. '
            'مقارِنان مختلفان على طرفَي البرهان = تكافؤٌ غيرُ مُثبَت.',
      );
    });

    test('🔴 وترتيبُ العرضِ نفسُه غيرُ حتميٍّ عند تعادلٍ مزدوج', () {
      // `List.sort` في Dart **غيرُ مستقرّ**، وفاكُّ تعادلِ العرض يتوقّف عند
      // `lastDate` — فتعادلٌ في **النشاط والتاريخ معاً** لا يفكُّه شيء.
      final tied = [
        _row('ب', activity: 50, date: '2026-08-01'),
        _row('ج', activity: 50, date: '2026-08-01'),
        _row('د', activity: 50, date: '2026-08-01'),
      ];

      List<String> orderOf(List<ClinicPatientRow> src) => [
            for (final r in filterClinicPatients(
              [...src],
              query: '',
              phoneMode: false,
              sortBy: 'activity',
            ))
              r.agg.name,
          ];

      final a = orderOf(tied);
      final b = orderOf(tied.reversed.toList());

      expect(
        a,
        b,
        reason: '🔴 نفسُ البيانات بترتيبِ إدخالٍ مختلف ⇒ يجب أن تُعطي '
            'الترتيبَ نفسَه. وهذه هي العلّةُ التي حذّر منها §2/د حرفياً — '
            'باقيةً في **نصفِ** المسار: فُكَّ التعادلُ حُسم في جانب الأسماء '
            'ولم يُحسم في جانب العرض.',
      );
    });
  });
}
