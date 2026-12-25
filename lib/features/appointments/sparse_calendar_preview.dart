/// Read-only shared calendar path for a sparse owner session. Never consults
/// or fills the canonical appointment table; legacy editors remain disabled.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/utils/week_start.dart';
import '../../data/cloud/scoped_calendar_page.dart';
import '../../data/cloud/exact_configured_clinics.dart';
import 'owner_clinic_read_preview.dart';
import '../../data/cloud/supabase_range_fetch.dart';
import '../../data/cloud/supabase_transport.dart';
import 'appt_lifecycle.dart' show apptStatusLabel;

final scopedCalendarTransportProvider = Provider.autoDispose<ScopedCalendarTransport?>((ref) {
  final t = ref.watch(transportProvider);
  if (t is ScopedCalendarTransport) return t as ScopedCalendarTransport;
  if (t is SupabaseTransport) {
    final range = SupabaseEntityRangeFetch(t);
    ref.onDispose(range.close);
    return range;
  }
  return null;
});

typedef _CalendarKey = ({String owner, String clinic, int epoch,
    String clinicScope, bool multiClinic,
    String from, String to, CalendarCursor? after});

final _calendarPageProvider = FutureProvider.autoDispose.family<ScopedCalendarPage, _CalendarKey>((ref, key) async {
  final transport = ref.watch(scopedCalendarTransportProvider);
  final db = ref.watch(localDbProvider);
  final epoch = ref.watch(accountEpochProvider);
  final clinics = exactConfiguredClinics(ref.watch(appConfigProvider));
  if (!ref.watch(scopedCalendarReaderEnabledProvider) || !ref.watch(onlineProvider) ||
      epoch != key.epoch || db.getOwnerUid() != key.owner || transport == null ||
      clinics == null || !clinics.contains(key.clinic) ||
      !ref.watch(clinicsProvider).contains(key.clinic) ||
      exactConfiguredClinicKey(clinics) != key.clinicScope ||
      (clinics.length > 1) != key.multiClinic) {
    throw StateError('Calendar scope unavailable');
  }
  final request = ScopedCalendarRequest(owner: key.owner, clinic: key.clinic,
      from: key.from, to: key.to, after: key.after, multiClinic: key.multiClinic);
  final page = await transport.fetchScopedCalendarPage(request);
  if (!ref.mounted || ref.read(accountEpochProvider) != epoch ||
      !ref.read(scopedCalendarReaderEnabledProvider) || !ref.read(onlineProvider) ||
      !identical(ref.read(localDbProvider), db) ||
      !identical(ref.read(scopedCalendarTransportProvider), transport) ||
      db.getOwnerUid() != key.owner ||
      !ref.read(clinicsProvider).contains(key.clinic) ||
      exactConfiguredClinics(ref.read(appConfigProvider)) == null ||
      exactConfiguredClinicKey(exactConfiguredClinics(ref.read(appConfigProvider))!) != key.clinicScope) {
    throw StateError('Calendar scope changed');
  }
  return page;
});

class SparseCalendarPreview extends ConsumerWidget {
  const SparseCalendarPreview({super.key, this.initialDay});
  final String? initialDay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(appConfigProvider);
    final clinics = exactConfiguredClinics(config);
    final owner = ref.watch(localDbProvider).getOwnerUid();
    final epoch = ref.watch(accountEpochProvider);
    final startWeekday = weekStartWeekdayOf(config);
    if (owner == null || owner.isEmpty || clinics == null ||
        !ref.watch(scopedCalendarReaderEnabledProvider)) {
      return const Center(child: Text('المواعيد السحابية غير متاحة لهذا الحساب'));
    }
    final allowed = [
      for (final clinic in clinics)
        if (ref.watch(clinicsProvider).contains(clinic)) clinic,
    ];
    if (allowed.isEmpty) {
      return const Center(child: Text('لا توجد عيادات مسموحة لعرض المواعيد'));
    }
    final scope = exactConfiguredClinicKey(clinics);
    if (clinics.length == 1) {
      return _SparseCalendarWeek(
        key: ValueKey((owner, clinics.single, epoch, initialDay, startWeekday, scope)),
        owner: owner, clinic: clinics.single, epoch: epoch, clinicScope: scope,
        multiClinic: false, initialDay: initialDay, startWeekday: startWeekday,
      );
    }
    // No first-clinic default for a multi-clinic account. The explicit
    // selection is local to this exact account/config/route lifetime.
    return _CalendarClinicPicker(
      key: ValueKey((owner, epoch, scope, exactConfiguredClinicKey(allowed), initialDay, startWeekday)),
      owner: owner, clinics: allowed, clinicScope: scope, epoch: epoch,
      initialDay: initialDay, startWeekday: startWeekday,
    );
  }
}

class _CalendarClinicPicker extends StatefulWidget {
  const _CalendarClinicPicker({super.key, required this.owner,
    required this.clinics, required this.clinicScope, required this.epoch,
    required this.startWeekday, this.initialDay});
  final String owner, clinicScope;
  final List<String> clinics;
  final int epoch, startWeekday;
  final String? initialDay;
  @override
  State<_CalendarClinicPicker> createState() => _CalendarClinicPickerState();
}

class _CalendarClinicPickerState extends State<_CalendarClinicPicker> {
  String? _selected;
  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: Column(children: [
      Padding(
        padding: const EdgeInsets.all(8),
        child: DropdownButton<String>(
          key: const Key('sparse-calendar-clinic-selector'),
          value: _selected,
          hint: const Text('اختر عيادة لعرض مواعيدها'),
          isExpanded: true,
          items: [
            for (final clinic in widget.clinics)
              DropdownMenuItem(value: clinic,
                child: Text(clinic, key: ValueKey(('calendar-clinic', clinic)))),
          ],
          onChanged: (value) => setState(() => _selected = value),
        ),
      ),
      Expanded(child: _selected == null
        ? const Center(child: Text('اختر عيادة محددة؛ لا يتم جلب المواعيد لكل العيادات',
            key: Key('sparse-calendar-choose-clinic')))
        : _SparseCalendarWeek(
            key: ValueKey(_selected), owner: widget.owner, clinic: _selected!,
            epoch: widget.epoch, clinicScope: widget.clinicScope, multiClinic: true,
            initialDay: widget.initialDay, startWeekday: widget.startWeekday,
          )),
    ]),
  );
}

class _SparseCalendarWeek extends ConsumerStatefulWidget {
  const _SparseCalendarWeek({super.key, required this.owner, required this.clinic,
    required this.epoch, required this.startWeekday, required this.clinicScope,
    required this.multiClinic, this.initialDay});
  final String owner, clinic, clinicScope;
  final bool multiClinic;
  final int epoch, startWeekday;
  final String? initialDay;
  @override
  ConsumerState<_SparseCalendarWeek> createState() => _SparseCalendarWeekState();
}

class _SparseCalendarWeekState extends ConsumerState<_SparseCalendarWeek> {
  late String _week;
  final _positions = <CalendarCursor?>[null];

  @override
  void initState() {
    super.initState();
    final today = DateTime.tryParse(widget.initialDay ?? '') ?? DateTime.now();
    _week = weekStartYmd(calendarDate(today), startWeekday: widget.startWeekday);
  }

  void _go(String date) => setState(() {
    _week = weekStartYmd(date, startWeekday: widget.startWeekday);
    _positions..clear()..add(null);
  });

  @override
  Widget build(BuildContext context) {
    final online = ref.watch(onlineProvider);
    final key = (owner: widget.owner, clinic: widget.clinic, epoch: widget.epoch,
        clinicScope: widget.clinicScope, multiClinic: widget.multiClinic,
        from: _week, to: addDaysYmd(_week, 7), after: _positions.last);
    final data = online ? ref.watch(_calendarPageProvider(key)) : null;
    return Directionality(textDirection: TextDirection.rtl, child: Column(
      key: const Key('sparse-calendar-preview'), children: [
      Padding(padding: const EdgeInsets.all(8), child: Text(
        '${widget.clinic} | المواعيد المؤكدة من الخادم',
        style: Theme.of(context).textTheme.titleMedium)),
      const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text(
        'عرض فقط؛ لا يشمل المواعيد القديمة غير المنسوبة أو التغييرات المحلية. '
        'للتعديل افتح ملف المريض.')),
      Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
        IconButton(tooltip: 'الأسبوع السابق', onPressed: () => _go(addDaysYmd(_week,-7)),
          icon: const Icon(Icons.chevron_left)),
        Text('$_week – ${addDaysYmd(_week,6)}'),
        IconButton(tooltip: 'الأسبوع التالي', onPressed: () => _go(addDaysYmd(_week,7)),
          icon: const Icon(Icons.chevron_right)),
        TextButton(onPressed: () => _go(calendarDate(DateTime.now())), child: const Text('اليوم')),
        IconButton(tooltip: 'انتقل إلى تاريخ', icon: const Icon(Icons.calendar_month),
          onPressed: () async {
            final selected = await showDatePicker(context: context,
              initialDate: DateTime.parse(_week), firstDate: DateTime(1900),
              lastDate: DateTime(9998));
            if (mounted && selected != null) _go(calendarDate(selected));
          }),
      ]),
      Expanded(child: !online
        ? const Center(child: Text('لا يوجد اتصال بالإنترنت؛ لا يمكن تأكيد المواعيد'))
        : data!.when(
          skipLoadingOnRefresh: false,
          loading: () => ListView(children: [for (var i=0;i<5;i++)
            const Padding(padding: EdgeInsets.all(6), child: Card(child: SizedBox(height: 54)))]),
          error: (_, _) => Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('تعذّر تحميل المواعيد المؤكدة'),
            TextButton(onPressed: () => ref.invalidate(_calendarPageProvider(key)),
              child: const Text('إعادة المحاولة')),
          ])),
          data: (page) => Column(children: [
            Expanded(child: page.rows.isEmpty
                ? const Center(child: Text('لا توجد مواعيد مؤكدة في هذه الصفحة'))
                : ListView.builder(itemCount: page.rows.length, itemBuilder: (context, index) {
                  final row = page.rows[index];
                  return Card(child: ListTile(
                    title: Text(row.name ?? 'موعد'),
                    subtitle: Text('${row.date} ${row.time ?? ''} · ${row.service ?? ''}'),
                    trailing: Text(apptStatusLabel(row.status)),
                  ));
                })),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              TextButton(onPressed: _positions.length > 1 ? () => setState(() => _positions.removeLast()) : null,
                  child: const Text('الصفحة السابقة')),
              TextButton(onPressed: page.next == null ? null : () => setState(() => _positions.add(page.next)),
                  child: const Text('الصفحة التالية (20)')),
            ]),
          ]),
        )),
    ]));
  }
}
