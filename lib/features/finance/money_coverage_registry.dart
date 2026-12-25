/// ============================================================================
///  م-مرحلة5 — **سجلُّ المدى المعروض** لشاشات المال (بلا مراقبةٍ جديدة)
/// ============================================================================
///
/// ## لماذا سجلٌّ لا تعديلٌ في الشاشات
/// شاشاتُ الخزينة والأرباح والكشف (هاتفاً ومكتباً) تعرف مداها في حالتها
/// الداخلية، وكلُّها تقرأ عبر مزوّدَين فقط: `rangeMoneyTablesProvider`
/// (والشهريُّ فوقه) و`statementTablesProvider`. فالمزوّدان **يُعلنان** مداهما
/// هنا ما داما مراقَبين (`ref.onDispose` يسحب الإعلان)، ولافتةُ التغطية
/// تقرأ السجلَّ — فلا تُلمس الشاشاتُ ولا يتغيّر رقمٌ واحد.
///
/// ## 🔴 ولماذا لا مزوّدَ حالةٍ يُكتب من داخل البناء
/// كتابةُ مزوّدٍ آخر أثناء بناء مزوّد ممنوعةٌ في Riverpod، وإضافةُ مراقبةٍ
/// جديدةٍ لمزوّدَي المال تعيد فتحَ صنفِ «المُعيَّن الماسيّ» الذي أسقط اختبارَي
/// تبديل الحساب (م32 · م36 — انظر رأس `dayTablesProvider`). فالسجلُّ كائنٌ
/// عاديٌّ يُقرأ بـ`ref.read` (لا تبعيةَ)، وإشعارُه **مؤجَّلٌ إلى microtask**
/// ومُجمَّع — فلا `setState` أثناء بناءٍ جارٍ.
library;

import 'dart:async' show scheduleMicrotask;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/sync/money_coverage.dart'
    show MoneyMonths, moneyMonthsOfClosed, moneyMonthsOfHalfOpen;

class MoneyCoverageRegistry {
  final Map<MoneyMonths, int> _live = {};
  final Map<MoneyMonths, int> _raw = {};
  final List<void Function()> _listeners = [];
  bool _scheduled = false;
  bool _disposed = false;

  /// الأمدية المعروضة الآن (نسخة).
  List<MoneyMonths> get live => _live.keys.toList();

  /// A treasury detail cannot be satisfied by an aggregate snapshot.
  bool requiresRawMonth(String month) => _raw.keys.any(
    (m) => m.first.compareTo(month) <= 0 && m.last.compareTo(month) >= 0,
  );

  void acquire(MoneyMonths m, {bool raw = false}) {
    if (_disposed) return;
    _live[m] = (_live[m] ?? 0) + 1;
    if (raw) _raw[m] = (_raw[m] ?? 0) + 1;
    _notify();
  }

  void release(MoneyMonths m, {bool raw = false}) {
    if (_disposed) return;
    if (raw) {
      final r = (_raw[m] ?? 0) - 1;
      if (r <= 0) {
        _raw.remove(m);
      } else {
        _raw[m] = r;
      }
    }
    final n = (_live[m] ?? 0) - 1;
    if (n <= 0) {
      _live.remove(m);
    } else {
      _live[m] = n;
    }
    _notify();
  }

  void addListener(void Function() l) => _listeners.add(l);

  void removeListener(void Function() l) => _listeners.remove(l);

  void _notify() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      if (_disposed) return;
      for (final l in List.of(_listeners)) {
        try {
          l();
        } catch (_) {
          /* مستمعٌ عاطلٌ لا يُسقط البقية */
        }
      }
    });
  }

  void dispose() {
    _disposed = true;
    _listeners.clear();
    _live.clear();
    _raw.clear();
  }
}

/// سجلٌّ واحدٌ لكلِّ حاوية (يُحرَّر معها).
final moneyCoverageRegistryProvider = Provider<MoneyCoverageRegistry>((ref) {
  final r = MoneyCoverageRegistry();
  ref.onDispose(r.dispose);
  return r;
});

void _track(Ref ref, MoneyMonths? m) {
  if (m == null) return;
  try {
    final reg = ref.read(moneyCoverageRegistryProvider);
    reg.acquire(m);
    ref.onDispose(() => reg.release(m));
  } catch (_) {
    /* أفضلُ جهد — الإعلانُ لا يُسقط قراءةَ المال أبداً */
  }
}

/// يُعلن مدىً نصفَ مفتوح `[from, toExcl)` (`MoneyRange`) معروضاً.
void trackMoneyRange(Ref ref, String from, String toExcl) =>
    _track(ref, moneyMonthsOfHalfOpen(from, toExcl));

/// يُعلن مدى كشفٍ مغلقاً `[from..to]` معروضاً.
void trackMoneyClosedRange(Ref ref, String from, String to) =>
    _track(ref, moneyMonthsOfClosed(from, to));

/// Separate scoped demand for screens that display detailed transaction rows.
/// A full money snapshot must never hide an empty or incomplete detail list.
final rawMoneyMonthRequiredProvider = Provider.autoDispose.family<void, String>(
  (ref, month) {
    final reg = ref.read(moneyCoverageRegistryProvider);
    final m = (first: month, last: month);
    reg.acquire(m, raw: true);
    ref.onDispose(() => reg.release(m, raw: true));
  },
);
