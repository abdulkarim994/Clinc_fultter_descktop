import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqlite3/sqlite3.dart' show Database;

import '../../app/providers.dart';
import '../../core/app_version.dart';
import '../../data/cloud/supabase_transport.dart';
import '../../data/db/local_db.dart' show LocalDb;
import '../finance/finance_screen.dart' show financeRevProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../../data/db/worker_db_isolate.dart';
import '../../data/sync/db_sync.dart';
import '../../data/sync/engine.dart';
import '../../data/sync/push.dart' show syncIssues, SyncIssue;
import '../../data/audit/recycle_bin.dart' show hasPendingTrash, pendingRecycleIssues;
import '../auth/account_cleaner.dart';
import '../../data/audit/audit_trail.dart' show recordAudit,retryAudit;
import '../staff/activity_log_screen.dart' show ActivityLogScreen;

enum Integrity { unknown, ok, damaged }

enum ReleaseState { unknown, available, current, ahead, unpublished }

/// Only typed counters and fixed names cross the support boundary.
String supportSummary({
  required NetPhase network,
  required PendingCounts? queue,
  required Integrity integrity,
  required ReleaseState release,
  required int? bytes,
  required int? lastSuccessfulSync,
  required int schema,
  required bool cloud,
  required bool running,
  required bool? archiveValid,
}) => const JsonEncoder.withIndent('  ').convert({
  'format': 1,
  'version': RegExp(r'^[0-9]+(\.[0-9]+){1,3}(\+[0-9]+)?$').hasMatch(appVersion)
      ? appVersion
      : 'unknown',
  'os': Platform.operatingSystem,
  'schema': schema,
  'cloud': cloud,
  'network': network.name,
  'running': running,
  'pending': queue?.dirty,
  'failed': queue?.quarantined,
  'uploads': queue?.uploads,
  'last_sync_ms': lastSuccessfulSync,
  'database_bytes': bytes,
  'integrity': integrity.name,
  'release': release.name,
  'unexpired_archive': archiveValid,
});

Integrity quickCheck(Database handle) {
  final result = handle.select('PRAGMA quick_check(1)');
  return result.length == 1 && result.single.values.first == 'ok'
      ? Integrity.ok
      : Integrity.damaged;
}

int _scalar(Database d, String pragma) =>
    d.select('PRAGMA $pragma').single.values.first as int;

String _date(DateTime? v) {
  if (v == null) return 'غير معروف';
  final d = v.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '\u2066${d.year}/${two(d.month)}/${two(d.day)}  ${two(d.hour)}:${two(d.minute)}\u2069';
}

DateTime? _time(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;

class SystemHealthSection extends ConsumerStatefulWidget {
  const SystemHealthSection({super.key});
  @override
  ConsumerState<SystemHealthSection> createState() => _HealthState();
}

class _HealthState extends ConsumerState<SystemHealthSection> {
  PendingCounts? queue;
  int pendingAudit=0;
  List<SyncIssue> issues=const [];
  int? bytes, last;
  int schema = 0;
  Integrity integrity = Integrity.unknown;
  ReleaseState release = ReleaseState.unknown;
  Map<String, Object?>? remote;
  bool busy = false, loading = false, stale = false;
  String? feedback;
  late final int epoch;
  late final LocalDb db;

  bool get current =>
      mounted &&
      ref.read(accountEpochProvider) == epoch &&
      identical(ref.read(localDbProvider), db);

  @override
  void initState() {
    super.initState();
    epoch = ref.read(accountEpochProvider);
    db = ref.read(localDbProvider);
    _readLocal();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (current) unawaited(_refresh());
    });
  }

  void _readLocal() {
    queue = null;
    issues=const [];
    last = null;
    bytes = null;
    try {
      pendingAudit=retryAudit(db);
      queue = countAccountPending(db);
      issues = [...syncIssues(db), ...pendingRecycleIssues(db)];
      final ts = int.tryParse('${getMetaValue(db, lastSyncKey)}');
      if (ts != null && ts > 0 && ts <= DateTime.now().millisecondsSinceEpoch)
        last = ts;
      schema = _scalar(db.db, 'user_version');
      bytes = _scalar(db.db, 'page_count') * _scalar(db.db, 'page_size');
    } catch (_) {
      /* unavailable fields stay unknown */
    }
  }

  Future<void> _refresh() async {
    if (!current || loading) return;
    setState(_readLocal);
    if (ref.read(cloudConfigProvider) == null) return;
    final t = ref.read(transportProvider);
    if (t is! SupabaseTransport) return;
    setState(() => loading = true);
    try {
      await Future.wait([
        () async {
          try {
            final snapshot = await t.ownerHealth().timeout(
              const Duration(seconds: 10),
            );
            if (current)
              setState(() {
                remote = snapshot;
                stale = false;
              });
          } catch (_) {
            if (current) setState(() => stale = true);
          }
        }(),
        () async {
          var result = ReleaseState.unknown;
          try {
            final update = await t.getAppUpdate().timeout(
              const Duration(seconds: 10),
            );
            final v = update['version'];
            if (update['enabled'] != true) {
              result = ReleaseState.unpublished;
            } else if (v is String && RegExp(r'^\d+(\.\d+)+').hasMatch(v)) {
              final c = compareAppVersions(appVersion, v);
              result = c < 0
                  ? ReleaseState.available
                  : c == 0
                  ? ReleaseState.current
                  : ReleaseState.ahead;
            }
          } catch (_) {}
          if (current) setState(() => release = result);
        }(),
      ]);
    } finally {
      if (current) setState(() => loading = false);
    }
  }

  Future<void> _act(Future<String> Function() fn) async {
    if (busy || !current) return;
    setState(() {
      busy = true;
      feedback = null;
    });
    try {
      final result = await fn();
      if (current) feedback = result;
    } catch (_) {
      if (current)
        feedback = 'تعذّر إكمال العملية. أعد الفحص قبل المحاولة مجددًا.';
    } finally {
      if (current)
        setState(() {
          _readLocal();
          busy = false;
        });
    }
  }

  String get _path =>
      db.db
              .select('PRAGMA database_list')
              .firstWhere((r) => r['name'] == 'main')['file']
          as String;

  Future<String> _verify() async {
    integrity = Integrity.unknown;
    final path = _path;
    final result = path.isEmpty
        ? quickCheck(db.db)
        : await runWithWorkerDb(
            path,
            ref.read(dbEncryptionKeyProvider),
            quickCheck,
          );
    if (current) integrity = result;
    return result == Integrity.ok
        ? 'اكتمل فحص قاعدة البيانات'
        : 'ظهرت مشكلة في قاعدة البيانات. تواصل مع الدعم قبل إجراء تغييرات.';
  }

  Future<String> _repair() async {
    if (integrity != Integrity.ok) return 'افحص سلامة قاعدة البيانات أولًا';
    if (_path.isNotEmpty) {
      await rebuildPatientActivityInWorker(
        _path,
        ref.read(dbEncryptionKeyProvider),
      );
    }
    if (!current) return '';
    recordAudit(db, action: 'health.repair');
    LocalDb.onTableMutated(db, 'settings');
    if (ref.exists(xrayStoreProvider))
      ref.read(xrayStoreProvider).clearThumbCache();
    ref.read(patientsRevProvider.notifier).state++;
    ref.read(financeRevProvider.notifier).state++;
    return 'تم تحديث الفهارس وذاكرة العرض. بقيت التعديلات المعلّقة محفوظة.';
  }

  Future<String> _retry() async {
    final e = ref.read(syncEngineProvider);
    recordAudit(db, action: 'health.retry');
    final r = await e.retryFailedAndSync();
    if (!current) return '';
    if (r.ok) await ref.read(xrayUploadQueueProvider)?.drainNow();
    if (!current) return '';
    if (r.ok && hasPendingTrash(db)) {
      // Join the engine's background flight so the visible result reflects
      // the server receipt, without starting a second upload.
      await ref.read(recycleCloudProvider)?.sync();
      if (!current) return '';
    }
    final q = countAccountPending(db);
    if (!r.ok)
      return r.status == 'offline'
          ? 'لا يوجد اتصال بالخادم'
          : 'لم تكتمل المزامنة. بقيت العمليات محفوظة.';
    return q.dirty + q.quarantined + q.uploads == 0
        ? 'اكتملت المزامنة'
        : 'توجد عمليات لم تُرسل بعد. راجع العدادات.';
  }

  String _sessionLabel(Map s) {
    final platform = const ['Windows', 'Android', 'iOS'].contains(s['platform'])
        ? '${s['platform']}' : 'جلسة أخرى';
    final token = s['target'];
    return token is String && token.length == 64
        ? '$platform · ${token.substring(0, 6)}' : platform;
  }

  Future<String> _revoke([String? target, String? label]) async {
    final single = target != null;
    final title = single ? 'إنهاء هذه الجلسة' : 'إنهاء الجلسات الأخرى';
    final transport = ref.read(transportProvider);
    if (transport is! SupabaseTransport) return 'تعذّر التحقق من الجلسة';
    final agree = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$title؟'),
        content: Text(single
          ? '$label\nسيحتاج هذا الجهاز وحده إلى تسجيل الدخول عند اتصاله. ستبقى تعديلات الجهاز المحلية محفوظة.'
          : 'سيحتاج حسابك إلى تسجيل الدخول مجددًا على الأجهزة الأخرى عند اتصالها. تبقى هذه الجلسة مفتوحة ولا تُمسح التعديلات المحلية.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(title),
          ),
        ],
      ),
    );
    if (!current ||
        agree != true ||
        !identical(transport, ref.read(transportProvider)))
      return '';
    if (single) {
      final removed = await transport.signOutSession(target);
      if (!removed) {
        if (current) await _refresh();
        return 'انتهت الجلسة مسبقًا أو لم تعد متاحة';
      }
    } else {
      await transport.signOutOtherSessions();
    }
    if (current) {
      recordAudit(db, action: single ? 'health.session.end' : 'health.sessions');
      await _refresh();
    }
    return single ? 'تم إنهاء الجلسة المحددة' : 'تم إرسال طلب إنهاء الجلسات الأخرى';
  }

  bool? get valid {
    final backup = remote?['server_backup'];
    final now = _time(remote?['now']);
    if (backup is! Map || now == null || stale) return null;
    final until = _time(backup['expires']);
    return until?.isAfter(now);
  }

  Future<String> _export() async {
    _readLocal();
    final body = supportSummary(
      network: ref.read(netPhaseProvider),
      queue: queue,
      integrity: integrity,
      release: release,
      bytes: bytes,
      lastSuccessfulSync: last,
      schema: schema,
      cloud: ref.read(cloudConfigProvider) != null,
      running: ref.read(syncActivityProvider).active,
      archiveValid: valid,
    );
    if (Platform.isAndroid || Platform.isIOS) {
      await Clipboard.setData(ClipboardData(text: body));
      return 'نُسخ التقرير التشخيصي دون بيانات شخصية';
    }
    final location = await getSaveLocation(
      suggestedName: 'system-health.json',
      acceptedTypeGroups: [
        const XTypeGroup(label: 'JSON', extensions: ['json']),
      ],
    );
    if (location == null || !current) return '';
    final path = location.path;
    if (!path.toLowerCase().endsWith('.json'))
      return 'احفظ التقرير بامتداد JSON';
    await File(path).writeAsString(body, flush: true);
    return 'تم حفظ التقرير التشخيصي';
  }

  @override
  Widget build(BuildContext context) {
    final net = ref.watch(netPhaseProvider);
    final cloud = ref.watch(cloudConfigProvider) != null;
    final active = ref.watch(syncActivityProvider.select((s) => s.active));
    ref.listen(syncActivityProvider.select((s) => s.active), (before, after) {
      if (current && before != after) setState(_readLocal);
    });
    final restricted =
        ref.watch(subscriptionReadOnlyProvider) ||
        ref.watch(initialDataPendingProvider);
    final b = remote?['server_backup'];
    final sessions = remote?['sessions'];
    final textTheme = Theme.of(context).textTheme;
    Widget row(String title, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(title)),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
    Widget card(IconData icon, String title, List<Widget> children) => Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const Divider(height: 24),
            ...children,
          ],
        ),
      ),
    );
    Widget action(
      String key,
      String title,
      Future<String> Function() fn, {
      bool enabled = true,
    }) => OutlinedButton(
      key: ValueKey('health-$key'),
      onPressed: busy || !enabled ? null : () => _act(fn),
      child: Text(title, textAlign: TextAlign.center),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (loading || busy) const LinearProgressIndicator(),
        if (feedback?.isNotEmpty == true)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Text(feedback!),
            ),
          ),
        card(Icons.sync, 'الاتصال والمزامنة', [
          row(
            'الخادم',
            !cloud
                ? 'وضع محلي'
                : switch (net) {
                    NetPhase.checking => 'جارٍ التحقق',
                    NetPhase.online => 'متصل',
                    NetPhase.offline => 'غير متصل',
                  },
          ),
          if (cloud) ...[
            row(
              'المزامنة',
              active
                  ? 'جارية'
                  : queue == null
                  ? 'غير معروفة'
                  : (queue!.dirty + queue!.quarantined + queue!.uploads) > 0
                  ? 'غير مكتملة'
                  : last == null
                  ? 'بانتظار أول مزامنة'
                  : 'اكتملت آخر دورة',
            ),
            row('بانتظار الإرسال', '${queue?.dirty ?? '—'}'),
            row('عمليات متعثرة', '${queue?.quarantined ?? '—'}'),
            for(final issue in issues) ListTile(
              contentPadding:EdgeInsets.zero,leading:const Icon(Icons.schedule_send_outlined),
              title:Text(issue.title),subtitle:Text('${issue.reason}\nآخر محاولة · ${issue.last==null?"غير مسجلة":_date(DateTime.fromMillisecondsSinceEpoch(issue.last!))}')),
            row('ملفات بانتظار الرفع', '${queue?.uploads ?? '—'}'),
            row(
              'آخر مزامنة مكتملة',
              _date(
                last == null
                    ? null
                    : DateTime.fromMillisecondsSinceEpoch(last!),
              ),
            ),
            action(
              'retry',
              'إعادة إرسال العمليات المتعثرة',
              _retry,
              enabled: !active && !restricted && net == NetPhase.online,
            ),
          ],
          OutlinedButton.icon(
            key: const Key('health-refresh'),
            onPressed: loading || busy ? null : _refresh,
            icon: const Icon(Icons.refresh),
            label: const Text('تحديث الحالة'),
          ),
        ]),
        card(Icons.storage, 'التخزين والنسخ الاحتياطي', [
          row(
            'حجم قاعدة الجهاز',
            bytes == null
                ? 'غير معروف'
                : '${(bytes! / 1048576).toStringAsFixed(2)} م.ب',
          ),
          row('فحص سلامة البيانات', switch (integrity) {
            Integrity.unknown => 'لم يكتمل الفحص',
            Integrity.ok => 'سليمة',
            Integrity.damaged => 'تحتاج مراجعة',
          }),
          if (cloud) ...[
            if (stale)
              const Text('تعذّر التحديث. قد تكون المعلومات المعروضة قديمة.'),
            row('آخر نسخة للخادم', _date(b is Map ? _time(b['at']) : null)),
            if (b is Map) ...[
              if (valid == false) const Text('انتهت صلاحية هذه النسخة'),
              row('فحص استعادتها', _date(_time(b['checked']))),
              if (b['format'] == 1) const Text('نسخة قديمة بتغطية جزئية'),
              if (b['includes_images'] != true)
                const Text('لا تشمل ملفات الأشعة'),
            ],
          ],
          action('check', 'فحص سلامة البيانات', _verify),
          action(
            'repair',
            'إصلاح فهرس المرضى وذاكرة العرض',
            _repair,
            enabled: !restricted && !active && integrity == Integrity.ok,
          ),
        ]),
        if (cloud && sessions is List)
          card(Icons.devices, 'جلسات هذا الحساب', [
            for (final s in sessions.whereType<Map>()) ...[
              row(s['current'] == true ? 'هذه الجلسة' : _sessionLabel(s),
                  _date(_time(s['seen']))),
              if (s['current'] == false && s['target'] is String)
                action(
                  'session-${s['target']}',
                  'إنهاء هذه الجلسة',
                  () => _revoke(s['target'] as String,
                      '${_sessionLabel(s)} · ${_date(_time(s['seen']))}'),
                  enabled: !loading && !stale && net == NetPhase.online,
                ),
            ],
            if (sessions.length > 1)
              action(
                'sessions',
                'إنهاء الجلسات الأخرى',
                _revoke,
                enabled: !loading && !stale && net == NetPhase.online,
              ),
          ]),
        card(Icons.analytics_outlined, 'سجل النشاط والتشخيص', [
          if(pendingAudit>0) row('أحداث لم تُكتب على القرص، حرّر مساحة واضغط تحديث', '$pendingAudit'),
          OutlinedButton.icon(
            key: const Key('health-activity'),
            onPressed: busy ? null : () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ActivityLogScreen()),
            ),
            icon: const Icon(Icons.history),
            label: const Text('سجل النشاط على هذا الجهاز'),
          ),
          action(
            'report',
            Platform.isAndroid || Platform.isIOS
                ? 'نسخ تقرير التشخيص'
                : 'حفظ تقرير التشخيص',
            _export,
          ),
          const Text(
            'يقتصر التقرير على الحالة والأعداد والإصدار. لا يشمل بيانات المرضى أو الحساب.',
          ),
        ]),
      ],
    );
  }
}
