/// ============================================================================
///  م386 — اختيارُ خاصيّةِ الكتابةِ على طابعةٍ BLE: **منطقٌ نقيٌّ يُختبر**
/// ============================================================================
///
///  ## 🔴 لماذا هذا الملفُّ موجودٌ منفصلاً
///
///  الطابعةُ الواحدةُ تُعلن عدّةَ خدماتٍ وعدّةَ خاصيّاتٍ، **وواحدةٌ فقط** هي
///  التي تُكتب إليها بايتاتُ الطباعة. واختيارُ الخاطئةِ لا يُعطي خطأً: تُكتب
///  البايتاتُ وتُقبل ولا يخرج ورق. ثمّ يقف المالكُ أمام طابعةٍ صامتةٍ لا
///  يعرف ما بها.
///
///  فهذا **موضعُ الخطأ الحقيقيُّ** في أيِّ تنفيذِ BLE — ومنطقُ الاختيارِ
///  **لا يحتاج عتاداً**: يكفي وصفُ الخدماتِ المكتشَفة. ⇒ يُفصل ويُختبر،
///  ويبقى غيرَ المُختبَرِ **الاكتشافُ والكتابةُ الفعليّة** وحدَهما.
///
///  ## جدولُ المعرّفات — من أين
///
///  معرّفاتُ عائلةِ «القطّة» (`AE30`/`AE01`) ومعرّفاتُ ESC/POS الشائعةِ
///  (`FF00`/`FF02` و`18F0`/`2AF1`) مأخوذةٌ من الاستعمال العامِّ الموثَّق
///  لهذه الفئة. **ولم تُجرَّب على عتاد** — ولذلك لا يُعتمد عليها وحدَها:
///  انظر المسلكَ الاحتياطيَّ في [pickWriteTarget].
library;

/// خدمةٌ مكتشَفةٌ على الجهاز — وصفٌ نقيٌّ بلا اعتمادٍ على أيِّ حزمة.
class BleService {
  const BleService(this.uuid, this.characteristics);

  /// معرّفُ الخدمة — يُقارَن **مطبَّعاً** (انظر [normalizeUuid]).
  final String uuid;

  /// خاصيّاتُ الخدمة: المعرّفُ ← هل تقبل الكتابة.
  final List<BleCharacteristic> characteristics;
}

/// خاصيّةٌ مكتشَفة.
class BleCharacteristic {
  const BleCharacteristic(this.uuid, {this.writable = false});

  final String uuid;

  /// تقبل `write` أو `writeWithoutResponse`.
  final bool writable;
}

/// الهدفُ المختار: الخدمةُ والخاصيّة.
class BleWriteTarget {
  const BleWriteTarget(this.serviceUuid, this.characteristicUuid, this.reason);

  final String serviceUuid;
  final String characteristicUuid;

  /// **لماذا** اختيرت — يُعرض في تشخيصٍ للمالك عند الفشل، فلا يكون
  /// «لا يعمل» جوابَه الوحيد.
  final String reason;
}

/// يطبّع معرّفَ BLE للمقارنة.
///
/// 🔴 لازمٌ لا تحسين: المنصّاتُ تُعيد المعرّفَ بأشكالٍ مختلفةٍ للجهاز نفسِه —
/// قصيراً (`ae30`) أو طويلاً (`0000ae30-0000-1000-8000-00805f9b34fb`)،
/// بأحرفٍ كبيرةٍ أو صغيرة. ومقارنةٌ نصّيّةٌ ساذجةٌ تجعل الطابعةَ **غيرَ
/// معروفةٍ على منصّةٍ ومعروفةً على أخرى** — وهو أسوأُ صنفٍ من العطب: يعمل
/// عند المطوّر ولا يعمل عند المالك.
///
/// يعيد المقطعَ **القصيرَ ذا الأربعِ خاناتٍ** حين يكون المعرّفُ من مجالِ
/// بلوتوث القياسيّ، وإلا يعيد المعرّفَ كاملاً بأحرفٍ صغيرة.
String normalizeUuid(String raw) {
  final u = raw.trim().toLowerCase().replaceAll('{', '').replaceAll('}', '');
  // الشكلُ الطويلُ القياسيّ: 0000XXXX-0000-1000-8000-00805f9b34fb
  const suffix = '-0000-1000-8000-00805f9b34fb';
  if (u.length == 36 && u.endsWith(suffix) && u.startsWith('0000')) {
    return u.substring(4, 8);
  }
  return u;
}

/// معرّفاتُ خدمةِ/خاصيّةِ عائلةِ «القطّة».
const String kCatService = 'ae30';
const String kCatWriteChar = 'ae01';

/// أزواجٌ شائعةٌ لطابعات ESC/POS على BLE.
const Map<String, String> kEscPosBleTargets = {
  'ff00': 'ff02',
  '18f0': '2af1',
  'e7810a71-73ae-499d-8c15-faa9aef0c3f2':
      'bef8d6c9-9c21-4c9e-b632-bd58c1009f9f',
};

/// 🔴 يختار الخاصيّةَ التي تُكتب إليها بايتاتُ الطباعة — **بثلاثِ مراتب**.
///
/// ## ولماذا ثلاثةٌ لا واحدة
///
/// «الطابعاتُ الصغيرةُ المنتشرة» منتَجاتٌ عامّةٌ من مصانعَ كثيرة، وجدولُ
/// معرّفاتٍ ثابتٌ **سيتقادم** حتماً: موديلٌ جديدٌ بمعرّفٍ غيرِ مسجَّلٍ يصير
/// «غيرَ مدعوم» وهو يعمل تماماً. ومطلبُ المالك صريحٌ: **التوافقُ مع أنواعٍ
/// كثيرة**.
///
///  ① **مطابقةٌ معروفةٌ للعائلة** — الأدقُّ والأوثق.
///  ② **أيُّ زوجٍ من الجدول العامّ** ولو اختلفت العائلةُ المستنتَجةُ من
///     الاسم — فالاسمُ قد يكذب والمعرّفُ لا يكذب.
///  ③ **أوّلُ خاصيّةٍ قابلةٍ للكتابة** في أوّلِ خدمةٍ غيرِ قياسيّة.
///     🔴 وتُستثنى الخدماتُ القياسيّةُ العامّةُ (`1800` معلوماتُ الجهاز ·
///     `1801` السماتُ · `180a`/`180f` البطارية): الكتابةُ فيها لا تطبع
///     شيئاً أبداً، فاختيارُها يُنتج «صمتاً» يُشبه العطب.
///
/// يعيد `null` حين لا توجد خاصيّةُ كتابةٍ إطلاقاً — وعندها يُقال للمستخدم
/// إنّ الجهازَ لا يبدو طابعةً، لا «فشلت الطباعة».
BleWriteTarget? pickWriteTarget(List<BleService> services) {
  // ① العائلةُ المعروفة: القطّة.
  for (final s in services) {
    if (normalizeUuid(s.uuid) != kCatService) continue;
    for (final c in s.characteristics) {
      if (c.writable && normalizeUuid(c.uuid) == kCatWriteChar) {
        return BleWriteTarget(s.uuid, c.uuid, 'خدمة الطابعات الصغيرة المعروفة');
      }
    }
  }

  // ② أزواجُ ESC/POS الشائعة.
  for (final s in services) {
    final sv = normalizeUuid(s.uuid);
    final want = kEscPosBleTargets[sv];
    if (want == null) continue;
    for (final c in s.characteristics) {
      if (c.writable && normalizeUuid(c.uuid) == want) {
        return BleWriteTarget(s.uuid, c.uuid, 'خدمة طابعات ESC/POS الشائعة');
      }
    }
  }

  // ③ الاحتياطُ: أوّلُ خاصيّةِ كتابةٍ في خدمةٍ غيرِ قياسيّة.
  for (final s in services) {
    if (kGenericBleServices.contains(normalizeUuid(s.uuid))) continue;
    for (final c in s.characteristics) {
      if (c.writable) {
        return BleWriteTarget(
            s.uuid, c.uuid, 'أول خاصية كتابة متاحة (نوع غير مسجَّل)');
      }
    }
  }
  return null;
}

/// خدماتٌ قياسيّةٌ عامّةٌ **لا تطبع شيئاً** — تُستثنى من الاحتياط.
const Set<String> kGenericBleServices = {
  '1800', // Generic Access
  '1801', // Generic Attribute
  '180a', // Device Information
  '180f', // Battery Service
  '1805', // Current Time
  'fe59', // DFU (تحديثُ البرنامج الثابت) — الكتابةُ فيها **خطرة**
};
