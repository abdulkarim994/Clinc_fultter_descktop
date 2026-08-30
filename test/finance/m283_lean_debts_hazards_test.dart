/// م283/ي-2 — **لماذا لا تُقرأ الديونُ نحيفةً بـ`json_extract`**، بالتنفيذ
/// لا بالرأي.
///
/// ## السياق
///
/// بعد ي-1 صار **87–95% من زمن الشاشة الباقي هو قراءةُ جدول الديون كاملاً**.
/// فكان الطريقُ الظاهرُ: اقرأها نحيفةً كما يقول البند ي-2.
///
/// وقياسُ `test/perf/y2_lean_probe.dart` أعطى الأرقامَ الصحيحة (8,000 صفَّ
/// دَين):
///
/// | المسار | الزمن | المكسب |
/// |---|---|---|
/// | الكامل (`SELECT *` + فكُّ JSON) | 164.8 مث | — |
/// | نحيفٌ بـ`json_extract` لكلِّ الحقول | 91.3 مث | **×1.8** |
/// | أعمدةٌ مرقّاةٌ بترحيل | 49.5 مث | ×3.3 |
/// | الأعمدةُ وحدَها (**إسقاطٌ ناقص**) | 32.1 مث | ×5.1 ← رقمٌ نشرتُه خطأً في م282 |
///
/// 🔴 **وتصحيحُ خطأٍ منّي**: نشرتُ في م282 أنّ القراءةَ النحيفةَ تعطي ×4.7.
/// وذاك الرقمُ كان على إسقاطٍ **ناقصِ الحقول** — يُسقط `date` و`type`
/// و`clinic` و`prostheticId` وغيرَها، وكلُّها تعيش في كتلة `data` (جدولُ
/// `debts` بلا عمود `date` أصلاً). فالرقمُ الصحيحُ **×1.8**.
///
/// ## ولماذا لا يُنفَّذ حتى بـ×1.8
///
/// لأنّ `json_extract` **يكسر عقدين في الكود الحيّ**، وكِلا الكسرين صامت:
/// يمرّ الاختبارُ الظاهريُّ وتتغيّر النتيجةُ في الإنتاج. وهذا الملفُّ
/// يُثبتهما **تنفيذاً** كي لا يُعاد المحاولةُ بلا علم.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('م283 — مخاطرُ القراءة النحيفة للديون (مُثبَتةٌ تنفيذاً)', () {
    test('١ — 🔴 `installments` تعود **نصّاً** لا قائمةً ⇒ `as List?` = null',
        () {
      // الكودُ الحيُّ يقرؤها قائمةً:
      //   treasury_logic.dart:632 → debt?['installments'] as List?
      //   treasury_logic.dart:239 · home_logic.dart:744 · :819
      // و`json_extract` على مصفوفةٍ يُرجع **نصَّ JSON**. فالقالبُ `as List?`
      // يُنتج `null` بلا خطأ ⇒ **دفعاتُ الدَّين تختفي من الحساب صامتةً**.
      const blob = '{"installments":[{"amount":100},{"amount":50}]}';
      final decoded = jsonDecode(blob) as Map<String, Object?>;
      expect(decoded['installments'], isA<List<Object?>>(),
          reason: 'المسارُ الكامل يُعطي قائمةً حقيقية');

      // وما يعطيه json_extract: نصٌّ.
      final viaJson = jsonEncode(decoded['installments']);
      expect(viaJson, isA<String>());
      expect(viaJson as Object?, isNot(isA<List<Object?>>()),
          reason: '🔴 نصٌّ لا قائمة — و`as List?` عليه يُنتج null صامتاً');

      // والبرهانُ الحاسم: القالبُ نفسُه على النصّ.
      final Object asDynamic = viaJson;
      expect(asDynamic is List, isFalse,
          reason: '🔴 هنا تختفي الدفعات: لا خطأَ يُرفع، والقيمةُ تصير null');
    });

    test('٢ — 🔴 أسماءُ الأعمدة المستعارة تُفسد `containsKey`', () {
      // الكودُ الحيُّ يفرّق بين **غيابِ المفتاح** ووجودِه فارغاً:
      //   home_logic.dart:184 · :279 → r.containsKey('createdAt') مفتاحُ فرز
      //   treasury_logic.dart:443 · :455 → _labAmount / _docAmount
      // و`json_extract ... AS createdAt` يجعل المفتاحَ **موجوداً دائماً**
      // بقيمةٍ فارغة ⇒ ينقلب الشرطُ فيتغيّر **ترتيبُ الصفوف** (ومعه دمجُ
      // دفعات الدَّين في اليوم — م132).
      final fromFullRead = <String, Object?>{'id': 'x'}; // لا مفتاحَ أصلاً
      final fromLeanRead = <String, Object?>{'id': 'x', 'createdAt': null};

      expect(fromFullRead.containsKey('createdAt'), isFalse);
      expect(fromLeanRead.containsKey('createdAt'), isTrue,
          reason: '🔴 نفسُ الصفِّ يعطي جواباً معاكساً ⇒ ترتيبٌ مختلفٌ صامتاً');
    });

    test('٣ — والمخرجُ الصحيح: الأعمدةُ المرقّاةُ سلفاً في `records`', () {
      // ي-2 نظيفٌ حيث تكون الحقولُ **أعمدةً حقيقيةً أصلاً** — وهو حالُ
      // `records`: patient_name · date · service · amount · clinic.
      // فالإسقاطُ هناك لا يمسّ نوعاً ولا `containsKey` لأنه لا يستعير أسماء.
      //
      // 🔴 لكنّ **موضعَ المكسب انتقل بعد ي-1**: شاشاتُ المال لا تقرأ من
      // السجلات إلا صفوفَ الشهر (8.3 مث)، فلا شيءَ يُذكر ليُكسب هناك.
      // والمكسبُ الكبيرُ صار في الشاشات التي **ما زالت تقرأ السجلاتَ
      // كاملةً**: قائمةُ المرضى · قائمةُ السجلات · الأرشيف — وهي أهدافُ
      // ي-3 و ي-4 و ي-6.
      // يُقرأ المخطَّطُ الحقيقيُّ لا ثابتٌ مكتوبٌ بيدي — فلو نُقل عمودٌ
      // إلى الكتلة يوماً سقط الحارسُ وأنبأ.
      final schema = File('lib/data/db/schema_sql.dart').readAsStringSync();
      final i = schema.indexOf('CREATE TABLE IF NOT EXISTS records');
      expect(i, greaterThan(0));
      final block = schema.substring(i, schema.indexOf(');', i));
      for (final c in const [
        'patient_name',
        'date',
        'service',
        'amount',
        'clinic',
      ]) {
        expect(block.contains('\n  $c '), isTrue,
            reason: 'حقلٌ يُفترض أنه عمودٌ مرقّىً في السجلات: $c');
      }
    });
  });
}
