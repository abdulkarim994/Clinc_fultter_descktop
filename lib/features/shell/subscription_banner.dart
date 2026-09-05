/// ============================================================================
///  م371 — تحذيرُ قرب انتهاء الاشتراك: شريطٌ دائمٌ + تحذيراتٌ متصاعدة
/// ============================================================================
///
///  **لماذا**: قرارُ المالك أنّ التطبيقَ يصير **وضعَ قراءةٍ** بعد انتهاء
///  الاشتراك (لا إضافةَ ولا رفعَ ولا تعديل). والضررُ الوحيدُ الذي يمسّ مالَ
///  العيادة في ذلك أن يأتي مريضٌ ليدفع دَيناً بعد الانتهاء **فلا يُسجَّل**،
///  فيدخل المالُ الدرجَ ولا يدخل الدفتر. ⇒ الدواءُ **تحذيرٌ مسبقٌ لا يُفوَّت**
///  يطلب تحصيلَ المستحقّات قبل التحوّل.
///
///  **الشكل** (بنصِّ المالك): «إشعارٌ لونُه أحمرُ دائمٌ لكي لا يُنسى، بمكانٍ
///  مناسبٍ لا يعيق العمل» ⇒ شريطٌ نحيفٌ في القوقعة على نمط [LocalModeBanner]
///  حرفياً: الموضعُ نفسُه واللونُ نفسُه والسلوكُ نفسُه (نقرةٌ تفتح شرحاً).
///
///  🔴 **ودجةٌ واحدةٌ للمنصّتين** (قاعدةُ م240): يستوردها `app_shell.dart`
///  للهاتف و`desktop_shell.dart` للمكتب — كما تفعل `LocalModeBanner` تماماً.
///  فأيُّ تعديلٍ في النصِّ أو الشرط يصل الجهازَين معاً ولا يتفرّق.
///
///  **الأرقامُ من مصدرٍ واحد**: [licenseDaysLeftProvider] يحسبها بنفس صيغة
///  `subscription_section.dart` حرفياً — فلا يظهر رقمان مختلفان لنفس
///  الاشتراك في شاشتين.
///
///  ⚠️ **قبل المرحلة ٢**: المشتركُ المنتهي لا يصل هذه الصدفةَ أصلاً — بوابةُ
///  ما بعد الدخول ترميه إلى جدار التفعيل (`post_login_gate.dart`: `if
///  (!snap.allowed)`). فحالةُ «انتهى» أدناه مكتوبةٌ ومختبَرةٌ **وتستيقظ** مع
///  المرحلة ٢ التي تُدخله في وضع القراءة. وما يعمل **اليومَ** هو التحذيرُ
///  المسبق — وهو الجزءُ الذي يحمي المال.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show cloudConfigProvider, localDbProvider;
import '../../data/db/local_db.dart' show LocalDb;
import '../../data/license/license_state.dart'
    show currentLicenseProvider, licenseDaysLeftProvider;
import '../../data/sync/db_sync.dart' show getMetaValue, setMetaValue;

/// عتبةُ ظهور الشريط: سبعةُ أيامٍ — وهي العتبةُ التي يستعملها قسمُ الاشتراك
/// في الإعدادات سلفاً (`daysLeft <= 7`)، فلا نخترع عتبةً ثانية.
const int kSubsWarnDays = 7;

/// عتباتُ التحذير المتصاعد (الأكثرُ إلحاحاً آخراً). و«صفر» تعني **انتهى**.
const List<int> kSubsWarnBuckets = [7, 3, 1, 0];

const String _kWarnedBucketKey = 'subs.warned_bucket';

/// أحمرُ [LocalModeBanner] نفسُه — فالشريطان جارَان ولا يصحّ أن يختلفا.
const Color _kBannerRed = Color(0xFF8A1C1C);

String _owner(LocalDb db) => db.getOwnerUid() ?? '';

/// أعلى عتبةِ إلحاحٍ تنطبق على [daysLeft]، أو `null` إن لا تحذيرَ بعد.
///
/// مثال: بقي 5 أيام ⇒ العتبة 7 · بقي يومان ⇒ العتبة 3 · بقي يومٌ ⇒ 1 ·
/// انتهى (سالبٌ) ⇒ 0.
int? subsWarnBucketFor(int? daysLeft) {
  if (daysLeft == null) return null;
  if (daysLeft < 0) return 0; // انتهى
  if (daysLeft > kSubsWarnDays) return null; // بعيدٌ — لا تحذير
  // أصغرُ عتبةٍ (غيرِ الصفر) يشملها العددُ: 5 ⇒ 7 · 2 ⇒ 3 · 1 و0 ⇒ 1.
  int? best;
  for (final b in kSubsWarnBuckets) {
    if (b == 0) continue;
    if (daysLeft <= b && (best == null || b < best)) best = b;
  }
  return best;
}

/// نصُّ الشريط — مصدرُ حقيقةٍ واحدٌ للنصّ (درسُ م212).
String subsBannerText({required int? daysLeft, required bool trial}) {
  final what = trial ? 'فترتك التجريبية' : 'اشتراكك';
  if (daysLeft == null) return '';
  if (daysLeft < 0) {
    return 'انتهى ${trial ? 'وقتُ التجربة' : 'الاشتراك'} — التطبيق بوضع القراءة';
  }
  if (daysLeft == 0) return 'ينتهي $what اليوم — جدِّد وحصِّل مستحقّاتك';
  if (daysLeft == 1) return 'ينتهي $what غداً — جدِّد وحصِّل مستحقّاتك';
  return 'ينتهي $what خلال $daysLeft أيام — جدِّد وحصِّل مستحقّاتك';
}

/// متنُ الشرح — يقول **ما العمل** لا ما وقع (قاعدةُ «حجبٌ بلا مخرجٍ ممنوع»).
String subsDialogBody({required int? daysLeft}) {
  final expired = (daysLeft ?? 0) < 0;
  final head = expired
      ? 'انتهى اشتراكُك، والتطبيقُ الآن بوضع القراءة:'
      : 'عند انتهاء الاشتراك يصير التطبيقُ بوضع القراءة:';
  final debts = expired
      ? 'فجدِّد قبل استلام أيِّ دفعة.'
      : 'فحصِّلْ مستحقّاتك قبل ذلك.';
  return '$head\n\n'
      '• تبقى كلُّ السجلات ظاهرةً، ويبقى التصديرُ وحفظُ الصور.\n'
      '• يتوقّف الإضافةُ والرفعُ وتعديلُ الإعدادات.\n\n'
      '🔴 والأهمُّ: لن تستطيع تسجيلَ دفعةِ دَينٍ يأتي بها مريض. $debts\n\n'
      'للتجديد: الإعدادات ← «الاشتراك والترخيص» (أوّلُ قسمٍ في القائمة) '
      '← «تجديد الاشتراك»، وأدخل كوداً جديداً.';
}

/// شريطُ التحذير — يظهر في السبعة أيامٍ الأخيرة وبعد الانتهاء، ويغيب فيما عدا
/// ذلك. ويغيب دائماً في الوضع المحليّ (لا سحابةَ ⇒ لا اشتراك).
class SubscriptionBanner extends ConsumerWidget {
  const SubscriptionBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // لا اتصالَ سحابيّاً ⇒ لا اشتراكَ يُنبَّه عليه (نفسُ شرط قسم الاشتراك).
    if (ref.watch(cloudConfigProvider) == null) return const SizedBox.shrink();

    final days = ref.watch(licenseDaysLeftProvider);
    if (days == null || days > kSubsWarnDays) return const SizedBox.shrink();

    final trial = (ref.watch(currentLicenseProvider)?.status ?? '') == 'trial';
    final text = subsBannerText(daysLeft: days, trial: trial);
    if (text.isEmpty) return const SizedBox.shrink();

    return Material(
      color: _kBannerRed,
      child: InkWell(
        onTap: () => showSubscriptionInfo(context, days),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.timer_outlined, size: 15, color: Colors.white),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  text,
                  key: const Key('subs-warn-banner'),
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              const Icon(Icons.info_outline_rounded,
                  size: 13, color: Colors.white70),
            ],
          ),
        ),
      ),
    );
  }
}

/// حوارُ الشرح — مشترَكٌ بين نقرةِ الشريط والتحذيرِ المتصاعد.
Future<void> showSubscriptionInfo(BuildContext context, int? daysLeft) {
  final expired = (daysLeft ?? 0) < 0;
  return showDialog<void>(
    context: context,
    builder: (dCtx) => AlertDialog(
      key: const Key('subs-warn-dialog'),
      title: Text(
        expired ? 'انتهى الاشتراك' : 'اشتراكك يقترب من الانتهاء',
        style: const TextStyle(fontSize: 14, color: _kBannerRed),
      ),
      content: SingleChildScrollView(
        child: Text(subsDialogBody(daysLeft: daysLeft),
            style: const TextStyle(fontSize: 12.5, height: 1.7)),
      ),
      actions: [
        TextButton(
          key: const Key('subs-warn-close'),
          onPressed: () => Navigator.pop(dCtx),
          child: const Text('فهمت'),
        ),
      ],
    ),
  );
}

/// تحذيرٌ متصاعدٌ **مرةً واحدةً لكلِّ عتبة**: 7 ثمّ 3 ثمّ 1 ثمّ الانتهاء.
///
/// يُنادى عند فتح التطبيق (من `showPendingNotifications`). أفضلُ جهدٍ: لا يرمي.
/// والعتبةُ المعروضةُ تُخزَّن محلياً في `sync_meta` — نفسُ نمط تفضيل زرِّ
/// التحديث؛ فلا تغادر الجهازَ ولا تدخل حمولةَ المزامنة.
///
/// وحين يتجدّد الاشتراكُ (تجاوز العتبةَ صعوداً) **تُمحى الذاكرة** فتعمل
/// التحذيراتُ كاملةً في الدورة القادمة — وإلا لصمَتَت إلى الأبد بعد أوّل مرة.
Future<void> maybeShowSubscriptionWarning(
  BuildContext context,
  WidgetRef ref,
) async {
  try {
    if (ref.read(cloudConfigProvider) == null) return;
    final db = ref.read(localDbProvider);
    final days = ref.read(licenseDaysLeftProvider);

    if (days == null || days > kSubsWarnDays) {
      // جُدِّد (أو لا انتهاءَ معروف) ⇒ صفِّر الذاكرة.
      if (getMetaValue(db, _kWarnedBucketKey) != null) {
        setMetaValue(db, _kWarnedBucketKey, '', _owner(db));
      }
      return;
    }

    final bucket = subsWarnBucketFor(days);
    if (bucket == null) return;

    final raw = '${getMetaValue(db, _kWarnedBucketKey) ?? ''}';
    final warned = raw.isEmpty ? null : int.tryParse(raw);
    // نعرض فقط إن كانت العتبةُ **أكثرَ إلحاحاً** (أصغر) من آخرِ ما عُرض.
    if (warned != null && bucket >= warned) return;

    setMetaValue(db, _kWarnedBucketKey, '$bucket', _owner(db));
    if (!context.mounted) return;
    await showSubscriptionInfo(context, days);
  } catch (_) {
    /* أفضلُ جهد — تحذيرٌ فائتٌ لا يجوز أن يمنع فتحَ التطبيق */
  }
}
