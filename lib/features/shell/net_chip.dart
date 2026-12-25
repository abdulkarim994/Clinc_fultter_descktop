/// م208 — رقاقةُ الاتصال ومزامنةُ الطلب: **مفردةٌ واحدةٌ للشريطين**.
///
///  بلاغ المالك: «متصل الآن» تكذب — تُعرض والجهازُ منقطع، ولا شيء يخبره أن
///  التطبيق يحاول، وزرُّ المزامنة يرفض الدورةَ بحجة الانقطاع وإن كان الاتصالُ
///  قد عاد.
///
///  والجذرُ مقيسٌ في `network_status.dart` (انظر تعليقَ `_settled` هناك):
///  الحالةُ البدئية `false` و`_emit` يصمت إذا لم تتغيّر القيمة، فجهازٌ يقلع
///  **منقطعاً** لا يُصدر شيئاً أبداً — والواجهةُ تبدأ متفائلةً بـ«متصل» فتبقى
///  كاذبةً حتى يتصل فعلاً. أسوأُ حالةٍ كانت الحالةَ الوحيدةَ التي لا تُبلَّغ.
///
///  فهنا ثلاثةُ أطوارٍ صادقة (يتحقّق · متصل · غير متصل)، وزرٌّ **يسأل الشبكةَ
///  الآن** بدل أن يحكم بعلمٍ مخبَّأ. والمفردةُ واحدةٌ كي لا يفترق الشريطان
///  كما افترقا في تلوين العيادات (م205).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/widgets/app_toast.dart' show captureAppToast;

const Color _kOn = Color(0xFF4ADE80);
const Color _kOff = Color(0xFFF87171);
const Color _kChecking = Color(0xFFFBBF24); // ذهبيُّ الانتظار — لا حكمَ بعد

/// رقاقةُ الحالة: نقطةٌ ونصّ، وأثناء التحقق **دوّارٌ** بدل النقطة — إشارةٌ
/// حيّةٌ أن التطبيق يعمل على الأمر، لا صمتٌ ولا ادّعاء.
class NetChip extends StatelessWidget {
  const NetChip({
    super.key,
    required this.phase,
    this.fontSize = 9,
    // م431 — 🔴 «الدائرة فقط» (قرار المالك): احذف نص «متصل الآن/جار الاتصال»
    // وأبقِ الدائرة الملوّنة وحدها (خضراء/حمراء/برتقالية) يسار الاسم — فالحالة
    // تُقرأ بلونها بلا نصٍّ يزاحم الترويسة.
    this.dotOnly = false,
  });

  final NetPhase phase;
  final double fontSize;

  /// م431 — true ⇒ دائرةٌ ملوّنةٌ فقط بلا نص (توضع يسار اسم المركز).
  final bool dotOnly;

  Color get _color => switch (phase) {
    NetPhase.online => _kOn,
    NetPhase.offline => _kOff,
    NetPhase.checking => _kChecking,
  };

  String get _label => switch (phase) {
    NetPhase.online => 'متصل الآن',
    NetPhase.offline => 'غير متصل',
    NetPhase.checking => 'يحاول الاتصال',
  };

  @override
  Widget build(BuildContext context) {
    final spin = phase == NetPhase.checking;
    final dot = SizedBox(
      width: 8,
      height: 8,
      child: spin
          ? CircularProgressIndicator(
              key: const Key('net-chip-spinner'),
              strokeWidth: 1.4,
              color: _color,
            )
          : Center(
              child: Container(
                key: const Key('net-chip-dot'),
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _color,
                ),
              ),
            ),
    );
    // م431 — وضع «الدائرة فقط»: الدائرة الملوّنة وحدها بلا نص (يسار الاسم).
    if (dotOnly) return dot;
    return Row(
      key: const Key('net-chip'),
      children: [
        dot,
        const SizedBox(width: 4),
        Text(
          _label,
          key: const Key('net-chip-label'),
          style: TextStyle(fontSize: fontSize, color: _color),
        ),
      ],
    );
  }
}

/// م208 — «زرُّ المزامنة يعيد المحاولة دائماً».
///
///  كان يقرأ `onlineProvider` المخبَّأ فيرفض الدورةَ بناءً على قراءةٍ عمرُها
///  ثوانٍ — أو على قراءةٍ لم تُحسم قطّ. فصار **يسأل الشبكةَ الآن** وينتظر
///  الجواب: عادت ⇒ تُمضي الدورة؛ لم تعد ⇒ رسالةُ الأصل نفسُها، لكن بعد فحصٍ
///  حقيقي لا بعد ظنّ. وأثناء السؤال يعرض الطورَ «يحاول الاتصال» فيرى المالكُ
///  أن نقرتَه فعلت شيئاً.
Future<void> syncNowWithProbe(BuildContext context, WidgetRef ref) async {
  final engine = ref.read(syncEngineProvider);
  final messenger = captureAppToast(context); // م239
  ref.read(netPhaseProvider.notifier).state = NetPhase.checking;
  bool ok;
  try {
    ok = await ref.read(networkStatusProvider).refresh();
  } catch (_) {
    ok = false; // فحصٌ أخفق ⇒ نُعامله انقطاعاً، لا نمضي على المجهول
  }
  // خدمةُ الشبكة تُبلّغ الطورَ بنفسها عند الحسم؛ وإن لم تُبلّغ (قيمةٌ لم
  // تتغيّر بعد حسمٍ سابق) نضبطه هنا كي لا يبقى الدوّار دائراً.
  if (!context.mounted || engine.ctx.isStaleEpoch ||
      !identical(ref.read(syncEngineProvider), engine)) {
    return;
  }
  ref.read(netPhaseProvider.notifier).state =
      ok ? NetPhase.online : NetPhase.offline;
  if (!ok) {
    messenger.show('الوضع غير متصل — العمل محلياً');
    return;
  }
  ref.read(syncUiProvider.notifier).manualSync();
}
