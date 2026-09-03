/// معرّفات فريدة — توأم utils/uid.js (زمن base36 + لاحقة عشوائية).
///
/// م330 — المصدرُ `Random.secure()` (مولّدُ النظام المشفَّر) بدل `Random()`
/// شبهِ العشوائيِّ ببذرةٍ زمنية: المعرّفُ لا يُتوقَّع، والتصادمُ (نفسُ
/// المللي ثانية + نفسُ 41 بت لاحقة) كان مهملاً عملياً وصار بابُه مُغلَقاً.
///
/// وإن رفضت المنصّةُ مصدرَ العشوائية (`UnsupportedError` على منصّاتٍ نادرة —
/// ليس أندرويد ولا ويندوز) نسقط إلى مولّدٍ ببذرةٍ زمنيةٍ صريحة **ونُعلن**
/// ذلك في سجلّ الأخطاء بدل انهيارٍ عند أوّل معرّف: «حجبٌ بلا مخرجٍ ممنوع».
library;

import 'dart:math';

import '../error_log.dart' show recordError;

final Random _rand = _secureRandom();

Random _secureRandom() {
  try {
    return Random.secure();
  } on UnsupportedError catch (e, st) {
    recordError(e, st, context: 'uid: Random.secure غيرُ مدعوم — سقوطٌ مُعلَن');
    return Random(DateTime.now().microsecondsSinceEpoch);
  }
}

const _chars = '0123456789abcdefghijklmnopqrstuvwxyz';

/// م335 — لاحقةٌ عشوائيةٌ من **المصدر الآمن نفسِه**.
///
/// كان `local_db._loadOrCreateDeviceId` يبني لاحقتَه بـ`Random()` عارياً:
/// م330 أصلحت `genId` وفاتها توأمُه. ومعرّفُ الجهاز ليس سرّاً، لكنه يسافر
/// مع **كلِّ تقرير خطأ** (م331) و**كلِّ قيد تدقيق** — فتوقُّعُه يعني تخمينَ
/// معرّفات أجهزةِ عيادةٍ أخرى. والمصدرُ واحدٌ فلا يتباعد المولّدان ثانيةً.
String secureSuffix([int n = 8]) =>
    List.generate(n, (_) => _chars[_rand.nextInt(36)]).join();

String genId() {
  final t = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
  final r = List.generate(8, (_) => _chars[_rand.nextInt(36)]).join();
  return '$t$r';
}
