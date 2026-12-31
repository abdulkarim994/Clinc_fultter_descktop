/// م177 — نموذج إضافة حجزٍ بالدور (قرار المالك): يحل نهائياً محل مربع
/// الإضافة العلوي وزر + الصغير داخل اللوحة — **ورقةٌ منبثقة من الأسفل**
/// على الهاتف وحوارٌ متمركز على الكمبيوتر، بنفس سلوك «إضافة ومتابعة»
/// القائم حرفياً (quickAdd نفسها — لا مساس بطبقة البيانات والمزامنة).
///
/// سلسلة Enter (قرار المالك): الاسم ⇒ الهاتف ⇒ الملاحظات، وEnter الأخير
/// يحفظ — ويبقى النموذج مفتوحاً بحقولٍ مفرغة ومؤشرٍ على الاسم للمريض
/// التالي فوراً، مع عدّاد المضافين بالجلسة.
library;

import '../appointments/booking_identity.dart';
import '../../core/theme/phone_glass_theme.dart';
import '../../core/display_prefs.dart'
    show applyDisplayPrefs, formatClockHm, k24Hour;
import '../../core/utils/js_compat.dart' show jsNumOr0, jsOr;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart'
    show readonlyClinicsProvider, reposProvider, appConfigProvider;
import '../desktop/desktop_gate.dart' show isDesktopUi;
// م212 — نصُّ تنبيه العيادة المحميّة (المفردةُ الواحدة من م210).
import '../settings/clinic_write_guard.dart' show kReadOnlyClinicTitle;
import '../staff/staff_gate.dart' show gateStaff;

import '../appointments/recent_patient_name_field.dart';
import 'queue_screen.dart' show queueViewProvider;
import '../../core/widgets/app_toast.dart' show showAppToast;

/// فتح نموذج الإضافة: ورقة سفلية (هاتف) أو حوار متمركز (كمبيوتر).
Future<void> showQueueAddSheet(
  BuildContext context, {
  String patientId = '',
  String name = '',
  String phone = '',
  String notes = '',
  ValueChanged<String>? onCreated,
}) {
  final form = QueueAddForm(
    patientId: patientId,
    name: name,
    phone: phone,
    notes: notes,
    onCreated: onCreated,
  );
  if (isDesktopUi(context)) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: GlassColors.of(context).surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: form,
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    sheetAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 180),
      reverseDuration: Duration(milliseconds: 150),
    ),
    isScrollControlled: true,
    backgroundColor: GlassColors.of(context).surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => Padding(
      // رفع الورقة فوق لوحة المفاتيح.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: form,
    ),
  );
}

/// يحوّل إدخال 12h (3:30 م/AM) أو 24h إلى صيغة التخزين HH:mm.
String? parseQueueClockInput(String raw) {
  final match = RegExp(
    r'^\s*(\d{1,2}):(\d{2})\s*(ص|م|AM|PM)?\s*$',
    caseSensitive: false,
  ).firstMatch(raw);
  if (match == null) return null;
  var hour = int.tryParse(match.group(1) ?? '');
  final minute = int.tryParse(match.group(2) ?? '');
  if (hour == null || minute == null || minute < 0 || minute > 59) {
    return null;
  }
  final suffix = (match.group(3) ?? '').toUpperCase();
  if (suffix.isNotEmpty) {
    if (hour < 1 || hour > 12) return null;
    final isPm = suffix == 'م' || suffix == 'PM';
    hour = hour % 12 + (isPm ? 12 : 0);
  } else if (hour < 0 || hour > 23) {
    return null;
  }
  return '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
}

class QueueAddForm extends ConsumerStatefulWidget {
  const QueueAddForm({
    super.key,
    this.patientId = '',
    this.name = '',
    this.phone = '',
    this.notes = '',
    this.onCreated,
  });

  final String patientId;
  final String name;
  final String phone;
  final String notes;
  final ValueChanged<String>? onCreated;

  @override
  ConsumerState<QueueAddForm> createState() => _QueueAddFormState();
}

class _QueueAddFormState extends ConsumerState<QueueAddForm> {
  late String selectedId = widget.patientId;
  late final TextEditingController _nameCtl = TextEditingController(
    text: widget.name,
  );
  late final TextEditingController _phoneCtl = TextEditingController(
    text: widget.phone,
  );
  late final TextEditingController _notesCtl = TextEditingController(
    text: widget.notes,
  );
  final _timeCtl = TextEditingController();
  final _durationCtl = TextEditingController();
  bool _timeEditedManually = false;
  final _nameFocus = FocusNode();
  final _phoneFocus = FocusNode();
  final _notesFocus = FocusNode();
  String _status = 'new';
  int _added = 0;
  List<String> _recentNameCandidates = const [];

  @override
  void initState() {
    super.initState();
    // أظهر الورقة أولاً ثم حمّل اقتراحات الأسماء مرةً واحدةً؛ كانت
    // clinicOrderRows تُقرأ كاملةً في كل rebuild مع كل حرفٍ يُكتب.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final clinic = (ref.read(queueViewProvider).clinic ?? '').trim();
      final names = _recentNames(clinic);
      if (mounted) setState(() => _recentNameCandidates = names);
    });
  }

  @override
  void dispose() {
    _nameCtl.dispose();
    _phoneCtl.dispose();
    _notesCtl.dispose();
    _timeCtl.dispose();
    _durationCtl.dispose();
    _nameFocus.dispose();
    _phoneFocus.dispose();
    _notesFocus.dispose();
    super.dispose();
  }

  // م239 — ورقةٌ سفلية: كان التنبيهُ يظهر خلفَها. والإزاحةُ مدمجة.
  void _snack(String msg) =>
      showAppToast(context, msg, duration: const Duration(milliseconds: 1200));

  List<String> _recentNames(String clinic) {
    final repos = ref.read(reposProvider);
    final cfg = ref.read(appConfigProvider);
    final clinics = clinic.isNotEmpty
        ? <String>[clinic]
        : [for (final c in (cfg['clinics'] as List? ?? const [])) '$c'];
    return recentBookingNames(repos, clinics);
  }

  /// الحفظ — quickAdd القائمة حرفياً؛ يبقى النموذج مفتوحاً للتالي.
  void _save() {
    // م191/ب-٢ — الدور كان بلا أي صلاحية: أي موظفٍ يضيف ويلغي ويرتّب.
    if (!gateStaff(context, 'queue.manage')) return;
    // م212 — حارسُ العيادة المحميّة: الزرُّ الدائري يغيب على لوحتها،
    // لكن مسودةَ «حجز بالدور» (من بطاقة المريض) تفتح هذه الورقةَ
    // مباشرةً متجاوزةً الزر — فتُرفض هنا برسالةٍ واضحة بدل استثناءٍ
    // قبيح من حارس المستودع (م192).
    final cl = (ref.read(queueViewProvider).clinic ?? '').trim();
    if (cl.isNotEmpty && ref.read(readonlyClinicsProvider).contains(cl)) {
      _snack(kReadOnlyClinicTitle);
      return;
    }
    if (_nameCtl.text.trim().isEmpty) {
      _snack('الرجاء إدخال الاسم');
      _nameFocus.requestFocus();
      return;
    }
    final time = parseQueueClockInput(_timeCtl.text);
    if (time == null) {
      _snack('أدخل وقتاً صحيحاً حسب الإعداد (مثال: 3:30 م أو 15:30)');
      return;
    }
    final duration = int.tryParse(_durationCtl.text.trim());
    if (duration == null || duration < 1 || duration > 360) {
      _snack('أدخل مدة علاج من دقيقة إلى 360 دقيقة');
      return;
    }
    final notifier = ref.read(queueViewProvider.notifier);
    final added = notifier.quickAdd(
      patientId: selectedId,
      name: _nameCtl.text,
      phone: _phoneCtl.text,
      status: _status,
      notes: _notesCtl.text,
      estimatedTime: _timeEditedManually ? time : null,
      durationMin: duration,
    );
    if (added != null) {
      final bookingId = '${added['id'] ?? ''}';
      if (bookingId.isNotEmpty) widget.onCreated?.call(bookingId);
      final recentNames = _recentNames(cl);
      setState(() {
        _added++;
        _recentNameCandidates = recentNames;
        _timeEditedManually = false;
        _timeCtl.text = formatClockHm(notifier.nextEstimatedTime());
      });
      _snack('تمت الإضافة');
    }
    selectedId = '';
    _nameCtl.clear();
    _phoneCtl.clear();
    _notesCtl.clear();
    _nameFocus.requestFocus();
  }

  InputDecoration _dec(String hint) => InputDecoration(
    hintText: hint,
    isDense: true,
    filled: true,
    fillColor: GlassColors.of(context).surface2,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: GlassColors.of(context).line),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: GlassColors.of(context).line),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final cfg = ref.watch(appConfigProvider);
    applyDisplayPrefs(cfg);
    final view = ref.watch(queueViewProvider);
    final queue = ref.read(queueViewProvider.notifier);
    final recentNames = _recentNameCandidates;
    if (!_timeEditedManually) {
      _timeCtl.text = formatClockHm(queue.nextEstimatedTime());
    }
    if (_durationCtl.text.isEmpty) {
      _durationCtl.text = jsNumOr0(
        jsOr(cfg['queueSlotMin'], 15),
      ).toInt().clamp(1, 360).toString();
    }
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.medical_services_rounded,
                  size: 18,
                  color: GlassColors.of(context).goldDark,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    'إضافة حجز بالدور${view.clinic == null ? '' : ' — ${view.clinic}'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      color: (GlassColors.active(context)
                          ? GlassColors.of(context).brandText
                          : GlassColors.of(context).brand900),
                    ),
                  ),
                ),
                if (_added > 0)
                  Container(
                    key: const Key('queue-add-count'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: GlassColors.of(
                        context,
                      ).green.withValues(alpha: .12),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: GlassColors.of(
                          context,
                        ).green.withValues(alpha: .35),
                      ),
                    ),
                    child: Text(
                      'أُضيف $_added',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: GlassColors.of(context).green,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            // ── سلسلة Enter: الاسم ⇒ الهاتف ⇒ الملاحظات ⇒ حفظ ──
            RecentPatientNameField(
              fieldId: 'queue-add-name',
              controller: _nameCtl,
              focusNode: _nameFocus,
              autofocus: true,
              recentNames: recentNames,
              onChanged: (_) => selectedId = '',
              onSelected: (n) async {
                selectedId = '';
                final file = await chooseBookingFile(
                  context,
                  ref.read(reposProvider),
                  n,
                );
                if (!mounted) return;
                if (file == null) {
                  _nameCtl.clear();
                  _phoneCtl.clear();
                  return;
                }
                selectedId = file.id;
                _phoneCtl.text = file.phone;
                _phoneFocus.requestFocus();
              },
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => _phoneFocus.requestFocus(),
              style: const TextStyle(fontSize: 16),
              decoration: _dec('اسم المريض'),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('queue-add-phone'),
              controller: _phoneCtl,
              focusNode: _phoneFocus,
              keyboardType: TextInputType.phone,
              style: const TextStyle(fontSize: 16),
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => _notesFocus.requestFocus(),
              decoration: _dec('الهاتف (اختياري)'),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('queue-add-notes'),
              controller: _notesCtl,
              focusNode: _notesFocus,
              style: const TextStyle(fontSize: 16),
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _save(),
              decoration: _dec('ملاحظات (اختياري)'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('queue-add-time'),
                    controller: _timeCtl,
                    keyboardType: TextInputType.datetime,
                    textDirection: TextDirection.ltr,
                    onChanged: (_) => _timeEditedManually = true,
                    decoration: _dec(
                      k24Hour
                          ? 'الوقت المتوقع (HH:MM)'
                          : 'الوقت المتوقع (س:د ص/م)',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 112,
                  child: TextField(
                    key: const Key('queue-add-duration'),
                    controller: _durationCtl,
                    keyboardType: TextInputType.number,
                    textDirection: TextDirection.ltr,
                    decoration: _dec('المدة (دقيقة)'),
                  ),
                ),
              ],
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const Key('queue-add-time-picker'),
                onPressed: () async {
                  final parts = _timeCtl.text.split(':');
                  final h = parts.length == 2 ? int.tryParse(parts[0]) : null;
                  final m = parts.length == 2 ? int.tryParse(parts[1]) : null;
                  final initial =
                      h != null &&
                          m != null &&
                          h >= 0 &&
                          h < 24 &&
                          m >= 0 &&
                          m < 60
                      ? TimeOfDay(hour: h, minute: m)
                      : TimeOfDay.now();
                  final picked = await showTimePicker(
                    context: context,
                    initialTime: initial,
                    builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(
                        context,
                      ).copyWith(alwaysUse24HourFormat: k24Hour),
                      child: child!,
                    ),
                  );
                  if (picked == null || !mounted) return;
                  setState(() {
                    _timeEditedManually = true;
                    final hm =
                        '${picked.hour.toString().padLeft(2, '0')}:'
                        '${picked.minute.toString().padLeft(2, '0')}';
                    _timeCtl.text = formatClockHm(hm);
                  });
                },
                icon: const Icon(Icons.schedule_rounded, size: 16),
                label: const Text('اختيار الساعة'),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  key: const Key('queue-add-new'),
                  label: const Text('جديد'),
                  selected: _status == 'new',
                  selectedColor: GlassColors.of(context).brand600,
                  labelStyle: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: _status == 'new'
                        ? Colors.white
                        : GlassColors.of(context).ink,
                  ),
                  onSelected: (_) => setState(() => _status = 'new'),
                ),
                ChoiceChip(
                  key: const Key('queue-add-review'),
                  label: const Text('مراجعة'),
                  selected: _status == 'review',
                  selectedColor: GlassColors.of(context).brand600,
                  labelStyle: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: _status == 'review'
                        ? Colors.white
                        : GlassColors.of(context).ink,
                  ),
                  onSelected: (_) => setState(() => _status = 'review'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const Key('queue-add-go'),
                onPressed: _save,
                style: FilledButton.styleFrom(
                  backgroundColor: GlassColors.of(context).brand600,
                  padding: const EdgeInsets.symmetric(vertical: 11),
                ),
                icon: const Icon(Icons.check_rounded, size: 17),
                label: const Text(
                  'إضافة ومتابعة',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Enter ينقلك للحقل التالي — وآخر Enter يحفظ ويبقي '
                'النموذج مفتوحاً للمريض التالي.',
                style: TextStyle(
                  fontSize: 10.5,
                  color: GlassColors.of(context).mut2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
