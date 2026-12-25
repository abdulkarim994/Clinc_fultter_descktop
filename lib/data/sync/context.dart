/// ============================================================================
///  Sync context — the wiring the JS modules reached via global imports
/// ============================================================================
///
///  The Vue sync layer was module-singletons bound to the app's global DB /
///  repositories / supabase client. The Dart port passes ONE explicit context
///  instead — trivially testable (two contexts = two devices in one process).
library;

import '../db/local_db.dart';
import '../repositories/repositories.dart';
import 'account_epoch.dart';
import 'independent_runtime_fence.dart';
import 'transport.dart';

class SyncContext {
  SyncContext({
    required this.db,
    required this.repos,
    required this.transport,
    bool Function()? isOnline,
    bool Function()? hasCloudImages,
    this.sparseReplication = false,
    this.replicationAdmitted = true,
    this.independentAppointmentCache = false,
  })  : isOnline = isOnline ?? (() => true),
        hasCloudImages = hasCloudImages ?? (() => false);

  final LocalDb db;
  final Repositories repos;
  final SyncTransport transport;

  /// Experimental scoped replication is explicit and immutable for the
  /// lifetime of this context. A scoped cursor is not global coverage.
  final bool sparseReplication;

  /// Explicit QA-only independent appointment display storage.
  final bool independentAppointmentCache;

  /// Do not start any pull/push until the account's mode has been admitted.
  final bool replicationAdmitted;

  /// G3 — كياناتُ الصفوف المدموجة منذ آخر إبلاغِ إسقاط (mergePage يملؤها،
  /// والمحرّك يفرغها في حدث الإسقاط) فتنبض الواجهةُ ما يخصّها فقط.
  final Set<String> touchedEntities = <String>{};

  Set<String> drainTouchedEntities() {
    final r = Set<String>.of(touchedEntities);
    touchedEntities.clear();
    return r;
  }

  /// Network gate (network.service.getIsOnline twin) — injectable for tests.
  bool Function() isOnline;

  /// م65 — هل عامل R2 مضبوط؟ حين يكون كذلك تُستثنى مصغّرات الأشعة من
  /// حمولة المزامنة (العامل يخدمها عبر `?v=thumb` ومسار الاسترجاع قائم)،
  /// فيُوفَّر نحو 96٪ من حجم صف الأشعة على قاعدة السحابة. وبلا R2 تبقى
  /// المصغّرة تسافر لأنها حينها السبيل الوحيد للمعاينة على جهاز آخر.
  /// يُمرَّر عبر السياق لا كعلم عام — فالسياق هو نمط الحقن المعتمد هنا.
  bool Function() hasCloudImages;

  /// م-خروج آمن — حقبةُ الحساب لحظةَ إنشاء هذا السياق (انظر
  /// `account_epoch.dart`). مسحُ بيانات الحساب يرفع الحقبة العامة، فيصير
  /// هذا السياقُ «قديماً» وتُسقَط كلُّ ردوده الشبكية المتأخرة بلا كتابة.
  /// مزوّدُ السياق في التطبيق يُعاد بناؤه بعد الرفع فيلتقط الحقبة الجديدة.
  final int accountEpoch = currentAccountEpoch;

  /// هل انتهت حقبةُ هذا السياق (خروجٌ أو تبديلُ حسابٍ بعد إنشائه)؟
  bool get isStaleEpoch => _invalidated || accountEpoch != currentAccountEpoch;

  bool _invalidated = false;

  /// تقاعدٌ نهائي لهذا السياق وحده؛ لا يغيّر حقبة الحساب ولا يُعاد إحياؤه.
  void invalidate() {
    _invalidated = true;
    IndependentMaintenanceRuntime.of(db).invalidate();
  }

  String get deviceId => db.deviceId;
  String tick() => db.hlc.tick(db.deviceId);
  void receive(String? hlc) => db.hlc.receive(hlc);
}
