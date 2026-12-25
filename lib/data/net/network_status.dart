/// ============================================================================
///  خدمة الشبكة الموحدة — التوأم الحرفي لـ services/network.service.js
/// ============================================================================
///
///  الأصل: «مصدر حقيقة وحيد للاتصال». حالة الوصلة وحدها تكذب على أندرويد
///  (واي-فاي بلا إنترنت/بوابات أسيرة)، لذا يجمع الأصل بين حالة الوصلة
///  (@capacitor/network — هنا connectivity_plus) و**تأكيد وصول حقيقي**
///  بطلب HEAD خفيف إلى Supabase (مهلة PING_TIMEOUT=5000ms) يعاد دورياً
///  كل PING_INTERVAL=15000ms ما دامت الوصلة قائمة، وكل من في التطبيق
///  يشترك هنا بدل قياس الشبكة بنفسه: هيدر «متصل الآن/غير متصل»، بوابة
///  محرك المزامنة (دورة أوفلاين ⇒ حالة offline بلا نداء)، محفز إعادة
///  الاتصال، وأعلام أونلاين الأشعة.
///
///  التصميم قابل للحقن بالكامل (مجرى الوصلة + الفاحص + الفواصل) — توأم
///  فلسفة الاختبار في بقية المشروع.
library;

import 'dart:async';

import '../../core/lifecycle/app_lifecycle_hub.dart';

/// PING_INTERVAL / PING_TIMEOUT — حرفياً من الأصل.
const networkPingInterval = Duration(seconds: 15);
const networkPingTimeout = Duration(seconds: 5);

/// م208 — فاصلٌ أقصر **أثناء الانقطاع وحده**: المنقطعُ ينتظر العودة وعينُه
/// على الشريط، والمتصلُ لا يستفيد من فحصٍ أكثر. فالتكلفةُ حيث الحاجة.
const networkOfflinePingInterval = Duration(seconds: 5);

class NetworkStatus {
  NetworkStatus({
    required this.linkStream,
    required this.probe,
    this.pingInterval = networkPingInterval,
    this.offlinePingInterval = networkOfflinePingInterval,
    bool initialLink = true,
    AppLifecycleHub? lifecycle,
  })  : _link = initialLink,
        _lifecycle = lifecycle ?? AppLifecycleHub.instance;

  final Stream<bool> linkStream;

  /// فحص الوصول الحقيقي (HEAD إلى الخلفية). في الوضع المحلي بلا خلفية
  /// يُحقن فاحص «الوصلة تكفي» — سلوك الأصل عند غياب SUPABASE_URL.
  final Future<bool> Function() probe;

  final Duration pingInterval;

  /// م208 — فاصلُ المعاودة أثناء الانقطاع (أقصرُ من [pingInterval]).
  final Duration offlinePingInterval;

  final AppLifecycleHub _lifecycle;
  bool _lifecycleListening = false;
  bool _lastForeground = true;

  bool _link;
  bool _online = false;
  bool _started = false;

  /// م208 — هل حُسمت الحالةُ مرةً بفحصٍ حقيقي؟
  ///
  /// **الجذرُ المقيس للبلاغ**: `_emit` يصمت إذا لم تتغيّر القيمة، والحالةُ
  /// البدئية `false`. فجهازٌ يقلع **منقطعاً** لا يُصدر شيئاً أبداً — والواجهةُ
  /// تبدأ متفائلةً بـ«متصل»، فتبقى كاذبةً إلى أن يتصل الجهازُ فعلاً. أي أن
  /// أسوأَ حالةٍ (منقطعٌ من البداية) كانت الحالةَ الوحيدةَ التي لا يُبلَّغ
  /// عنها. فالحسمُ الأولُ يُصدر دائماً، تغيَّرت القيمةُ أو لم تتغيّر.
  bool _settled = false;

  /// م208 — هل حُسمت الحالة؟ الواجهةُ تعرض «يحاول الاتصال» قبل ذلك بدل
  /// ادّعاء الاتصال.
  bool get settled => _settled;
  int _generation = 0; // يبطل فحوصاً طائرة بعد تغير الوصلة/الإيقاف
  StreamSubscription<bool>? _sub;
  Timer? _ping;

  /// أفضل حالة معروفة (وصلة + وصول مؤكد) — getIsOnline حرفياً.
  bool get online => _online;

  /// المستمعون — يُنادَون عند **تغيّر** الحالة فقط (توأم _emit).
  final Set<void Function(bool online)> listeners =
      <void Function(bool)>{};

  void _emit(bool value) {
    if (_settled && _online == value) return;
    _settled = true;
    _online = value;
    for (final cb in [...listeners]) {
      try {
        cb(value);
      } catch (_) {/* أخطاء مستمعٍ لا تسقط البقية */}
    }
  }

  /// idempotent: فحص فوري + اشتراك بالوصلة + جدولة الفحص الدوري.
  void start() {
    if (_started) return;
    _started = true;
    _lastForeground = _lifecycle.isForeground.value;
    if (!_lifecycleListening) {
      _lifecycle.isForeground.addListener(_onLifecycleChanged);
      _lifecycleListening = true;
    }
    _sub = linkStream.listen(_onLink);
    if (_lifecycle.isForeground.value) {
      _schedulePing();
      _recheck();
    }
  }

  void _onLifecycleChanged() {
    if (!_started) return;
    final fg = _lifecycle.isForeground.value;
    if (fg == _lastForeground) return;
    _lastForeground = fg;
    if (!fg) {
      _generation++;
      _cancelPing();
      return;
    }
    _schedulePing();
    _recheck();
  }

  void _onLink(bool up) {
    if (up == _link) return;
    _link = up;
    _generation++;
    if (!up) {
      // انقطاع الوصلة حاسم فوراً — لا فحص وصول له معنى.
      _cancelPing();
      _emit(false);
      return;
    }
    if (!_lifecycle.isForeground.value) return;
    _schedulePing();
    _recheck();
  }

  /// م208 — الفاصلُ يتبع الحالة: منقطعٌ ⇒ معاودةٌ سريعة، متصلٌ ⇒ الفاصلُ
  /// الأصلي. ويُعاد الجدولُ عند كل حسمٍ يقلب الحالة.
  void _schedulePing() {
    _cancelPing();
    if (!_started || !_lifecycle.isForeground.value) return;
    final every = (_settled && !_online) ? offlinePingInterval : pingInterval;
    _ping = Timer.periodic(every, (_) => _recheck());
  }

  /// م208 — فحصٌ فوريٌّ بالطلب: زرُّ المزامنة كان يقرأ العلمَ المخبَّأ
  /// فيرفض الدورةَ بناءً على قراءةٍ عمرُها ثوانٍ (أو قراءةٍ لم تُحسم قطّ).
  /// فصار يستطيع أن **يسأل الشبكةَ الآن** وينتظر الجواب.
  Future<bool> refresh() async {
    await _recheck();
    return _online;
  }

  void _cancelPing() {
    _ping?.cancel();
    _ping = null;
  }

  /// وصلة قائمة ⇒ يؤكد الوصول بالفاحص؛ نتيجة فحصٍ عتيق (سبقه تغيّر
  /// وصلة) تُهمل.
  Future<void>? _checking;
  int? _checkingGeneration;

  Future<void> _recheck() {
    final running = _checking;
    if (running != null && _checkingGeneration == _generation) return running;
    final generation = _generation;
    _checkingGeneration = generation;
    return _checking = _probeLink().whenComplete(() {
      if (_checkingGeneration == generation) _checking = null;
    });
  }

  Future<void> _probeLink() async {
    if (!_link) {
      _emit(false);
      return;
    }
    final gen = _generation;
    bool ok;
    try {
      ok = await probe();
    } catch (_) {
      ok = false;
    }
    if (gen != _generation || !_started) return; // عتيق
    final was = _online;
    final wasSettled = _settled;
    _emit(_link && ok);
    // انقلبت الحالةُ (أو حُسمت أولَ مرة) ⇒ الفاصلُ يتبعها.
    if (_lifecycle.isForeground.value && (!wasSettled || was != _online)) {
      _schedulePing();
    }
  }

  void dispose() {
    _started = false;
    _generation++;
    if (_lifecycleListening) {
      _lifecycle.isForeground.removeListener(_onLifecycleChanged);
      _lifecycleListening = false;
    }
    _sub?.cancel();
    _sub = null;
    _cancelPing();
    listeners.clear();
  }
}
