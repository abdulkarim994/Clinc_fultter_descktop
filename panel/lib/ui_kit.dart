/// ============================================================================
///  م321 — عُدّةُ واجهةٍ مشتركة: إيقاعٌ واحدٌ لكلِّ القوائم
/// ============================================================================
///
///  ## بلاغُ المالك
///
///  «لوحة التحكم آخر نسخة عدّل التصميم — الدنيا فايتة ببعضها بكل القوائم،
///  خليها مرتّبة بشكل كبير جداً جداً، بدي إياها منظّمة. مثلاً الإيميلات تكون
///  بشكل أوضح، كم عيادة لديه وكم مسموح بالخطة، والخطة المطبَّقة والحدّ يلي
///  فيها — كل شي».
///
///  ## الجذرُ المقيس: ليس «تصميماً سيئاً» بل ثلاثةَ أعطالٍ مجتمعة
///
///   ١) **كثافةٌ بلا تسلسل**: بطاقةُ المستخدم تحشد أربعَ معلوماتٍ في `Wrap`
///      بحجم 11.5 نقطة بلا مسافةٍ تفصل مجموعةً عن أخرى — فتقرأ العينُ كتلةً
///      واحدةً لا معلوماتٍ مرتّبة. وهذا معنى «فايتة ببعضها» حرفياً.
///
///   ٢) 🔴 **الحدُّ غائبٌ أصلاً**: كانت تُعرض `u.clinics` (المستعمل) **بلا
///      المسموح**. فرقمٌ بلا سقفٍ لا يعني شيئاً: «٢ عيادة» — أهو ضِعفُ حدِّه
///      أم نصفُه؟ ولهذا لم يكن أحدٌ يرى المتجاوزين.
///
///   ٣) **البريدُ مطموس**: 12 نقطةً بلون باهتٍ تحت الاسم، ويُقصّ بـ`ellipsis`
///      وهو **معرّفُ الحساب الحقيقيّ** الذي يبحث به المالك.
///
///  ## والمبدأُ الحاكمُ لهذه العُدّة
///
///  **الترتيبُ ليس مسافاتٍ أكثر — بل تسلسلٌ بصريٌّ يجعل العينَ تعرف أين تنظر.**
///  فثلاثةُ مستوياتٍ صريحة: عنوانٌ (من) ← هويةٌ (بريدٌ وخطة) ← قياسٌ (حدود).
///  ومسافةٌ بين المستويات أكبرُ من المسافة داخلها — وهذا وحدَه يُنهي التلاصق.
library;

import 'package:flutter/material.dart';

import 'brand.dart';

// ══════════════════════════════════════════════════════════════════════
//  ١) مقياسُ المسافات — رقمٌ واحدٌ لكلِّ معنى، لا أرقامٌ مبثوثة
// ══════════════════════════════════════════════════════════════════════

/// المسافاتُ الأربعُ المسموحة. أيُّ رقمٍ آخرَ في الشاشات علامةُ عشوائية.
///
/// 🔴 والقاعدةُ التي تُنهي التلاصق: **[gapGroup] بين المجموعات أكبرُ من
/// [gapItem] داخلها**. حين تتساوى المسافتان تندمج المجموعاتُ بصرياً ولو
/// كانت المسافةُ كبيرة — وهو ما كان يحدث.
abstract final class Gap {
  /// بين عنصرين متجاورين في نفس السطر (أيقونة ونصّها).
  static const double tight = 4;

  /// بين عناصرِ مجموعةٍ واحدة.
  static const double item = 8;

  /// **بين مجموعتين** — ضِعفُ [item] عمداً.
  static const double group = 16;

  /// بين بطاقتين في قائمة.
  static const double card = 10;

  /// الحاشيةُ الداخليةُ للبطاقة.
  static const double pad = 14;
}

// ══════════════════════════════════════════════════════════════════════
//  ٢) بطاقةٌ بإيقاعٍ واحد
// ══════════════════════════════════════════════════════════════════════

/// بطاقةُ قائمةٍ موحَّدة — نفسُ الحاشية والحدِّ والزوايا في كلِّ الشاشات.
///
/// [flagColor] شريطٌ رأسيٌّ رقيقٌ على الحافة يُميّز صفاً يحتاج انتباهاً
/// (تجاوزُ حدٍّ · انتهاءُ اشتراك). يُقرأ قبل أن تقرأ النصَّ — وهذا مقصود.
class PanelCard extends StatelessWidget {
  const PanelCard({
    super.key,
    required this.child,
    this.onTap,
    this.flagColor,
    this.padding,
  });

  final Widget child;
  final VoidCallback? onTap;
  final Color? flagColor;

  /// حشوةٌ بديلةٌ عن [Gap.pad] — لعناصرَ تحمل حشوتَها (مثل [ListTile]).
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final flag = flagColor;
    return Padding(
      padding: EdgeInsets.only(bottom: Gap.card),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          // 🔴 الشريطُ الجانبيُّ **طبقتان لا صفٌّ ممتدّ** — ودرسٌ مدفوعٌ مرتين:
          //
          //  ١) أوّلُ صياغةٍ رسمته `Row` بـ`CrossAxisAlignment.stretch`، وداخل
          //     `ListView` الارتفاعُ غيرُ محدودٍ فوصلت القيدةُ اللانهائيةُ إلى
          //     الشريط ورمى `BoxConstraints` — **٢٤ اختباراً ساقطاً**.
          //  ٢) فأُضيفت `IntrinsicHeight` لتحديد الارتفاع، فتعارضت مع
          //     `LayoutBuilder` في المحتوى: «LayoutBuilder does not support
          //     returning intrinsic dimensions» — **١٠ اختباراتٍ ساقطة**.
          //
          // والحلُّ يُسقط الاثنين: حاويةٌ خارجيةٌ **لونُها لونُ الحدّ** وحاشيتُها
          // 4 نقاطٍ من جهة البداية و1 من الباقي، وداخلَها حاويةٌ بيضاء. فيُرسم
          // الشريطُ بالخلفية لا بعنصرٍ يحتاج قياساً — بلا `stretch` ولا
          // `IntrinsicHeight` ولا تعارض.
          child: Container(
            decoration: BoxDecoration(
              color: flag ?? Brand.line,
              borderRadius: BorderRadius.circular(14),
            ),
            padding: EdgeInsetsDirectional.only(
              start: flag == null ? 1 : 4,
              top: 1,
              bottom: 1,
              end: 1,
            ),
            // 🔴 الطبقةُ البيضاء **`Material` لا `Container`**. أوّلُ صياغةٍ
            //    جعلتها `Container`، فصرخ الإطارُ في سبعةِ اختباراتٍ حين
            //    وُضِع `ListTile` بداخلها: «لا أبَ Material ⇒ لونُ الخلفيةِ
            //    وموجةُ اللمسِ تختفيان». والعلاجُ في **البِنيةِ** لا في كلِّ
            //    مكانِ استعمال: بطاقةٌ تحمل موادَّها بنفسها تقبل أيَّ ساكنٍ
            //    قابلٍ للنقر بلا التفافٍ يدويٍّ يُنسى مرّةً فيُكسَر.
            child: Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(13),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: padding ?? EdgeInsets.all(Gap.pad),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════
//  ٣) 🔴 شريطُ الحدّ — «مستعمَل من مسموح» وقلبُ البلاغ
// ══════════════════════════════════════════════════════════════════════

/// حالةُ استعمالِ حدٍّ ما.
enum LimitState {
  /// دون الحدِّ بمسافةٍ مريحة.
  ok,

  /// بلغ ٨٠٪ أو أكثر — تحذيرٌ لا خطأ.
  near,

  /// **بلغ الحدَّ بالضبط** — لا مساحةَ لواحدٍ إضافيّ.
  full,

  /// 🔴 **تجاوز الحدَّ فعلاً** — حالةٌ قائمةٌ في الإنتاج لا فرضية.
  over,

  /// لا حدَّ معروف (بلا اشتراك) — لا يُقاس فلا يُلوَّن.
  unknown,
}

/// يحسب حالةَ الحدِّ من المستعمَل والمسموح.
///
/// [allowed] = null أو ≤ 0 ⇒ [LimitState.unknown]: **لا نخترع سقفاً**. حسابٌ
/// بلا اشتراكٍ لا حدَّ له، وعرضُ «0/0 ✅» كذبٌ مطمئن.
LimitState limitStateOf(int used, int? allowed) {
  if (allowed == null || allowed <= 0) return LimitState.unknown;
  if (used > allowed) return LimitState.over;
  if (used == allowed) return LimitState.full;
  if (used >= allowed * 0.8) return LimitState.near;
  return LimitState.ok;
}

Color limitColor(LimitState s) => switch (s) {
  LimitState.over => Brand.red,
  LimitState.full => Brand.amber,
  LimitState.near => Brand.amber,
  LimitState.ok => Brand.green,
  LimitState.unknown => Brand.mut,
};

/// شريطُ حدٍّ واحد: عنوانٌ · «مستعمَل / مسموح» · شريطُ تقدُّمٍ ملوَّن.
///
/// 🔴 **ولماذا يُعرض الرقمان معاً دائماً**: رقمٌ بلا سقفٍ لا يُقرأ. «٢ عيادة»
/// لا تعني شيئاً حتى تعرف أنّ المسموحَ واحدة — وهذه بالضبط حالةُ حسابين في
/// الإنتاج اليوم، لم تكن ظاهرةً في اللوحة إطلاقاً.
///
/// و[valueText] لعرضٍ لا يُقاس بالعدد (التخزين بالميغابايت مثلاً).
class LimitBar extends StatelessWidget {
  const LimitBar({
    super.key,
    required this.label,
    required this.icon,
    required this.used,
    required this.allowed,
    this.valueText,
    this.barKey,
  });

  final String label;
  final IconData icon;
  final int used;
  final int? allowed;

  /// نصُّ القيمة إن كان غيرَ «مستعمَل / مسموح» العدديّ.
  final String? valueText;

  final Key? barKey;

  @override
  Widget build(BuildContext context) {
    final st = limitStateOf(used, allowed);
    final c = limitColor(st);
    final frac = (allowed == null || allowed! <= 0)
        ? 0.0
        : (used / allowed!).clamp(0.0, 1.0);

    final text =
        valueText ??
        (allowed == null || allowed! <= 0
            ? '$used  ·  بلا حدّ محدَّد'
            : '$used من $allowed');

    return Column(
      key: barKey,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 🔴 كلا النصّين `Flexible`: العمودُ في تخطيطٍ ثلاثيٍّ قد يضيق،
        // و`Spacer` مع نصَّين طبيعيَّي العرض تفيض **88 نقطة** (وقع فعلاً).
        // فالتسميةُ تُقصَّر أوّلاً — والقيمةُ آخرُ ما يُضحّى به لأنها المعلومة.
        Row(
          children: [
            Icon(icon, size: 14, color: Brand.mut),
            SizedBox(width: Gap.tight),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: Brand.mut,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            SizedBox(width: Gap.item),
            // 🔴 القيمةُ بلونِ حالتها — فتُقرأ الحالةُ قبل الرقم.
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: st == LimitState.unknown ? Brand.mut : c,
                ),
              ),
            ),
            if (st == LimitState.over) ...[
              SizedBox(width: Gap.tight),
              Icon(Icons.priority_high_rounded, size: 14, color: c),
            ],
          ],
        ),
        SizedBox(height: Gap.tight),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: frac,
            minHeight: 5,
            backgroundColor: Brand.line,
            valueColor: AlwaysStoppedAnimation(c),
          ),
        ),
      ],
    );
  }
}

// ══════════════════════════════════════════════════════════════════════
//  ٤) البريدُ — معرّفُ الحساب، لا سطرٌ ثانويّ
// ══════════════════════════════════════════════════════════════════════

/// يعرض بريداً بوضوحٍ كامل: LTR · قابلٌ للتحديد · بخلفيةٍ تفصله عن الاسم.
///
/// 🔴 **ولا يُقصّ**: كان `maxLines: 1` بـ`ellipsis` يبتر بريداً طويلاً —
/// وهو ما يبحث به المالك ويكتبه في الدعم. فيلتفّ على سطرين إن لزم.
class EmailText extends StatelessWidget {
  const EmailText(this.email, {super.key, this.dense = false});

  final String email;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    if (email.isEmpty) {
      return const Text(
        '(بلا بريد)',
        style: TextStyle(fontSize: 12.5, color: Brand.mut),
      );
    }
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: Gap.item,
        vertical: dense ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: Brand.surface,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: Brand.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.alternate_email_rounded, size: 13, color: Brand.mut),
          SizedBox(width: Gap.tight),
          Flexible(
            child: SelectableText(
              email,
              textDirection: TextDirection.ltr,
              maxLines: 2,
              style: TextStyle(
                fontSize: dense ? 12 : 13,
                fontWeight: FontWeight.w600,
                color: Brand.ink,
                height: 1.25,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════
//  ٥) شاراتٌ موحَّدة
// ══════════════════════════════════════════════════════════════════════

/// شارةُ حالةٍ ملوَّنة (نشط · تجريبي · منتهٍ …).
class Pill extends StatelessWidget {
  const Pill(
    this.text, {
    super.key,
    required this.color,
    this.icon,
    this.strong = false,
  });

  final String text;
  final Color color;
  final IconData? icon;

  /// خلفيةٌ مصمتةٌ ونصٌّ أبيض — للحالة الأخطر وحدَها.
  final bool strong;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.symmetric(horizontal: Gap.item, vertical: 4),
    decoration: BoxDecoration(
      color: strong ? color : color.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: color.withValues(alpha: strong ? 1 : .4)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 12, color: strong ? Colors.white : color),
          SizedBox(width: Gap.tight),
        ],
        Text(
          text,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w800,
            color: strong ? Colors.white : color,
          ),
        ),
      ],
    ),
  );
}

/// عنوانُ مقطعٍ داخل بطاقة — يفصل مجموعةً عن أخرى بلا خطٍّ ثقيل.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: Gap.item),
    child: Row(
      children: [
        Text(
          text,
          style: const TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            color: Brand.mut,
            letterSpacing: .3,
          ),
        ),
        SizedBox(width: Gap.item),
        const Expanded(child: Divider(height: 1, color: Brand.line)),
        if (trailing != null) ...[SizedBox(width: Gap.item), trailing!],
      ],
    ),
  );
}

/// سطرُ «مفتاح: قيمة» بمحاذاةٍ ثابتةٍ فلا تتراقص القيم بين الصفوف.
class KeyValue extends StatelessWidget {
  const KeyValue(this.k, this.v, {super.key, this.icon, this.valueColor});

  final String k;
  final String v;
  final IconData? icon;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: Gap.tight),
    child: Row(
      children: [
        if (icon != null) ...[
          Icon(icon, size: 13, color: Brand.mut),
          SizedBox(width: Gap.tight),
        ],
        Text(k, style: const TextStyle(fontSize: 11.5, color: Brand.mut)),
        SizedBox(width: Gap.item),
        Expanded(
          child: Text(
            v,
            textAlign: TextAlign.end,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: valueColor ?? Brand.ink,
            ),
          ),
        ),
      ],
    ),
  );
}

// ══════════════════════════════════════════════════════════════════════
//  ٦) 🔴 رقاقةُ حدٍّ مضغوطة — «مستعمَل/مسموح» في سطرٍ واحد
// ══════════════════════════════════════════════════════════════════════

/// نفسُ معلومةِ [LimitBar] في **سطرٍ واحدٍ** بلا شريطِ تقدُّم.
///
/// ## ولماذا وُجدت هذه بعد الأشرطة
///
/// الأشرطةُ الثلاثةُ صحيحةٌ ومقروءةٌ — لكنها رفعت البطاقةَ إلى ~250 نقطة،
/// فصار المالكُ يرى **حسابين** من سبعةٍ وعشرين. وهذا يعالج «فايتة ببعضها»
/// بخلقِ عطلٍ أسوأ: قائمةٌ لا تُمسح بالعين.
///
/// 🔴 **والمعلومةُ نفسُها لا تُنقَص**: «عيادات 2/1» بالأحمر تقول ما يقوله
/// الشريطُ بالضبط — المستعمَلُ والمسموحُ والحالة. الشريطُ يضيف **مقدارَ**
/// الامتلاء بصرياً، وهو ترفٌ في قائمةِ مسحٍ وضرورةٌ في شاشةِ تفصيل.
class LimitChip extends StatelessWidget {
  const LimitChip({
    super.key,
    required this.label,
    required this.icon,
    required this.used,
    required this.allowed,
    this.valueText,
  });

  final String label;
  final IconData icon;
  final int used;
  final int? allowed;
  final String? valueText;

  @override
  Widget build(BuildContext context) {
    final st = limitStateOf(used, allowed);
    final c = limitColor(st);
    final v =
        valueText ??
        (allowed == null || allowed! <= 0 ? '$used' : '$used/$allowed');

    return Container(
      padding: EdgeInsets.symmetric(horizontal: Gap.item, vertical: 4),
      decoration: BoxDecoration(
        color: c.withValues(alpha: st == LimitState.unknown ? .06 : .1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.withValues(alpha: .35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: c),
          SizedBox(width: Gap.tight),
          Text(label, style: const TextStyle(fontSize: 11, color: Brand.mut)),
          SizedBox(width: Gap.tight),
          Text(
            v,
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: st == LimitState.unknown ? Brand.mut : c,
            ),
          ),
          if (st == LimitState.over) ...[
            SizedBox(width: Gap.tight),
            Icon(Icons.priority_high_rounded, size: 13, color: c),
          ],
        ],
      ),
    );
  }
}
