/// نظام الدور (الحجوزات) — نقل بنيوي لـ QueueClinicSelect + QueueBoard فوق
/// QueueRepository المنقول:
///   • اختيار اليوم (مع الحجز المسبق وأيامه القادمة) ثم العيادة مع عدّاد
///     المنتظرين
///   • لوحة الدور: إحصاءات حية، فترتا صباح/مساء + أرشيف اليوم، إضافة سريعة
///     تبقى مفتوحة للمريض التالي، «تم الدخول» يؤرشف برقم أرشيف، تخطٍّ وإلغاء
///   • كل كتابة عبر upsertLocal/delete ⇒ مختومة dirty وجاهزة للمزامنة فوراً.
///
/// م56 — إكمال التطابق مع الأصل (Vue): إعادة ترقيم متقاربة عبر الأجهزة
/// (queue_order)، تخطٍّ للنهاية، إغلاق الفجوات بعد الإلغاء/الدخول، سحب
/// وإفلات لإعادة الترتيب، نافذة تعديل كاملة، ملاحظات إدخالاً وعرضاً، اتصال
/// ورسالة جاهزة بمعاينة وSMS، تأكيد إلغاء، إشعارات، تنسيق 12 ساعة، وتنظيف
/// يومي، وزر رجوع فيزيائي، ومصالحة الترقيم بعد كل دورة مزامنة دمجت صفوفاً.
library;

import '../appointments/booking_identity.dart';
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../../core/theme/phone_glass_theme.dart';
import '../../core/display_prefs.dart'
    show applyDisplayPrefs, formatClockHm, k24Hour;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../app/providers.dart';
import '../notifications/owner_booking_alerts.dart';
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart';
import 'package:url_launcher/url_launcher.dart';

import 'queue_add_sheet.dart' show showQueueAddSheet;
import 'queue_order.dart';
import 'queue_routes.dart' show kQueueBoardRouteName;
import '../../core/widgets/shiny_fab.dart' show ShinyFab;
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../appointments/appointments_tab.dart' show followUpDraftProvider;
import '../appointments/booking_scope.dart' show clinicBookingScopeProvider;
import '../appointments/appt_lifecycle.dart' show isBreakRow, isTerminalStatus;
import '../staff/staff_gate.dart' show gateStaff, staffAllowed;
import '../settings/settings_screen.dart' show kDefaultQueueWaTemplate;
// م212 — نصُّ تنبيه العيادة المحميّة (المفردةُ الواحدة من م210).
import '../settings/clinic_write_guard.dart' show kReadOnlyClinicTitle;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../desktop/widgets/context_menu.dart' show CtxItem, ContextMenuRegion;
import '../../core/theme/app_theme.dart' show BrandColors;

/// تنسيق ساعة الدور حسب إعداد الوقت المركزي (12/24) كما بقية المواعيد.
/// الاسم القديم باقٍ توافقاً مع المستدعين والرسالة الجاهزة.
String fmtQueueTime12(Object? t) {
  final value = '${t ?? ''}'.trim();
  return value.isEmpty ? '—' : formatClockHm(value);
}

/// "HH:MM" + دقائق -> "HH:MM" (مثبتة داخل اليوم) — addMinutes حرفياً.
int? _minutesOfQueueTime(Object? value) {
  final parts = '${value ?? ''}'.split(':');
  if (parts.length != 2) return null;
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
    return null;
  }
  return h * 60 + m;
}

String queueWeekdayName(String ymd) {
  final parsed = DateTime.tryParse(ymd);
  if (parsed == null) return '';
  const names = [
    'الاثنين',
    'الثلاثاء',
    'الأربعاء',
    'الخميس',
    'الجمعة',
    'السبت',
    'الأحد',
  ];
  return names[parsed.weekday - 1];
}

String queuePeriodForTime(String time, {String eveningStart = '16:00'}) {
  final minutes = _minutesOfQueueTime(time);
  final boundary = _minutesOfQueueTime(eveningStart) ?? 16 * 60;
  if (minutes == null) return 'morning';
  return minutes >= boundary ? 'evening' : 'morning';
}

class _PeriodChangeDialogResult {
  const _PeriodChangeDialogResult(this.confirmed, this.skipToday);
  final bool confirmed;
  final bool skipToday;
}

String addMinutesHHMM(String? hhmm, int minutes) {
  final parts = '${(hhmm ?? '').isEmpty ? '09:00' : hhmm}'.split(':');
  final h = int.tryParse(parts[0]) ?? 9;
  final m = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
  var total = h * 60 + m + minutes;
  total = total.clamp(0, 23 * 60 + 59);
  return '${(total ~/ 60).toString().padLeft(2, '0')}:'
      '${(total % 60).toString().padLeft(2, '0')}';
}

/// تعبئة قالب رسالة الدور — buildMsg حرفياً.
String buildQueueMsg(Map<String, Object?> cfg, QRow r, String clinic) {
  final tpl = '${jsOr(cfg['queueWaTemplate'], kDefaultQueueWaTemplate)}';
  return tpl
      .replaceAll('{name}', '${r['patient_name'] ?? ''}')
      .replaceAll('{center}', '${jsOr(cfg['centerName'], 'المركز')}')
      .replaceAll('{clinic}', clinic)
      // م56 — الوقت في الرسالة بنظام 12 ساعة كالأصل (كان 24س خاماً).
      .replaceAll('{time}', fmtQueueTime12(r['est_time']));
}

// ═══════════════ الحالة والمتحكم ═══════════════

class QueueView {
  const QueueView({this.clinic, required this.date, this.period = 'morning'});

  final String? clinic; // null ⇒ شاشة اختيار العيادة
  final String date;
  final String period; // morning | evening | archive

  QueueView copyWith({String? clinic, String? date, String? period}) =>
      QueueView(
        clinic: clinic ?? this.clinic,
        date: date ?? this.date,
        period: period ?? this.period,
      );

  QueueView backToSelect() => QueueView(clinic: null, date: date);
}

/// نبضة إعادة قراءة لبيانات الدور بعد كل كتابة (لا تمس حالة العرض).
final queueRevProvider = StateProvider<int>((ref) => 0);

/// م177 — مسودة إضافة حجزٍ بالدور (من بطاقة المريض/المتابعة): تُستهلك
/// مرةً عند فتح اللوحة فتنبثق ورقة الإضافة معبأةً بها.
final queueAddDraftProvider = StateProvider<Map<String, Object?>?>(
  (ref) => null,
);

/// رقم صفّ الدور الذي ينبغي إبرازه بعد الانتقال من ملف المريض.
final queueGoFocusIdProvider = StateProvider<String?>((ref) => null);

class QueueController extends Notifier<QueueView> {
  @override
  QueueView build() => QueueView(date: getCurrentDate());

  void _bump() => ref.read(queueRevProvider.notifier).state++;

  void openClinic(String clinic) =>
      state = state.copyWith(clinic: clinic, period: 'morning');

  void back() => state = state.backToSelect();

  void setDate(String d) => state = state.copyWith(date: d);

  void setPeriod(String p) => state = state.copyWith(period: p);

  void shiftDay(int delta) {
    final d = DateTime.parse(state.date).add(Duration(days: delta));
    setDate(
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}',
    );
  }

  num get _slotMin {
    final v = jsNumOr0(ref.read(appConfigProvider)['queueSlotMin']);
    return v > 0 ? v : 15;
  }

  String _startOf(String p) {
    final cfg = ref.read(appConfigProvider);
    return p == 'evening'
        ? '${jsOr(cfg['queueEveningStart'], '16:00')}'
        : '${jsOr(cfg['queueMorningStart'], '09:00')}';
  }

  int _durationOf(QRow row) {
    final value = jsNumOr0(row['durationMin']).toInt();
    return value > 0 ? value : _slotMin.toInt();
  }

  /// الوقت المتوقع التالي بعد مدد الحجوزات القائمة؛ يمكن تعديله في نموذج
  /// الإضافة، وعندها يحفظ كوقت يدوي حتى لا تعيده المصالحة تلقائياً.
  String nextEstimatedTime() {
    final period = state.period == 'archive' ? 'morning' : state.period;
    var cursor = _minutesOfQueueTime(_startOf(period)) ?? 9 * 60;
    for (final row in sortWaiting(
      _rows().where((r) => r['period'] == period && r['state'] == 'waiting'),
    )) {
      final manualTime = jsNumOr0(row['est_manual']) == 1
          ? _minutesOfQueueTime(row['est_time'])
          : null;
      final start = manualTime ?? cursor;
      final end = start + _durationOf(row);
      if (end > cursor) cursor = end;
    }
    return addMinutesHHMM('00:00', cursor);
  }

  /// إعادة حساب الأوقات المتوقعة لقائمة انتظار فترة (يتخطى اليدوي) —
  /// recomputeEst حرفياً.
  void _recomputeEst(String p) {
    final waiting = sortWaiting(
      _rows().where((r) => r['period'] == p && r['state'] == 'waiting'),
    );
    final repos = ref.read(reposProvider);
    var cursor = _minutesOfQueueTime(_startOf(p)) ?? 9 * 60;
    for (final r in waiting) {
      final manualTime = jsNumOr0(r['est_manual']) == 1
          ? _minutesOfQueueTime(r['est_time'])
          : null;
      final start = manualTime ?? cursor;
      final end = start + _durationOf(r);
      if (manualTime == null) {
        final t = addMinutesHHMM('00:00', start);
        if (r['est_time'] != t) {
          repos.queue.upsertLocal({...r, 'est_time': t}, base: r);
        }
      }
      if (end > cursor) cursor = end;
    }
  }

  /// م56 — إعادة ترقيم فترة 1..N بترتيب متقارب (seq، ثم id) ثم حساب
  /// الأوقات — renumber حرفياً. idempotent: يكتب الصف المتغيّر فقط، فلا
  /// تُبعث كتابةٌ عبثية ولا يتأرجح جهازان على ترتيب واحد.
  void _renumber(String p) {
    final repos = ref.read(reposProvider);
    final plan = planWaitingSeq(
      _rows().where((r) => r['period'] == p && r['state'] == 'waiting'),
    );
    final byId = {for (final r in _rows()) '${r['id']}': r};
    for (final e in plan) {
      final r = byId[e.id];
      if (r != null && jsNumOr0(r['seq']).toInt() != e.seq) {
        repos.queue.upsertLocal({...r, 'seq': e.seq}, base: r);
      }
    }
    _recomputeEst(p);
  }

  /// م56 — إعادة ترقيم الأرشيف 1..M بترتيب الوصول المتقارب — renumberArchive.
  void _renumberArchive() {
    final repos = ref.read(reposProvider);
    final plan = planArchiveSeq(_rows().where((r) => r['state'] == 'done'));
    final byId = {for (final r in _rows()) '${r['id']}': r};
    for (final e in plan) {
      final r = byId[e.id];
      if (r != null && jsNumOr0(r['archive_seq']).toInt() != e.archiveSeq) {
        repos.queue.upsertLocal({...r, 'archive_seq': e.archiveSeq}, base: r);
      }
    }
  }

  /// م56 — مصالحة كل الفترات والأرشيف: تُستدعى بعد دورة مزامنة دمجت صفوفاً
  /// (من مستمع الإسقاط) فتتقارب الأجهزة على نفس الترقيم. idempotent.
  void reconcileNumbers() {
    if (state.clinic == null) return;
    _renumber('morning');
    _renumber('evening');
    _renumberArchive();
    _bump();
  }

  /// م56 — التنظيف اليومي: حذف صفوف الأيام الأقدم من اليوم (توأم
  /// purgeOldDays) — شواهد القبور تصل السحابة عبر المزامنة العادية.
  void purgeOldDays() {
    try {
      ref.read(reposProvider).queue.purgeOlderThan(getCurrentDate());
      _bump();
    } catch (_) {
      /* أفضل جهد */
    }
  }

  List<QRow> _rows() {
    final c = state.clinic;
    if (c == null) return const [];
    return ref.read(reposProvider).queue.getByClinicDate(c, state.date);
  }

  /// إضافة سريعة — تعيين seq التالي داخل (عيادة، يوم، فترة).
  /// م56 — يعيد الصف المضاف (أو null) ليتمكن استدعاء الواجهة من الإشعار.
  QRow? quickAdd({
    String patientId = "",
    required String name,
    String phone = '',
    String status = 'new',
    String notes = '',
    String? estimatedTime,
    int? durationMin,
  }) {
    if (name.trim().isEmpty || state.clinic == null) return null;
    final period = state.period == 'archive' ? 'morning' : state.period;
    final waiting = _rows().where(
      (r) => r['period'] == period && r['state'] == 'waiting',
    );
    final nextSeq =
        waiting.fold<int>(
          0,
          (m, r) =>
              jsNumOr0(r['seq']).toInt() > m ? jsNumOr0(r['seq']).toInt() : m,
        ) +
        1;
    final autoTime = nextEstimatedTime();
    final chosenTime = _minutesOfQueueTime(estimatedTime) == null
        ? autoTime
        : estimatedTime!;
    final chosenDuration = (durationMin ?? _slotMin.toInt()).clamp(1, 360);
    final row = <String, Object?>{
      'id': genId(),
      'clinic': state.clinic,
      'clinic_id': state.clinic,
      'date': state.date,
      'period': period,
      'seq': nextSeq,
      ...bookingLink(patientId),
      'patient_name': name.trim(),
      'phone': phone.trim(),
      'status': status,
      'notes': notes.trim(),
      'est_time': chosenTime,
      'durationMin': chosenDuration,
      'est_manual': estimatedTime == null ? 0 : 1,
      'state': 'waiting',
      // م56 — ختم created_at عند الإضافة (كان غائباً؛ الأصل يختمه).
      'created_at': jsIsoNow(),
    };
    ref.read(reposProvider).queue.upsertLocal(row);
    _bump();
    return row;
  }

  /// م56 — تعديل مريض: يكتب الحقول الممرّرة فقط (لقطة أساس) مع أتمتة علم
  /// est_manual عند تحرير الوقت يدوياً — updatePatient حرفياً.
  void updatePatient(QRow r, Map<String, Object?> fields) {
    var f = {...fields};
    if (f.containsKey('est_time') && f['est_time'] != r['est_time']) {
      f = {...f, 'est_manual': 1};
    }
    final requestedPeriod = '${f.remove('period') ?? r['period']}';
    final previousPeriod = '${r['period'] ?? 'morning'}';
    if (requestedPeriod != previousPeriod && r['state'] == 'waiting') {
      final waiting = _rows().where(
        (x) =>
            x['period'] == requestedPeriod &&
            x['state'] == 'waiting' &&
            x['id'] != r['id'],
      );
      final nextSeq =
          waiting.fold<int>(
            0,
            (max, x) => jsNumOr0(x['seq']).toInt() > max
                ? jsNumOr0(x['seq']).toInt()
                : max,
          ) +
          1;
      f = {...f, 'period': requestedPeriod, 'seq': nextSeq};
      ref.read(reposProvider).queue.upsertLocal({...r, ...f}, base: r);
      _renumber(previousPeriod);
      _renumber(requestedPeriod);
    } else {
      ref.read(reposProvider).queue.upsertLocal({...r, ...f}, base: r);
    }
    _bump();
  }

  String _periodWarningSkipKey(String clinic) =>
      'queue_period_warning_skip_${Uri.encodeComponent(clinic)}_${state.date}';

  bool periodWarningSkippedToday(String clinic) {
    final key = _periodWarningSkipKey(clinic);
    return ref.read(localDbProvider).queryFirst(
          'SELECT value FROM metadata WHERE key = ?',
          [key],
        )?['value'] ==
        '1';
  }

  void skipPeriodWarningToday(String clinic) {
    final key = _periodWarningSkipKey(clinic);
    ref.read(localDbProvider).execute(
      'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
      "VALUES (?, '1', datetime('now'))",
      [key],
    );
  }

  /// م56 — تطبيق ترتيب صريح من السحب والإفلات على فترة — applyOrder.
  void applyOrder(String p, List<String> idOrder) {
    final repos = ref.read(reposProvider);
    final byId = {for (final r in _rows()) '${r['id']}': r};
    for (final (i, id) in idOrder.indexed) {
      final r = byId[id];
      if (r != null && jsNumOr0(r['seq']).toInt() != i + 1) {
        repos.queue.upsertLocal({...r, 'seq': i + 1}, base: r);
      }
    }
    _recomputeEst(p);
    _bump();
  }

  /// وسم «لم يحضر» ثم أرشفة الحجز مع تمييز مستقل عن الحضور.
  void markNoShow(QRow r) {
    if (r['state'] != 'waiting') return;
    final rows = _rows();
    final maxArchive = rows
        .where((x) => x['state'] == 'done')
        .fold<int>(
          0,
          (m, x) => jsNumOr0(x['archive_seq']).toInt() > m
              ? jsNumOr0(x['archive_seq']).toInt()
              : m,
        );
    ref.read(reposProvider).queue.upsertLocal({
      ...r,
      'state': 'done',
      'archive_seq': maxArchive + 1,
      'archiveOutcome': 'no_show',
      'entered_at': jsIsoNow(),
    }, base: r);
    _renumber('${r['period']}');
    _bump();
  }

  void restoreFromArchive(QRow r) {
    if (r['state'] != 'done') return;
    final period = '${r['period']}' == 'evening' ? 'evening' : 'morning';
    final waiting = _rows().where(
      (x) => x['period'] == period && x['state'] == 'waiting',
    );
    final nextSeq =
        waiting.fold<int>(
          0,
          (m, x) =>
              jsNumOr0(x['seq']).toInt() > m ? jsNumOr0(x['seq']).toInt() : m,
        ) +
        1;
    ref.read(reposProvider).queue.upsertLocal({
      ...r,
      'state': 'waiting',
      'period': period,
      'seq': nextSeq,
      'archive_seq': null,
      'archiveOutcome': null,
      'entered_at': null,
      'est_manual': 0,
    }, base: r);
    _renumberArchive();
    _renumber(period);
    _bump();
  }

  void deleteArchived(QRow r) {
    if (r['state'] != 'done') return;
    final bookingId = '${r['id']}';
    ref.read(reposProvider).queue.delete(bookingId);
    clearOwnerBookingCreatedFromRef(
      ref,
      entity: 'queue_patients',
      bookingId: bookingId,
    );
    _renumberArchive();
    _bump();
  }

  /// «تم الدخول» — أرشفة برقم أرشيف اليوم التالي ثم إغلاق فجوة الانتظار.
  void finish(QRow r) {
    final rows = _rows();
    final maxArchive = rows
        .where((x) => x['state'] == 'done')
        .fold<int>(
          0,
          (m, x) => jsNumOr0(x['archive_seq']).toInt() > m
              ? jsNumOr0(x['archive_seq']).toInt()
              : m,
        );
    ref.read(reposProvider).queue.upsertLocal({
      ...r,
      'state': 'done',
      'archive_seq': maxArchive + 1,
      'archiveOutcome': 'attended',
      'entered_at': jsIsoNow(),
    }, base: r);
    // م56 — إعادة ترقيم كاملة تُغلق الفجوة (كان يعيد الأوقات فقط فتبقى
    // الأرقام مفجوّة: 1،3،4 بعد دخول رقم 2).
    _renumber('${r['period']}');
    _bump();
  }

  /// تخطٍّ — إرسال المريض لنهاية فترته ثم إعادة الترقيم — skip حرفياً.
  /// م56 — كان يبدّل مع التالي (خطوة واحدة) بينما الأصل يرسله للنهاية.
  void skip(QRow r) {
    if (r['state'] != 'waiting') return;
    final maxSeq = _rows()
        .where((x) => x['period'] == r['period'] && x['state'] == 'waiting')
        .fold<int>(
          0,
          (m, x) =>
              jsNumOr0(x['seq']).toInt() > m ? jsNumOr0(x['seq']).toInt() : m,
        );
    ref.read(reposProvider).queue.upsertLocal({
      ...r,
      'seq': maxSeq + 1,
    }, base: r);
    _renumber('${r['period']}');
    _bump();
  }

  void cancel(QRow r) {
    final bookingId = r['id'] as String;
    ref.read(reposProvider).queue.delete(bookingId);
    clearOwnerBookingCreatedFromRef(
      ref,
      entity: 'queue_patients',
      bookingId: bookingId,
    );
    // م56 — إعادة ترقيم كاملة تُغلق الفجوة (توأم cancel: renumber(p)).
    _renumber('${r['period']}');
    _bump();
  }
}

final queueViewProvider = NotifierProvider<QueueController, QueueView>(
  QueueController.new,
);

/// صفوف اليوم الحالي للعيادة المفتوحة.
/// اسم بديل لأن Row اسم ويدجت في Flutter أيضاً.
typedef QRow = Map<String, Object?>;

final queueRowsProvider = Provider<List<QRow>>((ref) {
  ref.watch(queueRevProvider);
  final view = ref.watch(queueViewProvider);
  final scope = ref.watch(clinicBookingScopeProvider);
  if (view.clinic == null ||
      (scope != null && !scope.contains(view.clinic))) {
    return const [];
  }
  return ref
      .watch(reposProvider)
      .queue
      .getByClinicDate(view.clinic!, view.date);
});

/// أيام قادمة محجوزة مسبقاً.
final upcomingDatesProvider = Provider<List<String>>((ref) {
  ref.watch(queueRevProvider);
  ref.watch(queueViewProvider);
  return ref.watch(reposProvider).queue.getUpcomingDates(
    getCurrentDate(), clinics: ref.watch(clinicBookingScopeProvider),
  );
});

// ═══════════════ الشاشة ═══════════════

class QueueScreen extends ConsumerStatefulWidget {
  const QueueScreen({super.key});

  @override
  ConsumerState<QueueScreen> createState() => _QueueScreenState();
}

class _QueueScreenState extends ConsumerState<QueueScreen> {
  /// م177 — حارس ضد دفع اللوحة مرتين من هذه الشاشة.
  bool _boardOpen = false;

  @override
  void initState() {
    super.initState();
    // م164 — مسودة المتابعة حين يكون نوع الحجز «بالدور» (الإعداد هو
    // المصدر الوحيد للسلوك): تفتح عيادةَ سجلها مباشرةً — والاسم والهاتف
    // م177: تستهلكهما ورقة الإضافة المنبثقة داخل اللوحة.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final draft = ref.read(followUpDraftProvider);
      if (draft != null) {
        ref.read(followUpDraftProvider.notifier).state = null;
        final clinic = '${draft['clinic'] ?? ''}';
        final clinics = ref.read(clinicsProvider);
        ref.read(queueAddDraftProvider.notifier).state = {
          'name': draft['name'],
          'phone': draft['phone'],
          'notes': jsTruthy(draft['service'])
              ? 'متابعة — ${draft['service']}'
              : '',
        };
        if (clinic.isNotEmpty && clinics.contains(clinic)) {
          ref.read(queueViewProvider.notifier).openClinic(clinic);
        }
      }
      // م177 — عيادة مفتوحة (متابعة/بطاقة مريض/عودة للتبويب) ⇒ اللوحة
      // شاشةً كاملة فوق الصدفة.
      _maybeOpenBoard();
    });
  }

  /// م177 — دفع لوحة الدور شاشةً كاملة (مرة واحدة، وفقط حين تكون هذه
  /// الشاشة ظاهرةً — لا دفع مزدوجاً حين تفتح بطاقة المريض لوحتها فوقها).
  void _maybeOpenBoard() {
    if (!mounted || _boardOpen) return;
    // م177 — الكمبيوتر: DesktopQueueScreen يبدّل للوحة المضمنة بنفسه.
    if (isDesktopUi(context)) return;
    if (ref.read(queueViewProvider).clinic == null) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    _boardOpen = true;
    Navigator.of(context)
        .push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: kQueueBoardRouteName),
            builder: (_) => const QueueBoardScreen(),
          ),
        )
        .whenComplete(() => _boardOpen = false);
  }

  @override
  Widget build(BuildContext context) {
    final scope = ref.watch(clinicBookingScopeProvider);
    final view = ref.watch(queueViewProvider);
    // A one-clinic membership needs no settings sync or clinic chooser.
    if (scope?.length == 1 && view.clinic != scope!.single) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final latest = ref.read(clinicBookingScopeProvider);
        if (latest?.length != 1) return;
        ref.read(queueViewProvider.notifier).openClinic(latest!.single);
        _maybeOpenBoard();
      });
    }
    // فتح عيادةٍ من أي مسار ⇒ دفع اللوحة (شاشة الاختيار تبقى تحتها).
    ref.listen(queueViewProvider, (prev, next) {
      if ((prev?.clinic == null) && next.clinic != null) {
        _maybeOpenBoard();
      }
    });
    return const _ClinicSelect();
  }
}

// ── اختيار اليوم والعيادة ──
class _ClinicSelect extends ConsumerWidget {
  const _ClinicSelect();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(queueViewProvider);
    ref.watch(queueRevProvider); // لعدّادات الانتظار
    final clinics = ref.watch(clinicsProvider);
    // م212 — المحميّةُ تبقى في القائمة (قرار المالك: «يرى ولا يضيف»)
    // لكنها تُوسَم صراحةً فلا يفتحها المستخدمُ متوقعاً حجزاً.
    final roSet = ref.watch(readonlyClinicsProvider);
    final upcoming = ref.watch(upcomingDatesProvider);
    final repos = ref.watch(reposProvider);
    final today = getCurrentDate();
    final isFuture = view.date.compareTo(today) > 0;

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 90),
      children: [
        Text(
          'الحجوزات — نظام الدور',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 17,
            color: BrandColors.goldText,
          ),
        ),
        const SizedBox(height: 10),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'اختر اليوم',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: DateTime.parse(view.date),
                            firstDate: DateTime.now().subtract(
                              const Duration(days: 30),
                            ),
                            lastDate: DateTime.now().add(
                              const Duration(days: 90),
                            ),
                          );
                          if (picked != null) {
                            ref
                                .read(queueViewProvider.notifier)
                                .setDate(
                                  '${picked.year.toString().padLeft(4, '0')}-'
                                  '${picked.month.toString().padLeft(2, '0')}-'
                                  '${picked.day.toString().padLeft(2, '0')}',
                                );
                          }
                        },
                        icon: const Icon(
                          Icons.calendar_month_rounded,
                          size: 17,
                        ),
                        label: Text(
                          '${view.date} · ${queueWeekdayName(view.date)}',
                          key: const Key('queue-select-date-label'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () =>
                          ref.read(queueViewProvider.notifier).setDate(today),
                      style: FilledButton.styleFrom(
                        backgroundColor: GlassColors.of(context).brand600,
                      ),
                      child: const Text('اليوم'),
                    ),
                  ],
                ),
                if (isFuture)
                  Container(
                    key: const Key('queue-prebook-hint'),
                    margin: const EdgeInsets.only(top: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: GlassColors.of(
                        context,
                      ).brand600.withValues(alpha: .06),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: GlassColors.of(
                          context,
                        ).brand600.withValues(alpha: .18),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.event_available_rounded,
                          size: 16,
                          color: GlassColors.of(context).brandIcon,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            'حجز مسبق ليوم ${queueWeekdayName(view.date)} · ${view.date} — اختر العيادة لفتح قائمة انتظار مستقلة لهذا اليوم.',
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.45,
                              color: GlassColors.active(context)
                                  ? GlassColors.of(context).brandText
                                  : GlassColors.of(context).brand700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (upcoming.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    'أيام قادمة محجوزة:',
                    style: TextStyle(
                      fontSize: 11,
                      color: GlassColors.of(context).mut,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final d in upcoming)
                        ChoiceChip(
                          label: Text(
                            '${queueWeekdayName(d)} · $d',
                            style: const TextStyle(fontSize: 11),
                          ),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          selected: d == view.date,
                          onSelected: (_) =>
                              ref.read(queueViewProvider.notifier).setDate(d),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'اختر العيادة',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        if (clinics.isEmpty)
          Card(
            child: Padding(
              padding: EdgeInsets.all(22),
              child: Text(
                'لا توجد عيادات. أضِف عيادة من الإعدادات.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: GlassColors.of(context).mut2,
                  fontSize: 13,
                ),
              ),
            ),
          )
        else
          for (final c in clinics)
            Card(
              margin: const EdgeInsets.symmetric(vertical: 5),
              child: ListTile(
                key: Key('clinic-$c'),
                onTap: () => ref.read(queueViewProvider.notifier).openClinic(c),
                leading: CircleAvatar(
                  backgroundColor: GlassColors.of(context).paper,
                  child: Icon(
                    Icons.medical_services_rounded,
                    color: (GlassColors.active(context)
                        ? GlassColors.of(context).brandIcon
                        : GlassColors.of(context).brand600),
                    size: 20,
                  ),
                ),
                title: Text(
                  c,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  '${repos.queue.getByClinicDate(c, view.date).where((r) => r['state'] == 'waiting').length} في الانتظار ${view.date == today ? 'اليوم' : 'بتاريخ ${view.date}'}'
                  // م212 — وسمُ المحميّة قبل الدخول لا بعد الصدمة.
                  '${roSet.contains(c.trim()) ? ' — قراءة فقط' : ''}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: roSet.contains(c.trim())
                        ? GlassColors.of(context).red
                        : null,
                  ),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
              ),
            ),
      ],
    );
  }
}

// ── لوحة الدور — م177: شاشة كاملة مستقلة (قرار المالك): سهم الرجوع
// يميناً واسم العيادة وسط الترويسة بخط كبير، صف تاريخٍ أنحف بسهمين
// والتاريخ وسطاً كبيراً غامقاً، وتبويبات «صباحاً/مساءً/الأرشيف» بمؤشرٍ
// منزلقٍ وسحبٍ أفقي (تصميم تبويبات الحجز التقليدي م173) — والإضافة
// بورقة منبثقة من الأسفل (زر دائري) بدل مربع + العلوي الملغى. ──
class QueueBoardScreen extends ConsumerStatefulWidget {
  const QueueBoardScreen({super.key, this.embedded = false});

  /// الكمبيوتر يضمّنها داخل بطاقة تبويب الحجوزات (لا مساراً مدفوعاً) —
  /// زر الرجوع حينها يعيد لاختيار العيادة بدل إغلاق مسار.
  final bool embedded;

  @override
  ConsumerState<QueueBoardScreen> createState() => _QueueBoardScreenState();
}

class _QueueBoardScreenState extends ConsumerState<QueueBoardScreen>
    with SingleTickerProviderStateMixin {
  static const _periods = ['morning', 'evening', 'archive'];
  late final TabController _tabCtl;

  @override
  void initState() {
    super.initState();
    final p = ref.read(queueViewProvider).period;
    _tabCtl = TabController(
      length: 3,
      vsync: this,
      initialIndex: _periods.contains(p) ? _periods.indexOf(p) : 0,
    );
    _tabCtl.addListener(() {
      if (_tabCtl.indexIsChanging) return;
      final id = _periods[_tabCtl.index];
      if (ref.read(queueViewProvider).period != id) {
        ref.read(queueViewProvider.notifier).setPeriod(id);
      }
    });
    // م56 — تنظيف يومي عند فتح اللوحة (توأم purgeOldDays في onMounted).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(queueViewProvider.notifier).purgeOldDays();
      // م177 — مسودة حجزٍ واردة (بطاقة مريض/متابعة): ورقة إضافة معبأة.
      final draft = ref.read(queueAddDraftProvider);
      if (draft != null) {
        ref.read(queueAddDraftProvider.notifier).state = null;
        showQueueAddSheet(
          context,
          patientId: '${draft['patient_id'] ?? ''}',
          name: '${draft['name'] ?? ''}',
          phone: '${draft['phone'] ?? ''}',
          notes: '${draft['notes'] ?? ''}',
          onCreated: (bookingId) => markOwnerBookingCreated(
            ref,
            entity: 'queue_patients',
            bookingId: bookingId,
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    _tabCtl.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    // م239 — showAppToast يُزيح المعروضَ بنفسه، فلا حاجةَ لإخفاءٍ مسبق.
    showAppToast(context, msg, duration: const Duration(milliseconds: 1400));
  }

  /// م177 — الرجوع: المضمّن يعيد للاختيار، والمدفوع يغلق مساره (وPopScope
  /// يصفّر العيادة بعد الانغلاق).
  void _back() {
    if (widget.embedded) {
      ref.read(queueViewProvider.notifier).back();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  // ═══ v62 — حالات لوحة «التالي في الدور» البطلة ═══

  Widget _heroArchive(List<QRow> done) => Row(
    children: [
      Icon(
        Icons.task_alt_rounded,
        color: GlassColors.of(context).goldLight,
        size: 28,
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Text(
          'تم علاجهم اليوم: ${done.length}',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    ],
  );

  Widget _heroEmpty() => Row(
    children: [
      Icon(
        Icons.pending_actions_rounded,
        color: Colors.white.withValues(alpha: .8),
        size: 26,
      ),
      const SizedBox(width: 10),
      const Expanded(
        child: Text(
          'لا منتظرين حالياً — أضف من زر الحجز الدائري',
          style: TextStyle(
            color: Colors.white,
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ],
  );

  Widget _heroNext(QRow next, List<QRow> done, List<QRow> waiting) {
    final isReview = next['status'] == 'review';
    final hasNotes = '${next['notes'] ?? ''}'.trim().isNotEmpty;
    final total = done.length + waiting.length;
    final progress = total > 0 ? done.length / total : 0.0;
    return Column(
      children: [
        Row(
          children: [
            // رقم الدور الذهبي الضخم — قلب لوحة Now Serving.
            Container(
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft,
                  colors: [
                    GlassColors.of(context).goldLight,
                    GlassColors.of(context).goldDark,
                  ],
                ),
                border: Border.all(
                  color: Colors.white.withValues(alpha: .35),
                  width: 1.5,
                ),
              ),
              child: Text(
                '${next['seq']}',
                key: const Key('hero-seq'),
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'التالي في الدور',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: Colors.white.withValues(alpha: .75),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '${next['patient_name'] ?? '—'}',
                    key: const Key('hero-name'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                    ),
                  ),
                  Row(
                    children: [
                      Text(
                        isReview ? 'مراجعة' : 'جديد',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: GlassColors.of(context).goldLight,
                        ),
                      ),
                      if ('${next['est_time'] ?? ''}'.isNotEmpty)
                        Flexible(
                          child: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Text(
                              '🕐 ${fmtQueueTime12(next['est_time'])}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                color: Colors.white.withValues(alpha: .85),
                              ),
                            ),
                          ),
                        ),
                      if (hasNotes)
                        Flexible(
                          child: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Text(
                              '📝 ${'${next['notes']}'.trim()}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                color: Colors.white.withValues(alpha: .85),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // زرا «إدخال التالي» الذهبي و«تخطّي».
            Column(
              children: [
                Material(
                  color: Colors.transparent,
                  child: Ink(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          GlassColors.of(context).goldLight,
                          GlassColors.of(context).goldDark,
                        ],
                      ),
                      borderRadius: BorderRadius.circular(50),
                    ),
                    child: InkWell(
                      key: const Key('hero-admit'),
                      borderRadius: BorderRadius.circular(50),
                      onTap: () {
                        if (!gateStaff(context, 'queue.manage')) {
                          return; // م191/ب-٢
                        }
                        ref.read(queueViewProvider.notifier).finish(next);
                        _snack('تم نقل المريض لأرشيف اليوم');
                      },
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.check_circle_rounded,
                              size: 15,
                              color: Colors.white,
                            ),
                            SizedBox(width: 5),
                            Text(
                              'إدخال التالي',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                InkWell(
                  key: const Key('hero-skip'),
                  borderRadius: BorderRadius.circular(50),
                  onTap: () {
                    if (!gateStaff(context, 'queue.manage')) return; // م191/ب-٢
                    ref.read(queueViewProvider.notifier).skip(next);
                    _snack('نُقل لآخر الدور');
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 2,
                    ),
                    child: Text(
                      'تخطّي',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white.withValues(alpha: .8),
                        decoration: TextDecoration.underline,
                        decorationColor: Colors.white.withValues(alpha: .5),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
        // شريط تقدم اليوم — «تم N من M» بالذهبي.
        Row(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: SizedBox(
                  height: 5,
                  child: Stack(
                    children: [
                      Container(color: Colors.white.withValues(alpha: .18)),
                      FractionallySizedBox(
                        widthFactor: progress.clamp(0.0, 1.0),
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                GlassColors.of(context).goldLight,
                                GlassColors.of(context).gold,
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              'تم ${done.length} من $total',
              key: const Key('hero-progress'),
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: Colors.white.withValues(alpha: .85),
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    applyDisplayPrefs(ref.watch(appConfigProvider));
    final view = ref.watch(queueViewProvider);
    final rows = ref.watch(queueRowsProvider);
    final today = getCurrentDate();

    // مزامنة مؤشر التبويب مع الفترة إن غُيّرت خارجياً.
    final idx = _periods.contains(view.period)
        ? _periods.indexOf(view.period)
        : 0;
    if (_tabCtl.index != idx && !_tabCtl.indexIsChanging) {
      _tabCtl.index = idx;
    }

    final waiting = rows.where((r) => r['state'] == 'waiting').toList();
    final done = rows.where((r) => r['state'] == 'done').toList()
      ..sort(
        (a, b) =>
            jsNumOr0(a['archive_seq']).compareTo(jsNumOr0(b['archive_seq'])),
      );
    final morning = waiting.where((r) => r['period'] == 'morning').toList()
      ..sort((a, b) => jsNumOr0(a['seq']).compareTo(jsNumOr0(b['seq'])));
    final evening = waiting.where((r) => r['period'] == 'evening').toList()
      ..sort((a, b) => jsNumOr0(a['seq']).compareTo(jsNumOr0(b['seq'])));

    // م177 — الرجوع بعد انغلاق المسار يصفّر العيادة (لوحة ⇒ اختيار).
    return OwnerBookingAlertsScope(
      entity: 'queue_patients',
      bookingIds: [for (final row in rows) '${row['id'] ?? ''}'],
      revision: ref.watch(queueRevProvider),
      child: PopScope(
        canPop: !widget.embedded,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) ref.read(queueViewProvider.notifier).back();
        },
        child: Scaffold(
          backgroundColor: GlassColors.of(context).paper,
          body: SafeArea(
            child: Column(
              children: [
                _boardHeader(view, today),
                // م212 — لوحةُ عيادةٍ محميّة: عرضٌ صادق («يرى ولا يضيف»
                // بقرار المالك) — شريطٌ يقول الحالةَ بدل زرٍّ يختفي صامتاً.
                if (view.clinic != null &&
                    ref
                        .watch(readonlyClinicsProvider)
                        .contains('${view.clinic}'.trim()))
                  Container(
                    key: const Key('queue-readonly-banner'),
                    width: double.infinity,
                    margin: const EdgeInsets.fromLTRB(14, 6, 14, 0),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: GlassColors.of(context).red.withValues(alpha: .08),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '$kReadOnlyClinicTitle — الدورُ للعرض فقط، '
                      'والإضافةُ معطّلة.',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: GlassColors.of(context).red,
                      ),
                    ),
                  ),
                _tabsBar(morning.length, evening.length, done.length),
                Expanded(
                  child: TabBarView(
                    controller: _tabCtl,
                    children: [
                      _periodBody(
                        'morning',
                        view,
                        morning,
                        done,
                        waiting,
                        today,
                      ),
                      _periodBody(
                        'evening',
                        view,
                        evening,
                        done,
                        waiting,
                        today,
                      ),
                      _periodBody('archive', view, done, done, waiting, today),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // م177 — الإضافة بالزر الدائري (ورقة منبثقة من الأسفل) — مربع
          // + العلوي أُلغي نهائياً (قرار المالك).
          //
          // م212 — والزرُّ يغيب على لوحة عيادةٍ محميّة: الإضافةُ مرفوضةٌ في
          // المستودع (م192) والخادمِ أصلاً، والشريطُ أعلاه يقول السبب.
          floatingActionButton:
              (!staffAllowed('records.add') ||
                  (view.clinic != null &&
                      ref
                          .watch(readonlyClinicsProvider)
                          .contains('${view.clinic}'.trim())))
              ? null
              : ShinyFab(
                  key: const Key('queue-fab-add'),
                  tooltip: 'إضافة حجز بالدور',
                  onTap: () => showQueueAddSheet(
                    context,
                    onCreated: (bookingId) => markOwnerBookingCreated(
                      ref,
                      entity: 'queue_patients',
                      bookingId: bookingId,
                    ),
                  ),
                ),
          floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
        ),
      ),
    );
  }

  /// م177 — ترويسة الشاشة الكاملة: [رجوع يميناً | العيادة وسطاً بخطٍّ
  /// كبير] ثم صفُّ تاريخٍ أنحف [سهم | التاريخ الكبير الغامق | سهم].
  Widget _boardHeader(QueueView view, String today) {
    Widget sq(Key key, IconData icon, VoidCallback onTap, {double h = 36}) =>
        Material(
          color: GlassColors.of(context).gold.withValues(alpha: .08),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(
              color: GlassColors.of(context).gold.withValues(alpha: .3),
            ),
          ),
          child: InkWell(
            key: key,
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: SizedBox(
              width: 38,
              height: h,
              child: Icon(icon, size: 18, color: BrandColors.goldText),
            ),
          ),
        );
    final dayLabel = view.date == today
        ? 'اليوم · ${queueWeekdayName(view.date)}'
        : view.date.compareTo(today) > 0
        ? 'حجز مسبق · ${queueWeekdayName(view.date)}'
        : queueWeekdayName(view.date);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
          child: Row(
            children: [
              // سهم الرجوع في اليمين (أول الصف بالاتجاه العربي).
              Material(
                color: GlassColors.of(context).brand600.withValues(alpha: .08),
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  key: const Key('queue-back'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: _back,
                  child: SizedBox(
                    width: 38,
                    height: 36,
                    child: Icon(
                      Icons.arrow_back_rounded,
                      size: 18,
                      color: GlassColors.of(context).brandIcon,
                    ),
                  ),
                ),
              ),
              // اسم العيادة وسط الترويسة بخط كبير.
              Expanded(
                child: Text(
                  view.clinic ?? '',
                  key: const Key('queue-clinic-title'),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: GlassColors.of(context).brandText,
                  ),
                ),
              ),
              const SizedBox(width: 38), // موازنة زر الرجوع.
            ],
          ),
        ),
        // صف التاريخ الأنحف: سهمٌ يميناً وسهمٌ يساراً والتاريخ وسطاً.
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Row(
            children: [
              sq(
                const Key('queue-day-prev'),
                Icons.chevron_left_rounded,
                () => ref.read(queueViewProvider.notifier).shiftDay(-1),
                h: 32,
              ),
              Expanded(
                child: Column(
                  children: [
                    Text(
                      view.date,
                      key: const Key('queue-date-title'),
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        // م476 — brand900 الثابت كان يسقط على 1.00 في الداكن.
                        color: GlassColors.of(context).brandText,
                      ),
                    ),
                    if (dayLabel.isNotEmpty)
                      Text(
                        dayLabel,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: view.date == today
                              ? BrandColors.greenText
                              : BrandColors.goldText,
                        ),
                      ),
                  ],
                ),
              ),
              sq(
                const Key('queue-day-next'),
                Icons.chevron_right_rounded,
                () => ref.read(queueViewProvider.notifier).shiftDay(1),
                h: 32,
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// م177 — تبويبات «صباحاً/مساءً/الأرشيف» بخطٍّ كبير ومؤشرٍ منزلق —
  /// تصميم تبويبات الحجز التقليدي (م173) نفسه بهوية التطبيق.
  Widget _tabsBar(int morning, int evening, int archive) {
    Widget tab(Key key, String label, int count) => Tab(
      key: key,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          if (count > 0) ...[
            const SizedBox(width: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5),
              decoration: BoxDecoration(
                color: GlassColors.of(context).gold.withValues(alpha: .18),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: GlassColors.of(context).gold.withValues(alpha: .45),
                ),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  color: BrandColors.goldText,
                ),
              ),
            ),
          ],
        ],
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface,
        border: Border(
          bottom: BorderSide(color: GlassColors.of(context).line, width: .8),
        ),
      ),
      child: TabBar(
        controller: _tabCtl,
        labelColor: GlassColors.of(context).brandText,
        unselectedLabelColor: GlassColors.of(context).mut,
        labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900),
        unselectedLabelStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
        indicatorColor: GlassColors.of(context).brand600,
        indicatorWeight: 3,
        indicatorSize: TabBarIndicatorSize.label,
        dividerColor: Colors.transparent,
        tabs: [
          tab(const Key('period-morning'), 'صباحاً', morning),
          tab(const Key('period-evening'), 'مساءً', evening),
          tab(const Key('period-archive'), 'الأرشيف', archive),
        ],
      ),
    );
  }

  /// جسم فترةٍ واحدة: البطل + الإحصاءات + القائمة — وعلى الشاشات
  /// العريضة (الكمبيوتر) القائمة يساراً والبطل والإحصاءات لوحةً يمنى.
  Widget _periodBody(
    String periodId,
    QueueView view,
    List<QRow> display,
    List<QRow> done,
    List<QRow> waiting,
    String today,
  ) {
    final isArchive = periodId == 'archive';
    final hero = Container(
      key: isArchive ? null : const Key('queue-hero'),
      decoration: BoxDecoration(
        gradient: GlassColors.of(context).brandGradient,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: (GlassColors.active(context)
                ? GlassColors.of(context).line.withValues(alpha: .25)
                : Color.fromRGBO(10, 48, 36, .25)),
            blurRadius: 14,
            offset: Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
      child: isArchive
          ? _heroArchive(done)
          : display.isEmpty
          ? _heroEmpty()
          : _heroNext(display.first, done, waiting),
    );
    final stats = Row(
      children: [
        _Stat(
          label: 'الموجودون حالياً',
          value: waiting.length,
          color: (GlassColors.active(context)
              ? GlassColors.of(context).brandIcon
              // م476 — الأزرق الثابت كان يسقط تحت 4.5:1 على السطح الداكن.
              : (BrandColors.darkMode
                    ? const Color(0xFF7FB2FF)
                    : const Color(0xFF2563EB))),
        ),
        _Stat(
          label: 'تم علاجهم اليوم',
          value: done.length,
          color: BrandColors.greenText,
        ),
        _Stat(
          label: 'المتبقّون',
          value: waiting.length,
          color: BrandColors.goldText,
        ),
      ],
    );
    final list = display.isEmpty
        ? Center(
            child: Text(
              isArchive
                  ? 'لا أحد في أرشيف اليوم بعد.'
                  : 'قائمة الانتظار فارغة.',
              style: TextStyle(
                color: GlassColors.of(context).mut2,
                fontSize: 13,
              ),
            ),
          )
        : isArchive
        // الأرشيف بترتيب الوصول الثابت — لا سحب.
        ? ListView.builder(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 90),
            itemCount: display.length,
            itemBuilder: (context, i) => _QueueRow(row: display[i], view: view),
          )
        // م56 — سحب وإفلات لإعادة الترتيب في قائمة الانتظار
        // (توأم onPointerMove/applyOrder).
        : ReorderableListView.builder(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 90),
            buildDefaultDragHandles: false,
            itemCount: display.length,
            // ignore: deprecated_member_use
            onReorder: (oldIndex, newIndex) {
              if (!gateStaff(context, 'queue.manage')) return; // م191/ب-٢
              if (newIndex > oldIndex) newIndex -= 1;
              final ids = [for (final r in display) '${r['id']}'];
              final moved = ids.removeAt(oldIndex);
              ids.insert(newIndex, moved);
              ref.read(queueViewProvider.notifier).applyOrder(periodId, ids);
            },
            itemBuilder: (context, i) => _QueueRow(
              key: ValueKey(display[i]['id']),
              row: display[i],
              view: view,
              dragIndex: i,
              isNext: i == 0,
            ),
          );

    // م177 — تخطيط الكمبيوتر العريض: القائمة يساراً واللوحة الجانبية
    // (البطل + الإحصاءات عمودياً) يميناً — بمقاسٍ مريح.
    final wide = MediaQuery.sizeOf(context).width >= 900;
    if (wide) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 330,
              child: Column(children: [hero, const SizedBox(height: 8), stats]),
            ),
            const SizedBox(width: 12),
            Expanded(child: list),
          ],
        ),
      );
    }
    return Column(
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(14, 10, 14, 0), child: hero),
        Padding(padding: const EdgeInsets.fromLTRB(14, 8, 14, 0), child: stats),
        Expanded(child: list),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, required this.color});

  final String label;
  final int value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    // v62 — رقاقة مدمجة أنحف (بدل البطاقة الضخمة): الرقم بجانب الوسم.
    return Expanded(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 3),
        padding: const EdgeInsets.symmetric(vertical: 7),
        decoration: BoxDecoration(
          color: GlassColors.of(context).surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: GlassColors.of(context).line, width: .8),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '$value',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w900,
                color: color,
              ),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  color: GlassColors.of(context).mut,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// م56 — صف الدور القابل للطي (توأم q-head/q-body في QueueBoard.vue):
/// رأس مضغوط (رقم، اسم، دخول، مقبض سحب) يُوسّع عند اللمس فيظهر: الحالة،
/// رقاقة الوقت (تفتح التعديل)، رقاقة الملاحظة، صف التواصل (اتصال/واتساب/
/// رسالة جاهزة)، وأزرار تخطٍّ/تعديل/إلغاء (بتأكيد).
class _QueueRow extends ConsumerStatefulWidget {
  const _QueueRow({
    super.key,
    required this.row,
    required this.view,
    this.dragIndex,
    this.isNext = false,
  });

  final QRow row;
  final QueueView view;
  final int? dragIndex;

  /// v62 — الأول في قائمة الانتظار: حد ذهبي وشارة «التالي».
  final bool isNext;

  @override
  ConsumerState<_QueueRow> createState() => _QueueRowState();
}

class _QueueRowState extends ConsumerState<_QueueRow> {
  bool open = false;
  bool _focusedFromPatient = false;

  @override
  void initState() {
    super.initState();
    final requested = ref.read(queueGoFocusIdProvider);
    if (requested != null && requested == '${widget.row['id']}') {
      open = true;
      _focusedFromPatient = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Scrollable.ensureVisible(
          context,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          alignment: .35,
        );
        if (ref.read(queueGoFocusIdProvider) == requested) {
          ref.read(queueGoFocusIdProvider.notifier).state = null;
        }
      });
    }
  }

  QRow get row => widget.row;
  QueueView get view => widget.view;

  void _snack(String msg) {
    if (!mounted) return;
    // م239 — showAppToast يُزيح المعروضَ بنفسه، فلا حاجةَ لإخفاءٍ مسبق.
    showAppToast(context, msg, duration: const Duration(milliseconds: 1400));
  }

  String _digits(Object? phone) =>
      '${phone ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');

  Future<void> _launch(Uri uri) async {
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      _snack('تعذّر فتح التطبيق');
    }
  }

  Future<void> _openLinkedAppointment() async {
    final queueId = '${row['patient_id'] ?? ''}'.trim();
    final queueName = '${row['patient_name'] ?? ''}'.trim().toLowerCase();
    final queuePhone = _digits(row['phone']);
    bool belongsToPatient(Map<String, Object?> appointment) {
      if (isBreakRow(appointment)) return false;
      final patientId = '${appointment['patient_id'] ?? ''}'.trim();
      if (queueId.isNotEmpty && queueId != 'null' && patientId == queueId) {
        return true;
      }
      final phone = _digits(appointment['phone']);
      if (queuePhone.isNotEmpty && phone == queuePhone) return true;
      return '${appointment['name'] ?? ''}'.trim().toLowerCase() == queueName;
    }

    final repos = ref.read(reposProvider);
    final related = repos.appointments
        .getAll()
        .where(belongsToPatient)
        .toList();
    final upcoming = related
        .where((a) => !isTerminalStatus(a['status']))
        .toList();
    final appointments = upcoming.isNotEmpty ? upcoming : related;
    if (appointments.isEmpty) {
      _snack('لا يوجد موعد مرتبط بهذا المريض حالياً');
      return;
    }

    final sourceDate = '${row['date'] ?? ''}';
    final sourceTime = _minutesOfQueueTime(row['est_time']);
    final sourceClinic = '${row['clinic_id'] ?? row['clinic'] ?? ''}';
    int score(Map<String, Object?> a) {
      final date = DateTime.tryParse('${a['date'] ?? ''}');
      final source = DateTime.tryParse(sourceDate);
      final days = date == null || source == null
          ? 999999
          : date.difference(source).inDays.abs();
      final time = _minutesOfQueueTime(a['time']);
      final minutes = sourceTime == null || time == null
          ? 1500
          : (sourceTime - time).abs();
      final clinic = '${a['clinic_id'] ?? a['clinic'] ?? ''}';
      return days * 10000 + minutes + (clinic == sourceClinic ? 0 : 2000);
    }

    appointments.sort((a, b) {
      final byRelevance = score(a).compareTo(score(b));
      return byRelevance != 0
          ? byRelevance
          : '${a['id'] ?? ''}'.compareTo('${b['id'] ?? ''}');
    });
    var selectedId = '${appointments.first['id'] ?? ''}';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 18,
            vertical: 24,
          ),
          title: const Text('مواعيد المريض'),
          content: SizedBox(
            width: (MediaQuery.sizeOf(dialogContext).width - 48)
                .clamp(280.0, 520.0)
                .toDouble(),
            height: (MediaQuery.sizeOf(dialogContext).height * .5)
                .clamp(220.0, 440.0)
                .toDouble(),
            child: ListView.separated(
              itemCount: appointments.length,
              separatorBuilder: (_, index) => const SizedBox(height: 6),
              itemBuilder: (context, index) {
                final appointment = appointments[index];
                final id = '${appointment['id'] ?? ''}';
                final selected = id == selectedId;
                final date = '${appointment['date'] ?? ''}';
                final time = '${appointment['time'] ?? ''}';
                final clinic =
                    '${appointment['clinic'] ?? appointment['clinic_id'] ?? '—'}';
                final service = '${appointment['service'] ?? '—'}';
                return Material(
                  key: Key('queue-linked-appt-card-$id'),
                  color: selected
                      ? GlassColors.of(context).gold.withValues(alpha: .12)
                      : GlassColors.of(context).surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: selected
                          ? GlassColors.of(context).goldDark
                          : GlassColors.of(context).line,
                      width: selected ? 2 : 1,
                    ),
                  ),
                  child: InkWell(
                    key: Key('queue-linked-appt-$id'),
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => setDialogState(() => selectedId = id),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Icon(
                            selected
                                ? Icons.radio_button_checked_rounded
                                : Icons.radio_button_unchecked_rounded,
                            color: selected
                                ? GlassColors.of(context).goldDark
                                : GlassColors.of(context).mut,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${queueWeekdayName(date)} · $date · ${fmtQueueTime12(time)}',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w900,
                                    color: GlassColors.of(context).brandText,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text('العيادة: $clinic · الخدمة: $service'),
                                Text('الحالة: ${appointment['status'] ?? '—'}'),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              key: const Key('queue-linked-appt-close'),
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      ),
    );
  }

  Future<_PeriodChangeDialogResult> _confirmPeriodMove({
    required String name,
    required String date,
    required String fromPeriod,
    required String toPeriod,
  }) async {
    var skipToday = false;
    final from = fromPeriod == 'morning' ? 'الصباحي' : 'المسائي';
    final to = toPeriod == 'morning' ? 'الصباحي' : 'المسائي';
    return await showDialog<_PeriodChangeDialogResult>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, setLocal) => AlertDialog(
              title: const Text('نقل الحجز بين الفترتين'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'تغيير وقت $name ينقله من $from إلى $to يوم $date. هل توافق؟',
                  ),
                  CheckboxListTile(
                    key: const Key('queue-period-skip-today'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: skipToday,
                    onChanged: (value) =>
                        setLocal(() => skipToday = value ?? false),
                    title: const Text(
                      'تجاوز هذا التنبيه لبقية اليوم فقط',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  key: const Key('queue-period-move-no'),
                  onPressed: () => Navigator.pop(
                    ctx,
                    const _PeriodChangeDialogResult(false, false),
                  ),
                  child: const Text('لا، أبقِ الوقت والفترة'),
                ),
                FilledButton(
                  key: const Key('queue-period-move-yes'),
                  onPressed: () => Navigator.pop(
                    ctx,
                    _PeriodChangeDialogResult(true, skipToday),
                  ),
                  child: Text('انقل إلى $to'),
                ),
              ],
            ),
          ),
        ) ??
        const _PeriodChangeDialogResult(false, false);
  }

  // م56 — نافذة التعديل الكاملة (توأم form modal): اسم/هاتف/حالة/وقت
  // متوقع/ملاحظات. تحرير الوقت يؤتمت علم est_manual في المتحكم.
  Future<void> _openEdit() async {
    // م191/ب-٢ — الحارس قبل الحوار: لا تأكيدٌ عبثيٌّ ينتهي برسالة منع.
    if (!gateStaff(context, 'queue.manage')) return;
    final nameCtl = TextEditingController(text: '${row['patient_name'] ?? ''}');
    final phoneCtl = TextEditingController(text: '${row['phone'] ?? ''}');
    final notesCtl = TextEditingController(text: '${row['notes'] ?? ''}');
    var status = '${row['status'] ?? 'new'}';
    var est = '${row['est_time'] ?? ''}';
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text(
            'تعديل بيانات المريض',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const Key('q-edit-name'),
                  controller: nameCtl,
                  decoration: const InputDecoration(labelText: 'الاسم'),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('q-edit-phone'),
                  controller: phoneCtl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'الهاتف'),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    ChoiceChip(
                      label: const Text('جديد'),
                      selected: status == 'new',
                      onSelected: (_) => setLocal(() => status = 'new'),
                    ),
                    const SizedBox(width: 6),
                    ChoiceChip(
                      label: const Text('مراجعة'),
                      selected: status == 'review',
                      onSelected: (_) => setLocal(() => status = 'review'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    const Text(
                      'الوقت المتوقع: ',
                      style: TextStyle(fontSize: 12.5),
                    ),
                    TextButton(
                      key: const Key('q-edit-time'),
                      onPressed: () async {
                        final parts = est.split(':');
                        final picked = await showTimePicker(
                          context: ctx,
                          initialTime: TimeOfDay(
                            hour:
                                int.tryParse(
                                  parts.isNotEmpty ? parts[0] : '',
                                ) ??
                                9,
                            minute:
                                int.tryParse(
                                  parts.length > 1 ? parts[1] : '',
                                ) ??
                                0,
                          ),
                          builder: (context, child) => MediaQuery(
                            data: MediaQuery.of(
                              context,
                            ).copyWith(alwaysUse24HourFormat: k24Hour),
                            child: child!,
                          ),
                        );
                        if (picked != null) {
                          setLocal(
                            () => est =
                                '${picked.hour.toString().padLeft(2, '0')}:'
                                '${picked.minute.toString().padLeft(2, '0')}',
                          );
                        }
                      },
                      child: Text(est.isEmpty ? 'اختر' : fmtQueueTime12(est)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('q-edit-notes'),
                  controller: notesCtl,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'الملاحظات'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('q-edit-save'),
              onPressed: () {
                if (nameCtl.text.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      final controller = ref.read(queueViewProvider.notifier);
      final oldPeriod = '${row['period'] ?? 'morning'}';
      final cfg = ref.read(appConfigProvider);
      final targetPeriod = row['state'] == 'waiting'
          ? queuePeriodForTime(
              est,
              eveningStart: '${cfg['queueEveningStart'] ?? '16:00'}',
            )
          : oldPeriod;
      var moveAccepted = targetPeriod == oldPeriod;
      if (targetPeriod != oldPeriod) {
        final clinic = '${row['clinic_id'] ?? row['clinic'] ?? ''}';
        if (controller.periodWarningSkippedToday(clinic)) {
          moveAccepted = true;
        } else {
          final result = await _confirmPeriodMove(
            name: '${row['patient_name'] ?? ''}',
            date: '${row['date'] ?? view.date}',
            fromPeriod: oldPeriod,
            toPeriod: targetPeriod,
          );
          moveAccepted = result.confirmed;
          if (result.confirmed && result.skipToday) {
            controller.skipPeriodWarningToday(clinic);
          }
        }
      }
      final fields = <String, Object?>{
        if (nameCtl.text.trim() != row['patient_name']) ...bookingLink(''),
        'patient_name': nameCtl.text.trim(),
        'phone': phoneCtl.text.trim(),
        'status': status,
        'notes': notesCtl.text,
        'est_time': moveAccepted ? est : row['est_time'],
      };
      if (targetPeriod != oldPeriod && moveAccepted) {
        fields['period'] = targetPeriod;
      }
      controller.updatePatient(row, fields);
      if (targetPeriod != oldPeriod && moveAccepted) {
        controller.setPeriod(targetPeriod);
        _snack(
          'نُقل الحجز إلى الفترة ${targetPeriod == 'morning' ? 'الصباحية' : 'المسائية'} وأُعيد ترتيب الدور',
        );
      } else if (targetPeriod != oldPeriod) {
        _snack('حُفظت بقية التعديلات؛ بقي الوقت والفترة كما كانا');
      } else {
        _snack('تم التعديل');
      }
    }
    nameCtl.dispose();
    phoneCtl.dispose();
    notesCtl.dispose();
  }

  // م56 — نافذة الملاحظات (توأم note modal): عرض النص الكامل.
  void _openNote() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'ملاحظات — ${row['patient_name'] ?? ''}',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        ),
        content: Text('${row['notes'] ?? ''}'),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  // م56 — نافذة الرسالة الجاهزة (توأم msg modal): معاينة النص المعبّأ ثم
  // إرسال عبر واتساب أو SMS.
  void _openMsg() {
    final cfg = ref.read(appConfigProvider);
    final msg = buildQueueMsg(cfg, row, view.clinic ?? '');
    final digits = _digits(row['phone']);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'رسالة جاهزة — ${row['patient_name'] ?? ''}',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        ),
        content: Text(msg, style: const TextStyle(fontSize: 12.5)),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _launch(
                Uri.parse(
                  'sms:${row['phone']}?body='
                  '${Uri.encodeComponent(msg)}',
                ),
              );
            },
            child: const Text('SMS'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              _launch(
                Uri.parse(
                  'https://wa.me/$digits?text='
                  '${Uri.encodeComponent(msg)}',
                ),
              );
            },
            child: const Text('واتساب'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDeleteArchived() async {
    if (!gateStaff(context, 'queue.manage')) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف من الأرشيف'),
        content: Text(
          'حذف سجل ${row['patient_name'] ?? ''} نهائياً من هذا الأرشيف؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            key: const Key('q-archive-delete-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      ref.read(queueViewProvider.notifier).deleteArchived(row);
      _snack('حُذف السجل من الأرشيف');
    }
  }

  // م56 — تأكيد الإلغاء قبل الحذف (توأم confirm في onCancel).
  Future<void> _confirmCancel() async {
    // م191/ب-٢ — الحارس قبل الحوار.
    if (!gateStaff(context, 'queue.manage')) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          'إلغاء الحجز',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        content: Text('إلغاء حجز ${row['patient_name'] ?? ''}؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            key: const Key('q-cancel-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: (GlassColors.active(context)
                  ? const Color(0xFFB42345)
                  : GlassColors.of(context).red),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('إلغاء الحجز'),
          ),
        ],
      ),
    );
    if (ok == true) {
      ref.read(queueViewProvider.notifier).cancel(row);
      _snack('تم الإلغاء وإعادة الترقيم');
    }
  }

  List<CtxItem> _desktopContextItems() {
    final id = '${row['id']}';
    final isArchive = view.period == 'archive';
    final hasPhone = '${row['phone'] ?? ''}'.trim().isNotEmpty;
    final items = <CtxItem>[
      if (hasPhone)
        CtxItem(
          'اتصال',
          keyId: 'queue-call-$id',
          icon: Icons.call_rounded,
          onTap: () => _launch(Uri.parse('tel:${row['phone']}')),
        ),
      if (hasPhone)
        CtxItem(
          'واتساب',
          keyId: 'queue-wa-$id',
          icon: Icons.chat_rounded,
          onTap: () =>
              _launch(Uri.parse('https://wa.me/${_digits(row['phone'])}')),
        ),
      if (hasPhone)
        CtxItem(
          'رسالة',
          keyId: 'queue-msg-$id',
          icon: Icons.send_rounded,
          onTap: _openMsg,
        ),
      CtxItem(
        'عرض الموعد المرتبط',
        keyId: 'queue-open-appointment-$id',
        icon: Icons.event_note_rounded,
        onTap: _openLinkedAppointment,
      ),
      if (freeBooking(row))
        CtxItem(
          'إضافة في سجلات المرضى',
          icon: Icons.person_add_outlined,
          onTap: () {
            if (!gateStaff(context, 'queue.manage') ||
                !gateStaff(context, 'records.add'))
              return;
            try {
              registerBooking(ref.read(reposProvider), row, queue: true);
              ref.read(patientsRevProvider.notifier).state++;
              ref.read(queueRevProvider.notifier).state++;
              _snack('تم إنشاء الملف وربطه بالحجز');
            } catch (_) {
              _snack('تعذّر إنشاء الملف. تأكد من عدم وجود ملف سابق.');
            }
          },
        ),
      CtxItem(
        'تفاصيل الحجز',
        keyId: 'queue-details-$id',
        icon: Icons.info_outline_rounded,
        onTap: () => setState(() => open = !open),
      ),
      if (!isArchive) ...[
        CtxItem.divider,
        CtxItem(
          'لم يحضر',
          keyId: 'queue-no-show-$id',
          icon: Icons.person_off_rounded,
          destructive: true,
          onTap: () {
            if (!gateStaff(context, 'queue.manage')) return;
            ref.read(queueViewProvider.notifier).markNoShow(row);
            _snack('نُقل الحجز للأرشيف بعلامة «لم يحضر»');
          },
        ),
        CtxItem(
          'تم الدخول',
          keyId: 'queue-admit-$id',
          icon: Icons.check_circle_rounded,
          onTap: () {
            if (!gateStaff(context, 'queue.manage')) return;
            ref.read(queueViewProvider.notifier).finish(row);
            _snack('تم نقل المريض لأرشيف اليوم');
          },
        ),
        CtxItem(
          'تخطّي إلى آخر الدور',
          keyId: 'queue-skip-$id',
          icon: Icons.low_priority_rounded,
          onTap: () {
            if (!gateStaff(context, 'queue.manage')) return;
            ref.read(queueViewProvider.notifier).skip(row);
            _snack('نُقل لآخر الدور');
          },
        ),
        CtxItem(
          'تعديل',
          keyId: 'queue-edit-$id',
          icon: Icons.edit_rounded,
          onTap: _openEdit,
        ),
        CtxItem(
          'إلغاء الحجز',
          keyId: 'queue-cancel-$id',
          icon: Icons.close_rounded,
          destructive: true,
          onTap: _confirmCancel,
        ),
      ] else ...[
        CtxItem.divider,
        CtxItem(
          'استرجاع إلى الدور',
          keyId: 'queue-restore-$id',
          icon: Icons.restore_rounded,
          onTap: () {
            if (!gateStaff(context, 'queue.manage')) return;
            ref.read(queueViewProvider.notifier).restoreFromArchive(row);
            _snack('أُعيد المريض إلى آخر الدور');
          },
        ),
        CtxItem(
          'حذف من الأرشيف',
          keyId: 'queue-delete-archive-$id',
          icon: Icons.delete_forever_rounded,
          destructive: true,
          onTap: _confirmDeleteArchived,
        ),
      ],
    ];
    return items;
  }

  @override
  Widget build(BuildContext context) {
    final requestedFocus = ref.watch(queueGoFocusIdProvider);
    if (requestedFocus != null &&
        requestedFocus == '${row['id']}' &&
        !_focusedFromPatient) {
      _focusedFromPatient = true;
      open = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Scrollable.ensureVisible(
          context,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          alignment: .35,
        );
        if (ref.read(queueGoFocusIdProvider) == requestedFocus) {
          ref.read(queueGoFocusIdProvider.notifier).state = null;
        }
      });
    }
    final isArchive = view.period == 'archive';
    final isNoShow = isArchive && row['archiveOutcome'] == 'no_show';
    final isReview = row['status'] == 'review';
    final seq = isArchive ? row['archive_seq'] : row['seq'];
    final hasPhone = '${row['phone'] ?? ''}'.trim().isNotEmpty;
    final hasNotes = '${row['notes'] ?? ''}'.trim().isNotEmpty;

    final tile = Card(
      key: Key('queue-card-${row['id']}'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      color: isNoShow
          ? GlassColors.of(context).red.withValues(alpha: .08)
          : _focusedFromPatient
          ? GlassColors.of(context).gold.withValues(alpha: .10)
          : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: _focusedFromPatient
            ? BorderSide(color: GlassColors.of(context).gold, width: 2.4)
            : isNoShow
            ? BorderSide(color: GlassColors.of(context).red, width: 1.4)
            : widget.isNext
            ? BorderSide(color: GlassColors.of(context).gold, width: 1.4)
            : BorderSide(
                color:
                    (isReview
                            ? GlassColors.of(context).gold
                            : GlassColors.of(context).brand600)
                        .withValues(alpha: .35),
              ),
      ),
      child: Column(
        children: [
          // ── الرأس المضغوط (لمسة للتوسيع) ──
          InkWell(
            key: Key('qrow-${row['id']}'),
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() => open = !open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 15,
                    backgroundColor: isReview
                        ? GlassColors.of(context).gold
                        : GlassColors.of(context).brand600,
                    child: Text(
                      '$seq',
                      style: TextStyle(
                        color: GlassColors.active(context) && isReview
                            ? GlassColors.of(context).brand900
                            : Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Tooltip(
                                message: 'عرض الموعد المرتبط بالمريض',
                                child: InkWell(
                                  key: Key(
                                    'queue-open-appointment-${row['id']}',
                                  ),
                                  borderRadius: BorderRadius.circular(5),
                                  onTap: _openLinkedAppointment,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      '${row['patient_name'] ?? '—'}',
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            // v62 — شارة «التالي» للأول في الانتظار.
                            OwnerBookingAlertStatus(
                              bookingId: '${row['id']}',
                              compact: true,
                            ),
                            if (widget.isNext)
                              Container(
                                margin: const EdgeInsets.only(right: 6),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: GlassColors.of(
                                    context,
                                  ).gold.withValues(alpha: .15),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: GlassColors.of(
                                      context,
                                    ).gold.withValues(alpha: .45),
                                  ),
                                ),
                                child: Text(
                                  'التالي',
                                  style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.w800,
                                    color: BrandColors.goldText,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        // v61 — سطر خاطف واحد: النوع • الوقت •
                        // الملاحظة مختصرة — كل المهم يُرى بلا توسيع.
                        Row(
                          children: [
                            Text(
                              isReview ? 'مراجعة' : 'جديد',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: isReview
                                    ? GlassColors.of(context).goldDark
                                    : (GlassColors.active(context)
                                          ? GlassColors.of(context).brandText
                                          : GlassColors.of(context).brand600),
                              ),
                            ),
                            if (!isArchive &&
                                '${row['est_time'] ?? ''}'.isNotEmpty)
                              Flexible(
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: Text(
                                    '🕐 ${fmtQueueTime12(row['est_time'])}'
                                    '${jsNumOr0(row['est_manual']) == 1 ? ' ·يدوي' : ''}',
                                    key: Key('est-${row['id']}'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 9.5,
                                      color: GlassColors.of(context).mut,
                                    ),
                                  ),
                                ),
                              ),
                            if (hasNotes)
                              Flexible(
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: Text(
                                    '📝 ${'${row['notes']}'.trim()}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: BrandColors.goldText,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (!isArchive) ...[
                    IconButton(
                      key: Key('admit-${row['id']}'),
                      tooltip: 'تم الدخول',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        if (!gateStaff(context, 'queue.manage')) {
                          return; // م191/ب-٢
                        }
                        ref.read(queueViewProvider.notifier).finish(row);
                        _snack('تم نقل المريض لأرشيف اليوم');
                      },
                      icon: Icon(
                        Icons.check_circle_rounded,
                        color: BrandColors.greenText,
                      ),
                    ),
                    if (widget.dragIndex != null)
                      ReorderableDragStartListener(
                        index: widget.dragIndex!,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Icon(
                            Icons.drag_handle_rounded,
                            size: 20,
                            color: GlassColors.of(context).mut,
                          ),
                        ),
                      ),
                  ] else
                    Text(
                      '${isNoShow ? 'لم يحضر' : 'حضر'} · ${'${row['entered_at'] ?? ''}'.length >= 16 ? fmtQueueTime12('${row['entered_at']}'.substring(11, 16)) : '—'}',
                      key: Key('queue-archive-attendance-${row['id']}'),
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: isNoShow
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: isNoShow
                            ? GlassColors.of(context).red
                            : GlassColors.of(context).green,
                      ),
                    ),
                  Icon(
                    open
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    color: GlassColors.of(context).mut,
                    size: 20,
                  ),
                ],
              ),
            ),
          ),

          // ── التفاصيل الموسّعة — v61: بلا تكرار للسطر المطوي ──
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // الملاحظة كاملة بصندوق خفيف — تنقر لنافذتها.
                  if (hasNotes) ...[
                    InkWell(
                      key: Key('note-${row['id']}'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: _openNote,
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: GlassColors.of(
                            context,
                          ).gold.withValues(alpha: .07),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: GlassColors.of(
                              context,
                            ).gold.withValues(alpha: .25),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.sticky_note_2_outlined,
                              size: 13,
                              color: BrandColors.goldText,
                            ),
                            const SizedBox(width: 5),
                            Expanded(
                              child: Text(
                                '${row['notes']}'.trim(),
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  // رقاقة الوقت القابلة للتعديل بالنقر (خارج الأرشيف).
                  if (!isArchive && '${row['est_time'] ?? ''}'.isNotEmpty) ...[
                    InkWell(
                      key: Key('est-edit-${row['id']}'),
                      onTap: _openEdit,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '🕐 ${fmtQueueTime12(row['est_time'])}'
                            '${jsNumOr0(row['est_manual']) == 1 ? ' ·يدوي' : ''}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: GlassColors.of(context).mut,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.edit_rounded,
                            size: 12,
                            color: GlassColors.of(context).mut2,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  // v61 — كل الرقاقات بصف واحد ملفوف: تواصل + إجراءات.
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (hasPhone) ...[
                        _MiniBtn(
                          icon: Icons.call_rounded,
                          label: 'اتصال',
                          color: GlassColors.of(context).brand600,
                          onTap: () =>
                              _launch(Uri.parse('tel:${row['phone']}')),
                        ),
                        _MiniBtn(
                          key: Key('wa-${row['id']}'),
                          icon: Icons.chat_rounded,
                          label: 'واتساب',
                          color: const Color(0xFF25D366),
                          onTap: () {
                            final digits = _digits(row['phone']);
                            _launch(Uri.parse('https://wa.me/$digits'));
                          },
                        ),
                        _MiniBtn(
                          key: Key('msg-${row['id']}'),
                          icon: Icons.send_rounded,
                          label: 'رسالة',
                          color: BrandColors.goldText,
                          onTap: _openMsg,
                        ),
                      ] else
                        Text(
                          'لا يوجد رقم هاتف',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                      if (!isArchive) ...[
                        _MiniBtn(
                          key: Key('no-show-${row['id']}'),
                          icon: Icons.person_off_rounded,
                          label: 'لم يحضر',
                          color: GlassColors.of(context).red,
                          onTap: () {
                            if (!gateStaff(context, 'queue.manage')) return;
                            ref
                                .read(queueViewProvider.notifier)
                                .markNoShow(row);
                            _snack('نُقل الحجز للأرشيف بعلامة «لم يحضر»');
                          },
                        ),
                        _MiniBtn(
                          icon: Icons.low_priority_rounded,
                          label: 'تخطّي',
                          color: BrandColors.goldText,
                          onTap: () {
                            if (!gateStaff(context, 'queue.manage')) {
                              return; // م191/ب-٢
                            }
                            ref.read(queueViewProvider.notifier).skip(row);
                            _snack('نُقل لآخر الدور');
                          },
                        ),
                        _MiniBtn(
                          key: Key('edit-${row['id']}'),
                          icon: Icons.edit_rounded,
                          label: 'تعديل',
                          color: GlassColors.of(context).brand600,
                          onTap: _openEdit,
                        ),
                        _MiniBtn(
                          key: Key('cancel-${row['id']}'),
                          icon: Icons.close_rounded,
                          label: 'إلغاء',
                          color: GlassColors.of(context).red,
                          onTap: _confirmCancel,
                        ),
                      ] else ...[
                        _MiniBtn(
                          key: Key('restore-${row['id']}'),
                          icon: Icons.restore_rounded,
                          label: 'استرجاع للدور',
                          color: GlassColors.of(context).brand600,
                          onTap: () {
                            if (!gateStaff(context, 'queue.manage')) return;
                            ref
                                .read(queueViewProvider.notifier)
                                .restoreFromArchive(row);
                            _snack('أُعيد المريض إلى آخر الدور');
                          },
                        ),
                        _MiniBtn(
                          key: Key('delete-archive-${row['id']}'),
                          icon: Icons.delete_forever_rounded,
                          label: 'حذف من الأرشيف',
                          color: GlassColors.of(context).red,
                          onTap: _confirmDeleteArchived,
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    return isDesktopUi(context)
        ? ContextMenuRegion(
            key: Key('queue-context-${row['id']}'),
            itemsBuilder: _desktopContextItems,
            child: tile,
          )
        : tile;
  }
}

/// زر صغير موحّد لصف التواصل والأفعال في اللوحة.
class _MiniBtn extends StatelessWidget {
  const _MiniBtn({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        side: BorderSide(color: color.withValues(alpha: .5)),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        visualDensity: VisualDensity.compact,
      ),
      icon: Icon(icon, size: 15),
      label: Text(label, style: const TextStyle(fontSize: 11.5)),
    );
  }
}
