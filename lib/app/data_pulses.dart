/// G3 — نبضاتٌ موجَّهةٌ بالجدول + دمجٌ زمنيٌّ لنبضات المزامنة.
///
/// قبل: كلُّ دمجِ مزامنةٍ ينبض 7 مزوّداتٍ معاً، وكلُّ كتابةٍ محليةٍ تنبض
/// المالية والمرضى — فتُعيد كلُّ شاشةٍ مفتوحةٍ حسابَها ولو تغيّر جدولٌ لا
/// يخصّها. الآن: كلُّ كيانٍ ينبض معتمِديه فقط. كيانٌ مجهولٌ/مجموعةٌ فارغةٌ
/// ⇒ الكلُّ (أمانٌ). نبضاتُ المزامنة تُدمج في 250ms (نبضةٌ واحدةٌ لعدّة
/// صفحات)، والكتابةُ المحليةُ فوريّة.
library;

import 'dart:async';

import 'package:flutter_riverpod/legacy.dart';

import '../features/expenses/expenses_screen.dart' show expensesRefreshProvider;
import '../features/finance/finance_screen.dart' show financeRevProvider;
import '../features/patients/patients_tab.dart' show patientsRevProvider;
import '../features/queue/queue_screen.dart' show queueRevProvider;
import '../features/appointments/appointments_tab.dart' show apptRevProvider;
import 'providers.dart'
    show configRevProvider, clinicAccessRevProvider, xrayVersionProvider;

/// المزوّدات التي يمكن نبضُها.
List<StateProvider<int>> get allRevProviders => [
      configRevProvider,
      clinicAccessRevProvider,
      patientsRevProvider,
      financeRevProvider,
      apptRevProvider,
      queueRevProvider,
      xrayVersionProvider,
      expensesRefreshProvider,
    ];

/// معتمِدو كيانٍ مُزامَن (دمجٌ بعيد). null/فارغ/مجهول ⇒ الكلّ.
Set<StateProvider<int>> revsForSyncEntities(Set<String>? entities) {
  if (entities == null || entities.isEmpty) return allRevProviders.toSet();
  final out = <StateProvider<int>>{};
  for (final e in entities) {
    switch (e) {
      case 'patients':
      case 'settings':
        // FX2 — مريضٌ مسجَّلٌ/مُعاد تسميتُه/هاتفُه، أو إعدادٌ (نسبة طبيب،
        // عيادات، مدة موعد…) يغيّر شاشاتٍ كثيرة (بطاقات الديون اليتيمة تعتمد
        // على جدول المرضى) ⇒ كلُّ المعتمِدين كما قبل التضييق.
        out
          ..add(patientsRevProvider)
          ..add(financeRevProvider)
          ..add(apptRevProvider)
          ..add(queueRevProvider)
          ..add(configRevProvider)
          ..add(clinicAccessRevProvider);
      case 'records':
      case 'prosthetics':
      case 'debts':
        // FX2 — توأمُ revsForLocalTable (يشمل expensesRefresh).
        out
          ..add(financeRevProvider)
          ..add(patientsRevProvider)
          ..add(expensesRefreshProvider);
      case 'appointments':
        out.add(apptRevProvider);
      case 'queue_patients':
        out.add(queueRevProvider);
      case 'xrays':
        out.add(xrayVersionProvider);
      case 'expenses':
        out..add(financeRevProvider)..add(expensesRefreshProvider);
      case 'employees':
        out
          ..add(financeRevProvider)
          ..add(expensesRefreshProvider)
          ..add(configRevProvider)
          ..add(clinicAccessRevProvider);
      default:
        return allRevProviders.toSet();
    }
  }
  return out;
}

/// معتمِدو جدولٍ يُكتب محلياً. null/مجهول ⇒ الثلاثةُ التقليدية.
Set<StateProvider<int>> revsForLocalTable(String? table) {
  switch (table) {
    case 'patients':
      return {patientsRevProvider};
    case 'records':
    case 'prosthetics':
    case 'debts':
      return {patientsRevProvider, financeRevProvider, expensesRefreshProvider};
    case 'expenses':
    case 'employees':
      return {financeRevProvider, expensesRefreshProvider};
    case 'appointments':
      return {apptRevProvider};
    case 'queue_patients':
      return {queueRevProvider};
    case 'xrays':
      return {xrayVersionProvider};
    default:
      return {patientsRevProvider, financeRevProvider, expensesRefreshProvider};
  }
}

/// يدمج نبضات المزامنة: تجمع الكياناتِ وتُطلق مرةً بعد [window] من آخر
/// إضافة (مع سقفٍ أقصى [maxWait] كي لا تتجمّد الواجهة تحت سيلٍ متواصل).
class PulseCoalescer {
  PulseCoalescer(
    this.apply, {
    this.window = const Duration(milliseconds: 250),
    this.maxWait = const Duration(seconds: 1),
  });

  final void Function(Set<String> entities) apply;
  final Duration window;
  final Duration maxWait;

  final Set<String> _pending = {};
  bool _unknown = false;
  Timer? _timer;
  DateTime? _first;
  int flushes = 0;

  bool get hasPending => _timer != null || _pending.isNotEmpty || _unknown;

  /// كياناتٌ فارغة = مجهول (الكلّ).
  void add(Set<String> entities) {
    if (entities.isEmpty) {
      _unknown = true;
    } else {
      _pending.addAll(entities);
    }
    final now = DateTime.now();
    _first ??= now;
    _timer?.cancel();
    final left = maxWait - now.difference(_first!);
    final d = left < window ? (left.isNegative ? Duration.zero : left) : window;
    _timer = Timer(d, flush);
  }

  void flush() {
    _timer?.cancel();
    _timer = null;
    _first = null;
    if (_pending.isEmpty && !_unknown) return;
    final es = _unknown ? <String>{} : Set<String>.of(_pending);
    _pending.clear();
    _unknown = false;
    flushes++;
    apply(es);
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _pending.clear();
  }
}

/// ينبض مزوّداتِ كيانات المزامنة فوراً عبر [bump] (خالصة — قابلة للاختبار).
void applySyncPulse(
  Set<String> entities,
  void Function(StateProvider<int> p) bump,
) {
  for (final p in revsForSyncEntities(entities)) {
    bump(p);
  }
}

/// الإعداداتُ/الصلاحيات تنبض فوراً (بلا دمج): اسمُ المركز وقائمةُ العيادات
/// وبوابةُ الدخول تعتمد عليها، وتأخيرُها يُظهر القيمَ الافتراضية لحظةً.
bool isConfigClassPulse(Set<String> entities) =>
    entities.isEmpty ||
    entities.contains('settings') ||
    entities.contains('employees');

void applyConfigPulse(void Function(StateProvider<int> p) bump) {
  bump(configRevProvider);
  bump(clinicAccessRevProvider);
}
