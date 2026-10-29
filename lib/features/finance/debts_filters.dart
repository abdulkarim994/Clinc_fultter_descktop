/// م497 — مرشّحاتُ الديون المشتركةُ بين الهاتفِ والمكتب (قاعدةُ المنصّتين)
/// + جلبُ نطاقِ الديونِ من السحابةِ عند غيابه محلياً (قناةُ م493 نفسُها).
///
/// 🔴 **الديونُ دائمة**: جدولُ `debts` خارج `kTieredTables` وخارج
/// `kSpaceTables` — لا يُخلى أبداً (مسدَّداً كان أو لا). هذا الملفُّ لا
/// يمسّ ذلك؛ الحراسةُ في `test/m497_debts_permanent_test.dart`.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../app/providers.dart' show reposProvider, syncEngineProvider;
import 'coverage_banner.dart' show IncompleteTotal;
import 'total_guard.dart';

/// حالةُ العرض: `unpaid` (الافتراضيُّ)، `paid`، `all`.
final debtsStatusFilterProvider =
    StateProvider<String>((ref) => 'unpaid');

/// نطاقُ التاريخِ المطبَّق (فارغٌ = بلا حدّ).
final debtsRangeFromProvider = StateProvider<String>((ref) => '');
final debtsRangeToProvider = StateProvider<String>((ref) => '');

/// هل المدى مفعَّلٌ؟ (الطرفان مطلوبان كي لا يُجلب نطاقٌ مفتوحٌ بلا سقف.)
bool debtsRangeActive(String from, String to) =>
    from.isNotEmpty && to.isNotEmpty;

String fmtDebtsDate(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// م497 — المرشّحُ المشتركُ حرفاً بين الشاشتين (منطقُ v55 السابقُ نفسُه
/// للبحثِ والعيادة، مع إضافةِ الحالةِ والنطاق). يستقبلُ القائمةَ المفروزةَ
/// سلفاً فيحفظ ترتيبَها النسبيَّ (م343).
List<Map<String, Object?>> applyDebtsFilters(
  List<Map<String, Object?>> sorted, {
  String query = '',
  String clinic = '',
  String status = 'unpaid',
  String from = '',
  String to = '',
}) {
  final q = query.trim();
  final qDigits = q.replaceAll(RegExp(r'[^0-9]'), '');
  final ranged = debtsRangeActive(from, to);
  return [
    for (final d in sorted)
      if (_matchesQuery(d, q, qDigits) &&
          (clinic.isEmpty || d['clinic'] == clinic) &&
          _matchesStatus(d, status) &&
          (!ranged || _inRange('${d['date'] ?? ''}', from, to)))
        d,
  ];
}

bool _matchesQuery(Map<String, Object?> d, String q, String qDigits) {
  if (q.isEmpty) return true;
  if ('${d['name'] ?? ''}'.contains(q)) return true;
  if (qDigits.isEmpty) return false;
  return '${d['phone'] ?? ''}'
      .replaceAll(RegExp(r'[^0-9]'), '')
      .contains(qDigits);
}

bool _matchesStatus(Map<String, Object?> d, String status) {
  final paid = d['status'] == 'paid';
  if (status == 'paid') return paid;
  if (status == 'all') return true;
  return !paid;
}

bool _inRange(String date, String from, String to) =>
    date.isNotEmpty && date.compareTo(from) >= 0 && date.compareTo(to) <= 0;

/// هل توجد محلياً أيُّ ديونٍ في النطاق؟ (قرارُ الجلبِ التلقائيِّ — بلا حجب.)
bool debtsLocalRangeEmpty(
  List<Map<String, Object?>> debts,
  String from,
  String to,
) {
  if (!debtsRangeActive(from, to)) return false;
  for (final d in debts) {
    if (_inRange('${d['date'] ?? ''}', from, to)) return false;
  }
  return true;
}

/// حالةُ جلبِ نطاقِ الديونِ: يعمل؟ كم دُمج؟ لأيِّ نطاق؟
class DebtsCloudState {
  const DebtsCloudState({
    this.busy = false,
    this.rows = 0,
    this.key = '',
    this.hasMore = false,
    this.afterDate,
    this.afterId,
  });

  final bool busy;
  final int rows;
  final String key;

  /// م498 (r4-2) — بقيَ ما يُجلب: نعرض «المزيد» ونستأنف من [afterDate]/[afterId].
  final bool hasMore;
  final String? afterDate;
  final String? afterId;

  DebtsCloudState copyWith({
    bool? busy,
    int? rows,
    String? key,
    bool? hasMore,
    String? afterDate,
    String? afterId,
    bool clearCursor = false,
  }) =>
      DebtsCloudState(
        busy: busy ?? this.busy,
        rows: rows ?? this.rows,
        key: key ?? this.key,
        hasMore: hasMore ?? this.hasMore,
        afterDate: clearCursor ? null : (afterDate ?? this.afterDate),
        afterId: clearCursor ? null : (afterId ?? this.afterId),
      );
}

/// م498 — عمرُ الدينِ بالأيام (من تاريخِ الدينِ إلى اليوم): عمودُ «العمر»
/// يساعد على ترتيبِ التحصيل. تاريخٌ غائبٌ أو مستقبليٌّ ⇒ null (يُعرض «—»).
int? debtAgeDays(String date, {DateTime? now}) {
  final d = DateTime.tryParse(date.trim());
  if (d == null) return null;
  final t = now ?? DateTime.now();
  final days =
      DateTime(t.year, t.month, t.day).difference(DateTime(d.year, d.month, d.day)).inDays;
  return days < 0 ? null : days;
}

/// نصُّ عمودِ العمر: «اليوم» لصفرٍ، وإلا «N يوم».
String debtAgeLabel(String date, {DateTime? now}) {
  final days = debtAgeDays(date, now: now);
  if (days == null) return '—';
  return days == 0 ? 'اليوم' : '$days يوم';
}

/// م497 — جالبُ النطاق: `fetchRangeNow(entity: 'debts')` (م493) مرّةً لكلِّ
/// نطاقٍ عند فراغِه محلياً، أو يدوياً بالزرِّ. **لا يرمي ولا يحجب**: الديونُ
/// المعروضةُ تبقى، والصفوفُ تلحق ويُعاد البناءُ بنبضةِ الإسقاط.
class DebtsCloudNotifier extends StateNotifier<DebtsCloudState> {
  DebtsCloudNotifier(this.ref) : super(const DebtsCloudState());

  final Ref ref;

  Future<void> fetchFor(
    String from,
    String to, {
    bool force = false,
  }) async {
    if (!debtsRangeActive(from, to)) return;
    final key = '$from|$to';
    if (state.busy) return;
    if (!force && state.key == key) return;
    state = DebtsCloudState(busy: true, key: key);
    var n = state.rows;
    var more = false;
    String? afterDate;
    String? afterId;
    try {
      final r = await ref
          .read(syncEngineProvider)
          .fetchRangePage(entity: 'debts', from: from, to: to);
      n = r.merged;
      more = r.hasMore;
      afterDate = r.afterDate;
      afterId = r.afterId;
    } catch (_) {/* أفضل جهد — الشاشةُ لا تسقط */}
    if (!mounted) return;
    state = DebtsCloudState(
      busy: false,
      rows: n,
      key: key,
      hasMore: more,
      afterDate: afterDate,
      afterId: afterId,
    );
  }

  /// م498 (r4-2) — «جلب المزيد»: يكمل من موضعِ الاستئناف ويجمع العدد.
  Future<void> fetchMore() async {
    final s = state;
    if (s.busy || !s.hasMore || s.key.isEmpty) return;
    final parts = s.key.split('|');
    if (parts.length != 2) return;
    state = s.copyWith(busy: true);
    try {
      final r = await ref.read(syncEngineProvider).fetchRangePage(
            entity: 'debts',
            from: parts[0],
            to: parts[1],
            afterDate: s.afterDate,
            afterId: s.afterId,
          );
      if (!mounted) return;
      state = DebtsCloudState(
        busy: false,
        rows: s.rows + r.merged,
        key: s.key,
        hasMore: r.hasMore,
        afterDate: r.afterDate,
        afterId: r.afterId,
      );
    } catch (_) {
      if (mounted) state = s.copyWith(busy: false);
    }
  }

  /// نطاقٌ جديدٌ ⇒ لا تُعرض شهادةُ جلبٍ قديمة.
  void resetFor(String key) {
    if (state.key == key) return;
    state = DebtsCloudState(key: key);
  }
}

final debtsCloudProvider =
    StateNotifierProvider<DebtsCloudNotifier, DebtsCloudState>(
  (ref) => DebtsCloudNotifier(ref),
);

/// م497 — شريطُ النطاقِ الفعّال + شهادةُ الجلبِ/تقدّمِه. هادئٌ لا يحجب.
class DebtsRangeBadge extends ConsumerWidget {
  const DebtsRangeBadge({super.key, required this.from, required this.to});

  final String from;
  final String to;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final db = ref.watch(reposProvider).db;
    if (!debtsRangeActive(from, to)) {
      final life = assessDebtsLifetime(db);
      if (life.isFinal) return const SizedBox.shrink();
      return IncompleteTotal(
        assessment: life,
        compact: true,
      );
    }
    final cloud = ref.watch(debtsCloudProvider);
    final key = '$from|$to';
    final range = assessDebtsRange(db, from, to);
    final partial =
        !range.isFinal || (cloud.key == key && (cloud.hasMore || cloud.busy));
    return Container(
      key: const Key('debts-range-badge'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.green.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            cloud.busy ? Icons.cloud_download_outlined : Icons.date_range,
            size: 15,
            color: Colors.green,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              cloud.busy
                  ? 'النطاق $from → $to — جارٍ الجلب، القائمة ليست إجمالي الفترة'
                  : partial
                      ? 'النطاق $from → $to — جزئي ويحتاج جلب، ليس إجمالي الفترة'
                      : (cloud.key == key && cloud.rows > 0)
                          ? 'النطاق $from → $to — جُلبت ${cloud.rows} من السحابة'
                          : 'النطاق $from → $to',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11.5),
            ),
          ),
          if (!cloud.busy && cloud.key == key && cloud.hasMore)
            TextButton(
              key: const Key('debts-range-fetch-more'),
              onPressed: () =>
                  ref.read(debtsCloudProvider.notifier).fetchMore(),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 26),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('المزيد', style: TextStyle(fontSize: 11)),
            ),
          if (!cloud.busy)
            TextButton(
              key: const Key('debts-range-fetch'),
              onPressed: () =>
                  ref.read(debtsCloudProvider.notifier).fetchFor(from, to,
                      force: true),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 26),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('جلب', style: TextStyle(fontSize: 11)),
            ),
          SizedBox(
            width: 26,
            height: 26,
            child: InkWell(
              key: const Key('debts-range-clear'),
              borderRadius: BorderRadius.circular(6),
              onTap: () {
                ref.read(debtsRangeFromProvider.notifier).state = '';
                ref.read(debtsRangeToProvider.notifier).state = '';
                ref.read(debtsCloudProvider.notifier).resetFor('');
              },
              child: const Icon(Icons.close_rounded, size: 14),
            ),
          ),
        ],
      ),
    );
  }
}

/// م497 — «جلبُ نطاقِ الديون» من قائمة الفلاتر (نافذةُ المدى المادّية).
Future<bool> pickDebtsRange(BuildContext context, WidgetRef ref) async {
  final curFrom = _parse(ref.read(debtsRangeFromProvider));
  final curTo = _parse(ref.read(debtsRangeToProvider));
  final now = DateTime.now();
  final range = await showDateRangePicker(
    context: context,
    firstDate: DateTime(2015),
    lastDate: DateTime(now.year + 1, 12, 31),
    initialDateRange: curFrom != null && curTo != null
        ? DateTimeRange(start: curFrom, end: curTo)
        : DateTimeRange(
            start: DateTime(now.year - 1),
            end: now,
          ),
    helpText: 'نطاق ديون تاريخ',
    saveText: 'تطبيق',
  );
  if (range == null) return false;
  ref.read(debtsRangeFromProvider.notifier).state = fmtDebtsDate(range.start);
  ref.read(debtsRangeToProvider.notifier).state = fmtDebtsDate(range.end);
  ref.read(debtsCloudProvider.notifier).resetFor(
        '${fmtDebtsDate(range.start)}|${fmtDebtsDate(range.end)}',
      );
  return true;
}

DateTime? _parse(String s) {
  if (s.isEmpty) return null;
  return DateTime.tryParse(s);
}
