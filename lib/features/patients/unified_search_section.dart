/// ============================================================================
///  البحث الموحّد — **ذيلُ القائمة الواحدة**: نتائجُ الخادم + المزيد + الحالة
/// ============================================================================
///
///  ودجةٌ واحدةٌ تُلحَق **بنهاية قائمة النتائج المحلية نفسِها** في الأسطح
///  الثلاثة (بوابة السجلات بالهاتف · مربعُ بحث العيادة · لوحُ السجلات بالمكتب)
///  — فلا قائمةٌ ثانيةٌ ولا قسمُ «أرشيف»: النتيجةُ المحليةُ بطاقتُها القائمة،
///  والخادميةُ التي لا نظيرَ محلياً لها تُلحَق تحتها، ثم «عرض المزيد».
///
///  • **لا ملفَّ يُحمَّل للعرض**: البطاقةُ من صفٍّ نحيف (اسم/رقم ملف/عيادة).
///  • **النقرُ على نتيجةٍ خادميةٍ فقط**: مؤشّرُ تحميلٍ ثم
///    تهيئةُ registry والتحققُ من المعرّف والاسم ثم الفتحُ بالمسار القائم
///    (`openPatientProfileByName` بالهاتف، أو اختيارُ اللوح الأيسر بالمكتب).
///    والحاضرُ محلياً يُفتح فوراً بلا انتظار.
///  • **«لا توجد نتائج» ≠ «تعذّر الاتصال بالخادم»** — عبارتان وحالتان.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart'
    show
        cloudConfigProvider,
        clinicsProvider,
        reposProvider,
        syncContextProvider,
        syncEngineProvider;
import '../../core/search/normalize.dart' show normalizeSearchName;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../widgets/app_skeleton.dart'
    show AppSkeleton, AppSkeletonGate, AppSkeletonVariant;
import '../../data/search/patient_search_session.dart';
import '../../data/sync/feature_flags.dart' show isColdNameSearchEnabled;
import '../../data/sync/transport.dart'
    show PatientSearchFailure, UnifiedPatientSearchTransport;
import 'open_patient_profile.dart' show openPatientProfileByName;
import 'patient_registry_open.dart'
    show PatientRegistryOpenResult, ensurePatientRegistryIdentity;

/// نصُّ الخطأ الموحّد (لا يُخلط بـ«لا نتائج»).
const String kSearchServerErrorText = 'تعذّر الاتصال بالخادم';

/// مفتاحُ مطابقةِ بطاقةٍ محلية بنتيجةٍ خادمية: الاسمُ المطبَّع + العيادة.
/// [clinic] فارغةٌ ⇒ مفتاحُ الاسم وحدَه (`|*`).
String unifiedLocalKey(String name, String clinic) {
  final c = clinic.trim();
  return '${normalizeSearchName(name)}|${c.isEmpty ? '*' : c}';
}

/// جلسةٌ موصولةٌ بمزوّدات التطبيق: النقلُ الحاليُّ وبوابةُ الشبكة نفسُها التي
/// يستعملها المحرّك، وعلمُ `coldNameSearch` مخرجَ طوارئ (إطفاؤه يعيد البحثَ
/// محلياً بحتاً كما كان).
///
/// ⚠️ **الخادمُ يُسأل في الوضع السحابيّ وحدَه** (`cloudConfigProvider` غيرُ
/// null): في «الوضع المحليّ» النقلُ خادمٌ مزيّفٌ في الذاكرة لا خادمَ حقيقياً،
/// فسؤالُه وهمٌ — والسلوكُ هناك يبقى محلياً حرفياً كما كان.
///
/// 🔴 تُنشأ في `initState` وتُتلف في `dispose` (لا في `build`).
PatientSearchSession createAppPatientSearchSession(
  WidgetRef ref, {
  String? Function()? clinicFilter,
}) => PatientSearchSession(
  transport: () {
    final t = ref.read(syncContextProvider).transport;
    return t is UnifiedPatientSearchTransport
        ? t as UnifiedPatientSearchTransport
        : null;
  },
  isOnline: () => ref.read(syncContextProvider).isOnline(),
  serverEnabled: () =>
      isColdNameSearchEnabled() && ref.read(cloudConfigProvider) != null,
  clinicFilter: clinicFilter,
);

class UnifiedSearchServerSection extends ConsumerStatefulWidget {
  const UnifiedSearchServerSection({
    super.key,
    required this.session,
    required this.localKeys,
    required this.hasLocalResults,
    this.emptyText = 'لا توجد نتائج',
    this.onOpenSelected,
  });

  final PatientSearchSession session;

  /// مفاتيحُ البطاقات المحلية المعروضة ([unifiedLocalKey]) — نتيجةٌ خادميةٌ
  /// تطابق إحداها لا تُكرَّر تحتها.
  final Set<String> localKeys;

  /// هل في القائمة المحلية فوقنا بطاقاتٌ؟ (يحكم ظهورَ «لا توجد نتائج».)
  final bool hasLocalResults;

  final String emptyText;

  /// المكتب: يختار الملفَّ في اللوح الأيسر بدل دفع صفحة. null ⇒ الهاتف.
  final void Function(PatientSearchHit hit, String clinicName)? onOpenSelected;

  @override
  ConsumerState<UnifiedSearchServerSection> createState() =>
      _UnifiedSearchServerSectionState();
}

class _UnifiedSearchServerSectionState
    extends ConsumerState<UnifiedSearchServerSection> {
  /// معرّفُ النتيجة التي يُجلب ملفُّها الآن (مؤشّرُ التحميل + منعُ نقرٍ ثانٍ).
  String? _opening;

  bool _shownLocally(PatientSearchHit h, String clinicName) =>
      widget.localKeys.contains(unifiedLocalKey(h.name, clinicName)) ||
      (clinicName.trim().isEmpty &&
          widget.localKeys.any(
            (k) => k.startsWith('${normalizeSearchName(h.name)}|'),
          ));

  Future<void> _open(PatientSearchHit h, String clinicName) async {
    if (_opening != null) return;
    final repos = ref.read(reposProvider);
    final contextAtStart = ref.read(syncContextProvider);
    final needsColdSearch = repos.patients.getById(h.id) == null;
    // Set the guard before awaiting even for a local hit; the registry check
    // returns a Future in both cases, so a second tap can otherwise race it.
    _opening = h.id;
    if (needsColdSearch) setState(() {});
    final result = await ensurePatientRegistryIdentity(
      repos: repos,
      contextAtStart: contextAtStart,
      currentContext: () => ref.read(syncContextProvider),
      currentRepos: () => ref.read(reposProvider),
      patientId: h.id,
      patientName: h.name,
      searchCold: (name) =>
          ref.read(syncEngineProvider).searchColdPatientsNow(name),
    );
    if (!mounted) return;
    if (result == PatientRegistryOpenResult.staleContext) {
      setState(() => _opening = null);
      return;
    }
    if (result != PatientRegistryOpenResult.ready) {
      setState(() => _opening = null);
      showAppToast(
        context,
        'تعذّر تأكيد سجل المريض نفسه من الخادم — تحقّق من الاتصال وأعد المحاولة',
      );
      return;
    }
    setState(() => _opening = null);
    if (!mounted) return;
    final select = widget.onOpenSelected;
    if (select != null) {
      select(h, clinicName);
      return;
    }
    openPatientProfileByName(
      context,
      ref,
      h.name,
      patientId: h.id,
      clinic: clinicName,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 🔴 القراءةُ هنا في بناء الحالة لا داخل باني المستمِع (قاعدةُ Riverpod).
    final clinics = ref.watch(clinicsProvider);
    return ListenableBuilder(
      listenable: widget.session,
      builder: (context, _) => _body(context, clinics),
    );
  }

  Widget _body(BuildContext context, List<String> clinics) {
    final s = widget.session;
    if (s.query.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.color?.withValues(alpha: .75);

    final serverOnly = <(PatientSearchHit, String)>[
      for (final h in s.serverHits)
        if (!_shownLocally(h, clinicDisplayName(h.clinicId, clinics)))
          (h, clinicDisplayName(h.clinicId, clinics)),
    ];
    final showEmpty =
        !widget.hasLocalResults &&
        serverOnly.isEmpty &&
        !s.loadingFirstPage &&
        s.failure == null &&
        !s.hasMore;

    return Column(
      key: const Key('unified-search-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (s.serverActive && s.clinicFilter != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 2),
            child: Text(
              'نتائج الخادم مقصورة على هذه العيادة',
              key: const Key('server-search-scope'),
              style: TextStyle(fontSize: 11, color: muted),
            ),
          ),
        for (final (h, clinicName) in serverOnly)
          Card(
            margin: const EdgeInsets.symmetric(vertical: 3),
            child: ListTile(
              key: Key('server-hit-${h.id}'),
              dense: true,
              leading: const CircleAvatar(
                radius: 16,
                child: Icon(Icons.cloud_outlined, size: 17),
              ),
              title: Text(
                h.name,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              subtitle: Text(
                [
                  if (h.fileCode.trim().isNotEmpty) 'ملف ${h.fileCode.trim()}',
                  if (clinicName.isNotEmpty) clinicName,
                  'من الخادم',
                ].join(' • '),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: muted),
              ),
              trailing: _opening == h.id
                  ? const SizedBox(
                      key: Key('server-hit-opening'),
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.chevron_left_rounded, size: 18),
              onTap: _opening != null ? null : () => _open(h, clinicName),
            ),
          ),
        if (s.loadingFirstPage && serverOnly.isEmpty)
          AppSkeletonGate(
            key: const Key('server-search-loading'),
            isLoading: true,
            hasData: false,
            delay: const Duration(milliseconds: 180),
            placeholderHeight: 244,
            skeletonBuilder: (_) => const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: AppSkeleton(
                variant: AppSkeletonVariant.searchRow,
                itemCount: 4,
              ),
            ),
            builder: (_) => const SizedBox.shrink(),
          ),
        if (s.failure != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                Text(
                  s.failure == PatientSearchFailure.offline
                      ? '$kSearchServerErrorText — الجهاز غير متصل بالإنترنت'
                      : kSearchServerErrorText,
                  key: const Key('server-search-error'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.error,
                  ),
                ),
                TextButton(
                  key: const Key('server-search-retry'),
                  onPressed: () => s.retry(),
                  child: const Text('إعادة المحاولة'),
                ),
              ],
            ),
          ),
        if (s.hasMore)
          Center(
            child: s.loadingMore
                ? const Padding(
                    padding: EdgeInsets.all(10),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : TextButton(
                    key: const Key('server-search-more'),
                    onPressed: () => s.loadMore(),
                    child: const Text('عرض المزيد'),
                  ),
          ),
        if (showEmpty)
          Padding(
            padding: const EdgeInsets.all(18),
            child: Center(
              child: Text(
                widget.emptyText,
                key: const Key('search-no-results'),
                style: TextStyle(fontSize: 12.5, color: muted),
              ),
            ),
          ),
      ],
    );
  }
}
