import 'dart:async' show unawaited;

import 'package:flutter/material.dart';

import '../../data/db/local_db.dart' as local_db;
import '../../widgets/app_skeleton.dart' show AppSkeleton, AppSkeletonVariant;
import '../../data/repositories/patient_read_repository.dart'
    show PatientVisitContext, PatientVisitKey;

/// Lazy sliver rendering for the profile's already-bounded visit pages.
///
/// This widget accepts only session-loaded rows and their page-scoped context;
/// it has no repository or full-history input.
class PatientVisitsList extends StatelessWidget {
  const PatientVisitsList({
    super.key,
    required this.items,
    required this.contexts,
    required this.fullCount,
    required this.pageError,
    this.contextError,
    this.isLoadingContexts = false,
    this.onRetryContexts,
    this.isUnavailable = false,
    this.isHistoryIncomplete = false,
    required this.isLoading,
    required this.isLoadingMore,
    required this.hasMore,
    required this.onMore,
    required this.itemBuilder,
    this.accentColor,
    this.titleColor,
    this.mutedColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 9),
  });

  final List<local_db.Row> items;
  final Map<PatientVisitKey, PatientVisitContext> contexts;
  final int fullCount;
  final Object? pageError;
  final Object? contextError;
  final bool isLoadingContexts;
  final Future<void> Function()? onRetryContexts;
  final bool isUnavailable;
  final bool isHistoryIncomplete;
  final bool isLoading;
  final bool isLoadingMore;
  final bool hasMore;
  final Future<void> Function() onMore;
  final Color? accentColor;
  final Color? titleColor;
  final Color? mutedColor;
  final EdgeInsetsGeometry padding;
  final Widget Function(
    BuildContext context,
    local_db.Row item,
    int index,
    PatientVisitContext? visitContext,
  )
  itemBuilder;

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: padding,
    sliver: SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            key: const Key('pp-visits-list'),
            padding: const EdgeInsets.fromLTRB(6, 8, 6, 4),
            child: Row(
              children: [
                Container(
                  width: 5,
                  height: 17,
                  decoration: BoxDecoration(
                    color:
                        accentColor ?? Theme.of(context).colorScheme.secondary,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    'السجلات ($fullCount)',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      color: titleColor,
                    ),
                  ),
                ),
                Text(
                  'المحمّل: ${items.length}',
                  key: const Key('pp-visit-loaded-count'),
                  style: TextStyle(
                    fontSize: 11,
                    color:
                        mutedColor ??
                        Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (contextError != null && !isLoadingContexts)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                children: [
                  const Text(
                    'تعذّر تحميل تفاصيل الزيارات المرتبطة؛ السجلات باقية دون تسميات غير مؤكدة.',
                    key: Key('pp-visits-context-error'),
                    textAlign: TextAlign.center,
                  ),
                  if (onRetryContexts case final retry?)
                    TextButton(
                      key: const Key('pp-visit-context-retry'),
                      onPressed: isLoadingContexts
                          ? null
                          : () => unawaited(retry()),
                      child: Text(
                        isLoadingContexts
                            ? 'جارٍ التحميل…'
                            : 'إعادة تحميل التفاصيل',
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (items.isNotEmpty)
          SliverList(
            delegate: SliverChildBuilderDelegate((context, index) {
              final item = items[index];
              final visitKey = PatientVisitKey(
                kind: '${item['_kind'] ?? ''}',
                id: '${item['id'] ?? ''}',
              );
              return KeyedSubtree(
                key: ValueKey<PatientVisitKey>(visitKey),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    itemBuilder(context, item, index, contexts[visitKey]),
                    if (!contexts.containsKey(visitKey) && isLoadingContexts)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        child: AppSkeleton(
                          key: Key('pp-visit-context-loading'),
                          variant: AppSkeletonVariant.textLine,
                          height: 12,
                          width: 140,
                        ),
                      )
                    else if (!contexts.containsKey(visitKey))
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        child: Text(
                          'تفاصيل الربط ورقم الدفعة غير متاحة حالياً.',
                          key: Key('pp-visit-context-unavailable'),
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                  ],
                ),
              );
            }, childCount: items.length),
          )
        else if (!isLoading && pageError == null && !isUnavailable && fullCount == 0)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: isHistoryIncomplete
                  ? const Text('لا زيارات محلية؛ لم يتأكد اكتمال السجل الخادمي.',
                      key: Key('pp-visits-local-empty'))
                  : const Text('لا سجلات بعد', key: Key('pp-visits-empty')),
            ),
          ),
        // Preserve the continuation control at its current scroll position
        // while loading; placing a new skeleton before it pushed the button
        // out of the viewport and made the retry jump.
        SliverToBoxAdapter(child: _control(context)),
        if (isLoadingMore)
          const SliverToBoxAdapter(
            child: AppSkeleton(
              key: Key('pp-visits-more-skeleton'),
              variant: AppSkeletonVariant.patientCard,
              padding: EdgeInsets.symmetric(vertical: 8),
            ),
          ),
      ],
    ),
  );

  Widget _control(BuildContext context) {
    if (isUnavailable) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            const Text(
              'تعذّر التحقق من نطاق هذا الملف؛ تحقّق من الحساب وصلاحية العيادة وسجل المريض ثم أعد فتح الملف.',
              key: Key('pp-visit-unavailable'),
              textAlign: TextAlign.center,
            ),
            TextButton(
              key: const Key('pp-visit-retry'),
              onPressed: isLoading || isLoadingMore || isLoadingContexts
                  ? null : () => unawaited(onMore()),
              child: const Text('إعادة تحميل'),
            ),
          ],
        ),
      );
    }
    if (isLoading && items.isEmpty) {
      return Padding(
        key: const Key('pp-visits-loading'),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              liveRegion: true,
              label: 'جارٍ تحميل الزيارات',
              child: const Text('جارٍ تحميل الزيارات…', textAlign: TextAlign.center),
            ),
            const SizedBox(height: 8),
            AppSkeleton(
              variant: AppSkeletonVariant.patientCard,
              itemCount: fullCount > 0 && fullCount < 3 ? fullCount : 3,
              spacing: 8,
            ),
          ],
        ),
      );
    }
    if (pageError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            const Text(
              'تعذّر تحميل الزيارات؛ بقيت السجلات المحمّلة كما هي.',
              key: Key('pp-visits-page-error'),
              textAlign: TextAlign.center,
            ),
            TextButton(
              key: const Key('pp-visit-retry'),
              onPressed: isLoading || isLoadingMore || isLoadingContexts
                  ? null : () => unawaited(onMore()),
              child: const Text('إعادة تحميل'),
            ),
          ],
        ),
      );
    }
    if (items.isEmpty && fullCount > 0 && !hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            const Text(
              'عدد السجلات لا يطابق الزيارات المتاحة حالياً.',
              key: Key('pp-visits-count-mismatch'),
              textAlign: TextAlign.center,
            ),
            TextButton(
              key: const Key('pp-visit-retry'),
              onPressed: isLoading || isLoadingMore || isLoadingContexts
                  ? null : () => unawaited(onMore()),
              child: const Text('إعادة تحميل'),
            ),
          ],
        ),
      );
    }
    if (hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: TextButton.icon(
            key: const Key('pp-visit-more'),
            onPressed: isLoading || isLoadingMore || isLoadingContexts
                ? null : () => unawaited(onMore()),
            icon: isLoadingMore
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.expand_more_rounded),
            label: Text(
              isLoadingMore ? 'جارٍ التحميل…' : 'تحميل المزيد من الزيارات',
            ),
          ),
        ),
      );
    }
    return const SizedBox(height: 4, key: Key('pp-visits-end'));
  }
}
