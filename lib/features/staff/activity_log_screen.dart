/// م120 — «سجل النشاط»: شاشة سجل التدقيق للإدارة حصراً (المرحلة 3).
///
///  تقرأ قيود `audit_events` — قيودٌ **تُضاف ولا تُعدَّل ولا تُحذف**
///  (سياسة الجدول محلياً وخادمياً إدراجٌ فقط) — بفلاتر: الموظف (ختم
///  `by` الذي تضيفه recordAudit تلقائياً من الجلسة)، فئة العملية،
///  والمدى الزمني. القيم العربية في detail محجوبة أصلاً بحاجب PHI،
///  فالعرض يبني ملخصاً من الحقول الناجية (المبالغ، أسماء الدخول، النوع).
library;

import '../../core/theme/phone_glass_theme.dart';

import 'dart:convert' show jsonDecode;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/display_prefs.dart' show appDigits, formatClockHm;
import '../../data/audit/audit_trail.dart' show auditPage;
import 'staff_session.dart' show currentStaffProvider, staffIsAdmin;
import 'staff_store.dart';

/// فئات الفلترة — بادئات أفعال سجل التدقيق.
const List<({String id, String label, List<String> prefixes})>
    kAuditCategories = [
  (id: 'all', label: 'كل العمليات', prefixes: []),
  (id: 'auth', label: 'الدخول والحسابات', prefixes: ['staff.', 'auth.']),
  (id: 'sign', label: 'توقيعات الإدارة', prefixes: ['admin.sign']),
  (
    id: 'records',
    label: 'السجلات والزيارات',
    prefixes: ['record.', 'edit.record', 'delete.record']
  ),
  (
    id: 'debts',
    label: 'الديون والأقساط',
    prefixes: ['debt.']
  ),
  (
    id: 'money',
    label: 'المصروفات والسحوبات',
    prefixes: ['expense.', 'salary.', 'employee.']
  ),
  (id: 'day', label: 'قفل اليوم والورديات', prefixes: ['day.', 'shift.']),
  (id: 'export', label: 'الطباعة والتصدير', prefixes: ['export.']),
  (id: 'patient', label: 'المرضى والأشعة', prefixes: ['patient.', 'xray.', 'history.']),
  (id: 'appointments', label: 'المواعيد والدور', prefixes: ['appointment.', 'queue.']),
  (id:'changes',label:'تغييرات البيانات والإعدادات',prefixes:['row.','config.','plan.']),
  (id: 'recovery', label: 'الاستعادة والصيانة', prefixes: ['trash.', 'health.']),
  (id: 'view', label: 'الاطّلاع', prefixes: ['view.']),
];

/// تسمية عربية لفعل التدقيق.
String auditActionLabel(String a) => switch (a) {
      'config.edit' => 'تعديل الإعدادات',
      'plan.edit' => 'تعديل خطة علاج',
      'plan.delete' => 'حذف مرحلة علاج',
      'row.records.add' => 'إضافة قيد في الزيارات',
      'row.records.edit' => 'تعديل قيد في الزيارات',
      'row.records.delete' => 'حذف قيد في الزيارات',
      'row.debts.add' => 'إضافة قيد في الديون',
      'row.debts.edit' => 'تعديل قيد في الديون',
      'row.debts.delete' => 'حذف قيد في الديون',
      'row.prosthetics.add' => 'إضافة قيد في التركيبات',
      'row.prosthetics.edit' => 'تعديل قيد في التركيبات',
      'row.prosthetics.delete' => 'حذف قيد في التركيبات',
      'row.expenses.add' => 'إضافة قيد في المصاريف',
      'row.expenses.edit' => 'تعديل قيد في المصاريف',
      'row.expenses.delete' => 'حذف قيد في المصاريف',
      'row.employees.add' => 'إضافة قيد في الموظفين',
      'row.employees.edit' => 'تعديل قيد في الموظفين',
      'row.employees.delete' => 'حذف قيد في الموظفين',
      'staff.setup' => 'تأسيس حساب الإدارة',
      'staff.login' => 'دخول موظف',
      'staff.login.fail' => 'محاولة دخول فاشلة',
      'staff.switch' => 'تبديل مستخدم',
      'staff.logout' => 'خروج موظف',
      'staff.add' => 'إضافة موظف',
      'staff.edit' => 'تعديل موظف/صلاحيات',
      'admin.sign' => 'توقيع إدارة',
      'admin.sign.fail' => 'توقيع إدارة فاشل',
      'expense.add' => 'إضافة مصروف',
      'expense.edit' => 'تعديل مصروف',
      'expense.delete' => 'حذف مصروف',
      'salary.withdraw' => 'سحب راتب',
      'salary.withdraw.delete' => 'حذف سحب راتب',
      'employee.add' => 'إضافة موظف رواتب',
      'employee.edit' => 'تعديل موظف رواتب',
      'employee.delete' => 'حذف موظف رواتب',
      'shift.report' => 'تقرير تسليم وردية',
      'day.close' => 'قفل اليوم',
      'day.reopen' => 'إعادة فتح اليوم',
      'record.add' => 'إضافة سجل',
      'record.edit' => 'تعديل سجل',
      'record.replace' => 'تعديل سجل (استبدال)',
      'record.editReplace' => 'تعديل سجل (استبدال)',
      'record.void' => 'إلغاء سجل',
      'debt.pay' => 'سداد قسط دين',
      'debt.edit' => 'تعديل دين',
      'debt.forgive' => 'مسامحة دين',
      'debt.void' => 'إلغاء/حذف دين أو قسط',
      'debt.cancelInstallment' => 'إلغاء دفعة دين',
      'edit.record' => 'تعديل سجل',
      'delete.record' => 'حذف سجل',
      'export.pdf' => 'طباعة/تصدير PDF',
      'view.patient' => 'فتح ملف مريض',
      'view.xray' => 'عرض صورة أشعة',
      'patient.add' => 'إضافة ملف مريض',
      'patient.edit' => 'تعديل ملف مريض',
      'patient.delete' => 'حذف ملف مريض',
      'history.link' => 'ربط سجل سابق بملف مريض',
      'history.undo' => 'التراجع عن ربط سجل سابق',
      'appointment.add' => 'إضافة موعد',
      'appointment.edit' => 'تعديل موعد',
      'appointment.delete' => 'حذف موعد',
      'queue.add' => 'إضافة إلى الدور',
      'queue.edit' => 'تعديل الدور',
      'queue.delete' => 'حذف من الدور',
      'xray.add' => 'إضافة صورة أشعة',
      'xray.edit' => 'تعديل صورة أشعة',
      'xray.delete' => 'حذف صورة أشعة',
      'record.note' => 'تعديل ملاحظة',
      'trash.restore' => 'استعادة قيد محذوف',
      'health.sessions' => 'إنهاء الجلسات الأخرى',
      'health.repair' => 'إعادة بناء فهارس العرض',
      'health.retry' => 'إعادة إرسال العمليات المتعثرة',
      'auth.login' => 'دخول الحساب',
      'auth.logout' => 'خروج الحساب',
      'auth.unlock' => 'فتح القفل',
      'auth.account_switch' => 'تبديل الحساب',
      _ => a,
    };

class ActivityLogScreen extends ConsumerStatefulWidget {
  const ActivityLogScreen({super.key});

  @override
  ConsumerState<ActivityLogScreen> createState() =>
      _ActivityLogScreenState();
}

class _ActivityLogScreenState extends ConsumerState<ActivityLogScreen> {
  static const _pageSize = 100;
  int _page = 0;
  late final int epoch;
  @override
  void initState() {
    super.initState();
    epoch = ref.read(accountEpochProvider);
  }

  String staffFilter = ''; // '' = الكل (اسم دخول)
  String catFilter = 'all';
  int daysBack = 7; // 1 اليوم، 7 أسبوع، 30 شهر، 0 الكل

  @override
  Widget build(BuildContext context) {
    final operator = ref.watch(currentStaffProvider);
    if (epoch != ref.watch(accountEpochProvider) ||
        (operator != null && !staffIsAdmin(operator)) ||
        (ref.watch(cloudConfigProvider) != null &&
          (ref.watch(authProvider) is! SignedIn ||
            ref.watch(membershipProvider).locked ||
            ref.watch(membershipProvider).membership?.isOwner != true))) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('متاح للإدارة فقط')));
    }
    final repos = ref.watch(reposProvider);
    final staff = StaffStore(repos.settings).listAll();
    final nameOf = {for (final u in staff) '${u['username']}': '${u['name']}'};

    final now = DateTime.now();
    final since = daysBack == 0 ? 0 : DateTime(now.year, now.month, now.day - daysBack + 1).millisecondsSinceEpoch;
    final cat = kAuditCategories.firstWhere((c) => c.id == catFilter);
    final rows = auditPage(repos.db, since: since, prefixes: cat.prefixes,
        staff: staffFilter, limit: _pageSize + 1, offset: _page * _pageSize);
    final filtered = <Map<String, Object?>>[];
    for (final r in rows.take(_pageSize)) {
      Map<String, Object?> detail = const {};
      final dRaw = r['detail'];
      if (dRaw is String && dRaw.isNotEmpty) {
        try {
          final d = jsonDecode(dRaw);
          if (d is Map) detail = Map<String, Object?>.from(d);
        } catch (_) {
          /* قيد قديم بغير JSON */
        }
      }
      filtered.add({...Map<String, Object?>.from(r), '_detail': detail});
    }

    return Scaffold(
      backgroundColor: GlassColors.of(context).paper,
      appBar: AppBar(
        title: const Text('سجل النشاط'),
        backgroundColor: GlassColors.of(context).brand,
        foregroundColor: GlassColors.of(context).goldLight,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            children: [
              // ── الفلاتر ──
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            key: const Key('act-staff-filter'),
                            isExpanded: true,
                            initialValue: staffFilter,
                            decoration: const InputDecoration(
                              labelText: 'الموظف',
                            ),
                            items: [
                              const DropdownMenuItem(
                                value: '',
                                child: Text('كل الموظفين'),
                              ),
                              for (final u in staff)
                                DropdownMenuItem(
                                  value: '${u['username']}',
                                  child: Text(
                                    '${u['name']}',
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                            ],
                            onChanged: (v) =>
                                setState(() { staffFilter = v ?? ''; _page = 0; }),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            key: const Key('act-cat-filter'),
                            isExpanded: true,
                            initialValue: catFilter,
                            decoration: const InputDecoration(
                              labelText: 'العملية',
                            ),
                            items: [
                              for (final c in kAuditCategories)
                                DropdownMenuItem(
                                  value: c.id,
                                  child: Text(
                                    c.label,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                            ],
                            onChanged: (v) =>
                                setState(() { catFilter = v ?? 'all'; _page = 0; }),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<int>(
                      key: const Key('act-range'),
                      style: SegmentedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        textStyle: const TextStyle(fontSize: 11.5),
                      ),
                      segments: const [
                        ButtonSegment(value: 1, label: Text('اليوم')),
                        ButtonSegment(value: 7, label: Text('أسبوع')),
                        ButtonSegment(value: 30, label: Text('شهر')),
                        ButtonSegment(value: 0, label: Text('الكل')),
                      ],
                      selected: {daysBack},
                      onSelectionChanged: (v) =>
                          setState(() { daysBack = v.first; _page = 0; }),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Row(
                  children: [
                    Icon(
                      Icons.verified_user_rounded,
                      size: 13,
                      color: GlassColors.of(context).mut2,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        'على هذا الجهاز · الصفحة ${_page + 1} · '
                        '${appDigits('${filtered.length}')} قيد',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: GlassColors.of(context).mut2,
                        ),
                      ),
                    ),
                    if (_page > 0)
                      IconButton(tooltip: 'الأحدث', icon: const Icon(Icons.arrow_back), onPressed: () => setState(() => _page--)),
                    if (rows.length > _pageSize)
                      IconButton(tooltip: 'الأقدم', icon: const Icon(Icons.arrow_forward), onPressed: () => setState(() => _page++)),
                  ],
                ),
              ),
              // ── القائمة ──
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Text(
                          'لا قيود مطابقة للفلاتر',
                          style: TextStyle(
                            fontSize: 13,
                            color: GlassColors.of(context).mut,
                          ),
                        ),
                      )
                    : ListView.builder(
                        key: ValueKey((_page, daysBack, catFilter, staffFilter)),
                        padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                        itemCount: filtered.length,
                        itemBuilder: (_, i) => _entry(filtered[i], nameOf),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _entry(Map<String, Object?> r, Map<String, String> nameOf) {
    final action = '${r['action'] ?? ''}';
    final detail = r['_detail'] as Map<String, Object?>? ?? const {};
    final by = '${detail['by'] ?? ''}';
    final byName = by.isEmpty ? '' : (nameOf[by] ?? by);
    final at = (r['at'] as num?)?.toInt() ?? 0;
    final dt = DateTime.fromMillisecondsSinceEpoch(at);
    final date =
        '${dt.year}-${'${dt.month}'.padLeft(2, '0')}-${'${dt.day}'.padLeft(2, '0')}';
    final destructive =
        action.contains('delete') ||
        action.contains('void') ||
        action.contains('cancel') ||
        action.contains('fail') ||
        action == 'day.reopen';
    // ملخص الحقول الناجية من حاجب PHI (المبالغ، أسماء الدخول، الأنواع).
    final bits = <String>[];
    final amount = detail['amount'];
    if (amount is num) bits.add('المبلغ ${appDigits('$amount')}');
    final admin = '${detail['admin'] ?? ''}';
    if (admin.isNotEmpty) {
      bits.add('بتوقيع: ${nameOf[admin] ?? admin}');
    }
    final username = '${detail['username'] ?? ''}';
    if (username.isNotEmpty && username != by) bits.add('الحساب: $username');
    final cat = '${detail['category'] ?? ''}';
    if (cat.isNotEmpty && !cat.contains('<')) bits.add(cat);

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GlassColors.of(context).line),
      ),
      child: Row(
        children: [
          Icon(
            destructive ? Icons.warning_amber_rounded : Icons.history_rounded,
            size: 18,
            color: destructive
                ? GlassColors.of(context).red
                : GlassColors.of(context).goldDark,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  auditActionLabel(action),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: destructive
                        ? GlassColors.of(context).red
                        : GlassColors.of(context).brandText,
                  ),
                ),
                if (byName.isNotEmpty || bits.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      [
                        if (byName.isNotEmpty) 'الموظف: $byName',
                        ...bits,
                      ].join(' • '),
                      style: TextStyle(
                        fontSize: 11,
                        color: GlassColors.of(context).mut,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                formatClockHm('${dt.hour}:${dt.minute}'),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: GlassColors.of(context).brandText,
                ),
              ),
              Text(
                appDigits(date),
                style: TextStyle(
                  fontSize: 10,
                  color: GlassColors.of(context).mut2,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
