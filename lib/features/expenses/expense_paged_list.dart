/// المرحلة 8 — قائمةُ بنودِ قسمٍ **بصفحاتٍ وبحث** (هاتف + مكتب).
///
/// كانت القائمةُ تُحضر كلَّ بنود الشهر (`getByMonth`) وتفكّ كتلَها ثم تبني
/// كلَّ الصفوف. الآن:
///   • **التفاصيل**: صفحةٌ من [kExpensesPageSize] بنداً (مفتاحُ تصفّحٍ
///     `(date, _mod, id)` بلا تكرارٍ ولا فقد) + «عرض المزيد».
///   • **الملخّص** منفصلٌ عن التفاصيل: عددٌ ومجموعٌ بقراءةِ عمود `amount`
///     وحدَه (بلا كتل). والمجموعُ المعروضُ بلا بحثٍ هو `categoryTotal`
///     **نفسُه كما كان** (لا تتغيّر أرقامُ الرأس ولا المجموعُ الفرعي).
///   • **بحثٌ** بالوصف/الملاحظة داخل الفترة والقسم (تأخيرُ 300 مث).
library;

import 'dart:async' show Timer, unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/money.dart' show fromCents;
import '../../core/theme/phone_glass_theme.dart';
import '../../data/repositories/expenses_repository.dart';
import '../../data/sync/money_coverage.dart'
    show ensureMoneyMonthsLoaded, moneyMonthsOfClosed;
import '../appointments/appointments_range.dart' show apptRangeFetcherProvider;
import 'expenses_screen.dart' show expensesRefreshProvider;

/// حجمُ الصفحة (بنودٌ).
const int kExpensesPageSize = 50;

/// **خطّافُ تغطيةِ الفترات التاريخية** — موصولٌ بتغطية المال (p5_finance).
///
/// فترةٌ غيرُ مغطّاةٍ محلياً (قديمةٌ لم تُسحب، أو جهازٌ لم يُكمل التاريخ)
/// تُجلب **الأشهرُ الناقصةُ وحدَها** بـ`ensureMoneyMonthsLoaded` — المنطقُ
/// نفسُه الذي تستعمله لافتةُ الخزينة/الأرباح (لا تكرار)، ولا نداءَ شبكةٍ
/// إن كان الشهرُ مغطّى (تاريخٌ كاملٌ/جُلب سابقاً). والقائمةُ تُحدَّث بعدها.
/// الوضعُ المحليُّ (لا قناةَ جلب) ⇒ `null` = لا شيء (السلوكُ السابق حرفياً).
/// (مراجعة wave B — كان خطّافاً فارغاً `TODO(p5_finance/coverage)`.)
final expensesEnsurePeriodProvider =
    Provider<Future<void> Function(String month)?>((ref) {
  final fetcher = ref.watch(apptRangeFetcherProvider);
  if (fetcher == null) return null;
  final ctx = ref.watch(syncContextProvider);
  return (String month) async {
    final m = moneyMonthsOfClosed(month, month);
    if (m == null) return;
    await ensureMoneyMonthsLoaded(ctx, fetcher, m);
  };
});

class ExpensePagedList extends ConsumerStatefulWidget {
  const ExpensePagedList({
    super.key,
    required this.category,
    required this.label,
    required this.addButton,
    required this.rowBuilder,
    required this.emptyBuilder,
  });

  final String category;
  final String label;

  /// زرُّ «بند» (يبقى في القسم لأن حوارَه هناك).
  final Widget addButton;
  final Widget Function(Map<String, Object?> expense) rowBuilder;
  final Widget Function() emptyBuilder;

  @override
  ConsumerState<ExpensePagedList> createState() => _ExpensePagedListState();
}

class _ExpensePagedListState extends ConsumerState<ExpensePagedList> {
  final _searchCtl = TextEditingController();
  Timer? _debounce;

  String _query = '';
  String _scope = '';
  String _rev = '';
  int _hookedFor = 0;

  List<Map<String, Object?>> _items = const [];
  ExpenseCursor? _cursor;
  bool _hasMore = false;
  int _count = 0;
  int _queryCents = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtl.dispose();
    super.dispose();
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) setState(() => _query = v.trim());
    });
  }

  /// يعيد القراءةَ متى تغيّر النطاقُ (شهر/قسم/بحث) أو النبضة. وعند النبضة
  /// وحدَها يُبقي عمقَ التصفّح الحالي (لا يقفز المستخدم لأعلى بعد تعديل).
  void _sync(ExpensesRepository repo, String month, String rev) {
    final scope = '$month|${widget.category}|$_query';
    if (scope == _scope && rev == _rev) return;
    final keepDepth = scope == _scope;
    final limit = keepDepth && _items.length > kExpensesPageSize
        ? _items.length
        : kExpensesPageSize;
    _scope = scope;
    _rev = rev;
    final page = repo.pageByMonth(month,
        category: widget.category, query: _query, limit: limit);
    final sum =
        repo.periodSummary(month, category: widget.category, query: _query);
    _items = page.items;
    _cursor = page.next;
    _hasMore = page.hasMore;
    _count = sum.count;
    _queryCents = sum.cents;
  }

  void _more(ExpensesRepository repo, String month) {
    final page = repo.pageByMonth(month,
        category: widget.category,
        query: _query,
        after: _cursor,
        limit: kExpensesPageSize);
    // دفاعٌ: لا تكرارَ حتى لو تداخلت صفحتان (معرّفٌ مرّةً واحدة).
    final seen = {for (final e in _items) '${e['id']}'};
    setState(() {
      _items = [
        ..._items,
        for (final e in page.items)
          if (seen.add('${e['id']}')) e,
      ];
      _cursor = page.next;
      _hasMore = page.hasMore;
    });
  }

  @override
  Widget build(BuildContext context) {
    final refresh = ref.watch(expensesRefreshProvider);
    final month = ref.watch(selectedMonthProvider);
    final repos = ref.watch(reposProvider);
    final repo = repos.expenses;

    // خطّافُ التغطية: مرّةً لكلِّ شهرٍ جديد (غيرُ مُفعَّلٍ افتراضياً).
    final hook = ref.read(expensesEnsurePeriodProvider);
    if (hook != null && _hookedFor != month.hashCode) {
      _hookedFor = month.hashCode;
      unawaited(hook(month).then((_) {
        if (mounted) ref.read(expensesRefreshProvider.notifier).state++;
      }));
    }

    _sync(repo, month, '$refresh|${identityHashCode(repos)}');
    final searching = _query.isNotEmpty;
    final subtotal = searching
        ? fromCents(_queryCents)
        : repo.categoryTotal(month, widget.category);
    final g = GlassColors.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${widget.label} ($_count)',
                        key: const Key('exp-count'),
                        style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: g.brandText)),
                    Text(
                        searching
                            ? 'مجموع نتائج البحث: ${subtotal.toStringAsFixed(2)}'
                            : 'مجموع الشهر: ${subtotal.toStringAsFixed(2)}',
                        key: const Key('exp-subtotal'),
                        style: TextStyle(fontSize: 11.5, color: g.mut)),
                  ],
                ),
              ),
              widget.addButton,
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
          child: SizedBox(
            height: 36,
            child: TextField(
              key: const Key('exp-search'),
              controller: _searchCtl,
              style: const TextStyle(fontSize: 12),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'بحث بالوصف أو الملاحظة…',
                prefixIcon: const Icon(Icons.search_rounded, size: 16),
                prefixIconConstraints:
                    const BoxConstraints(minWidth: 30, minHeight: 30),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              onChanged: _onSearch,
            ),
          ),
        ),
        Expanded(
          child: _items.isEmpty
              ? (searching
                  ? Center(
                      child: Text('لا نتائج مطابقة للبحث',
                          key: const Key('exp-no-results'),
                          style: TextStyle(fontSize: 12.5, color: g.mut)))
                  : widget.emptyBuilder())
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 20),
                  itemCount: _items.length + (_hasMore ? 1 : 0),
                  itemBuilder: (_, i) {
                    if (i == _items.length) {
                      return Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: OutlinedButton(
                          key: const Key('exp-more'),
                          onPressed: () => _more(repo, month),
                          child: const Text('عرض المزيد'),
                        ),
                      );
                    }
                    return widget.rowBuilder(_items[i]);
                  },
                ),
        ),
      ],
    );
  }
}
