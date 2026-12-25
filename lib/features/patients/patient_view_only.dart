import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/cloud/supabase_transport.dart' show SupabaseTransport;
import '../../data/sync/context.dart';
import '../../data/sync/transport.dart' show PatientSearchCancellation;
import '../../widgets/app_skeleton.dart';
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin;
import 'audit_trail.dart';
import 'clinic_scope.dart' show medicalScopedKey, phoneDigits;
import 'treatment_plan_store.dart';

/// Temporary exact-ID view for an online owner. No sync cursor, SQLite merge
/// or history freshness marker is advanced by these reads.
class PatientViewOnly extends ConsumerStatefulWidget {
  const PatientViewOnly({
    super.key,
    required this.patientId,
    required this.clinic,
    required this.owner,
    required this.source,
    required this.transport,
  });
  final String patientId, clinic, owner;
  final SyncContext source;
  final SupabaseTransport transport;

  @override
  ConsumerState<PatientViewOnly> createState() => _PatientViewOnlyState();
}

class _Section {
  final rows = <String, Map>{};
  int? txid;
  String? after;
  bool more = true, failed = false, loaded = false;
  PatientSearchCancellation? flight;
}

class _PatientViewOnlyState extends ConsumerState<PatientViewOnly> {
  static const labels = {
    'records': 'الزيارات',
    'prosthetics': 'التركيبات',
    'debts': 'الديون',
    'appointments': 'المواعيد',
    'xrays': 'الأشعة',
    'plan': 'خطة العلاج',
    'medical': 'المعلومات الطبية',
  };
  final pages = <String, _Section>{};
  final basic = _Section();
  String? selected;
  Map? summary;

  bool get valid {
    if (!mounted ||
        widget.source.isStaleEpoch ||
        !identical(ref.read(syncContextProvider), widget.source) ||
        widget.source.db.getOwnerUid() != widget.owner ||
        (ref.read(currentStaffProvider) != null && !staffIsAdmin(ref.read(currentStaffProvider)))) {
      return false;
    }
    final actor = ref.read(authProvider);
    final member = ref.read(membershipProvider);
    return actor is SignedIn &&
        actor.user.uid == widget.owner &&
        member.isOwner &&
        !member.revoked &&
        !member.leaseExpired;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!valid) return;
      recordAudit(
        widget.source.db,
        action: AuditAction.viewPatient,
        entity: 'patients',
        entityId: widget.patientId,
      );
      unawaited(load(null));
    });
  }

  void cancel(_Section page) {
    page.flight?.cancel();
    page.flight = null;
  }

  @override
  void dispose() {
    cancel(basic);
    for (final p in pages.values) {
      cancel(p);
    }
    super.dispose();
  }

  Future<void> load(String? section) async {
    if (!valid) return;
    final page = section == null
        ? basic
        : pages.putIfAbsent(section, _Section.new);
    if (page.flight != null || !page.more) return;
    final signal = PatientSearchCancellation();
    setState(() {
      page.flight = signal;
      page.failed = false;
    });
    bool current() =>
        !signal.isCancelled && identical(page.flight, signal) && valid;
    try {
      final result = await widget.transport.patientView(
        id: widget.patientId,
        clinic: widget.clinic,
        section: section,
        cancel: signal,
        txid: page.txid,
        afterId: page.after,
      );
      if (!current()) return;
      if (section == null) {
        if (result['actor'] != widget.owner ||
            result['tenant'] != widget.owner ||
            result['basic']?['id'] != widget.patientId ||
            result['version'] != 1) {
          throw const FormatException();
        }
        summary = result;
        page.more = false;
      } else {
        final rows = result['rows'] as List;
        final more = result['has_more'] as bool;
        if (rows.length > 20 || result['section'] != section) {
          throw const FormatException();
        }
        final batch = <String, Map>{};
        for (final r in rows) {
          final payload = r['payload'] as Map;
          if (r['entity'] != section ||
              r['clinic_id'] != widget.clinic ||
              r['user_id'] != widget.owner ||
              payload['patient_id']?.toString().trim() != widget.patientId) {
            throw const FormatException();
          }
          if (r['_deleted'] is! bool || r['id'] is! String) {
            throw const FormatException();
          }
          if (r['_deleted'] == false) batch[r['id'] as String] = payload;
        }
        if (more) {
          final next = result['next'] as Map;
          final id = next['id'] as String;
          final txid = next['txid'] as int;
          if (rows.isEmpty ||
              rows.last['id'] != id ||
              rows.last['txid'] != txid ||
              (txid == page.txid && id == page.after)) {
            throw const FormatException();
          }
          page.after = id;
          page.txid = txid;
        }
        page.rows.addAll(batch);
        page.more = more;
      }
      page.loaded = true;
    } catch (_) {
      if (current()) page.failed = true;
    } finally {
      if (current()) setState(() => page.flight = null);
    }
  }

  void choose(String key) {
    if (selected == key) return;
    if (pages[selected] case final previous?) cancel(previous);
    setState(() => selected = key);
    if (key=='plan'||key=='medical')return;
    if (pages[key]?.loaded != true) unawaited(load(key));
  }

  Widget _localSection(Map basic) {
    final name='${basic['name']??''}'.trim();
    final phone=phoneDigits(basic['phone']);
    if(ref.watch(initialDataPendingProvider)){
      return const AppSkeleton(variant:AppSkeletonVariant.patientCard,itemCount:2);
    }
    if(name.isEmpty || phone.isEmpty){
      return const Text('لا يمكن تأكيد ارتباط هذه البيانات بالملف دون اسم ورقم هاتف.');
    }
    ref.watch(configRevProvider);
    if(selected=='plan'){
      final stages=TreatmentPlanStore(widget.source.repos.settings)
          .preview(name,widget.clinic,phone:phone,exactOnly:true);
      if(stages.isEmpty)return const Text('لا توجد مراحل محفوظة لهذه الهوية على الجهاز');
      return Column(children:[for(final stage in stages)
        ListTile(leading:Icon(stage.done?Icons.check_circle_outline:Icons.circle_outlined),
          title:Text(stage.desc),subtitle:stage.doneDate.isEmpty?null:Text(stage.doneDate))]);
    }
    final medical=ref.watch(appConfigProvider)['patientMedical'];
    final data=medical is Map ? medical[medicalScopedKey(name,widget.clinic,phone)]:null;
    if(data is! Map)return const Text('لا توجد معلومات طبية محفوظة لهذه الهوية على الجهاز');
    return Column(children:[
      for(final field in const {'age':'العمر','gender':'الجنس','conditions':'الحالات الطبية','diagnosis':'التشخيص','notes':'ملاحظات'}.entries)
        if(data[field.key]!=null && data[field.key].toString().trim().isNotEmpty)
          ListTile(title:Text(field.value),subtitle:Text(data[field.key] is List ?
              (data[field.key] as List).join('، ') : data[field.key].toString())),
    ]);
  }

  Widget control(_Section page, String? key) {
    if (page.failed) {
      return TextButton.icon(
        icon: const Icon(Icons.refresh),
        label: const Text('إعادة تحميل'),
        onPressed: () => load(key),
      );
    }
    if (page.flight != null || !page.loaded) {
      return const AppSkeleton(
        variant: AppSkeletonVariant.patientCard,
        itemCount: 2,
      );
    }
    if (page.more) {
      return TextButton(
        onPressed: () => load(key),
        child: const Text('تحميل المزيد'),
      );
    }
    if (page.rows.isEmpty) {
      return const Center(child: Text('لا توجد سجلات مرتبطة بهذا المعرّف'));
    }
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(authProvider);
    ref.watch(syncContextProvider);
    ref.watch(currentStaffProvider);
    ref.watch(membershipProvider);
    if (!valid) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('انتهت صلاحية العرض')),
      );
    }
    final details = summary?['basic'] as Map?;
    final page = pages[selected];
    return Scaffold(
      appBar: AppBar(title: Text('${details?['name'] ?? 'ملف المريض'}')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (details == null)
              control(basic, null)
            else ...[
              Card(
                child: ListTile(
                  title: Text('رقم الملف  ${details['file_code'] ?? '—'}'),
                  subtitle: Text('${details['phone'] ?? '—'}'),
                  trailing: Text(widget.clinic),
                ),
              ),
              const Text(
                'للاطلاع فقط. قد توجد سجلات قديمة غير مرتبطة بمعرّف الملف.',
              ),
              Wrap(
                spacing: 6,
                children: [
                  for (final e in labels.entries)
                    ChoiceChip(
                      label: Text(e.value),
                      selected: selected == e.key,
                      onSelected: (_) => choose(e.key),
                    ),
                ],
              ),
              if(selected=='medical'||selected=='plan') _localSection(details),
              if (page != null) ...[
                Text('المحمّل  ${page.rows.length}'),
                for (final row in page.rows.values)
                  Card(
                    child: ListTile(
                      title: Text(
                        '${row['service'] ?? row['prosType'] ?? row['type'] ?? row['name'] ?? labels[selected]}',
                      ),
                      subtitle: Text(
                        '${row['date'] ?? row['created_at'] ?? ''}  ${row['time'] ?? row['status'] ?? ''}',
                      ),
                    ),
                  ),
                control(page, selected),
              ],
              OutlinedButton.icon(
                onPressed: ref.watch(initialDataPendingProvider) ? null : () => Navigator.pop(context, true),
                icon: const Icon(Icons.edit_outlined),
                label: const Text('فتح الملف الكامل للتعديل'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
