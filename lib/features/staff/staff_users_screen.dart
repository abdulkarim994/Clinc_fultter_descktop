/// م118 — إدارة المستخدمين والصلاحيات (للإدارة حصراً — المرحلة 1).
///
///  قائمة الموظفين ببطاقاتٍ (الاسم، اسم الدخول، الدور، الوردية، الحالة)
///  وإضافة/تعديل بورقةٍ سفلية: البيانات، الدور، الوردية، تعيين/إعادة
///  تعيين كلمة المرور، مفاتيح الصلاحيات (بقالب «موظف استعلامات» جاهز)،
///  والإيقاف بدل الحذف. كل فعلٍ يُسجَّل في سجل التدقيق.
library;

import '../../core/theme/phone_glass_theme.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../app/providers.dart';
import '../../data/audit/audit_trail.dart' show recordAudit;
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../desktop/widgets/desktop_dialogs.dart' show showDesktopDialog;
import 'staff_session.dart';
import 'staff_store.dart';
// م-عزل (ج) — ربط الموظف بعياداته.
import 'staff_clinics.dart';
// م209 — عرضُ موظف الرواتب المرتبط (قراءةً فقط؛ الربطُ يُدار من ورقة
// الرواتب وحدها فلا يفترق سطحا تحريرٍ على حقلٍ واحد).
import 'staff_employee_link.dart' show StaffEmployeeLink;
import 'activity_log_screen.dart' show ActivityLogScreen;

/// نبضة إعادة قراءة بعد كل تعديل.
final _staffRevProvider = StateProvider<int>((ref) => 0);

class StaffUsersScreen extends ConsumerWidget {
  const StaffUsersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(_staffRevProvider);
    final store = StaffStore(ref.watch(reposProvider).settings);
    final users = store.listAll();
    return Scaffold(
      backgroundColor: GlassColors.of(context).paper,
      appBar: AppBar(
        title: const Text('المستخدمون والصلاحيات'),
        backgroundColor: GlassColors.of(context).brand,
        foregroundColor: GlassColors.of(context).goldLight,
        actions: [
          // م120 — سجل النشاط: من فعل ماذا ومتى.
          IconButton(
            key: const Key('staff-activity'),
            tooltip: 'سجل النشاط',
            icon: const Icon(Icons.history_rounded),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const ActivityLogScreen()),
            ),
          ),
          IconButton(
            key: const Key('staff-add'),
            tooltip: 'موظف جديد',
            icon: const Icon(Icons.person_add_alt_1_rounded),
            onPressed: () => _editSheet(context, ref),
          ),
        ],
      ),
      body: users.isEmpty
          ? Center(
              child: Text(
                'لا مستخدمون بعد — أضف موظفاً من الزر أعلاه.',
                style: TextStyle(
                  fontSize: 13,
                  color: GlassColors.of(context).mut,
                ),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
              itemCount: users.length,
              itemBuilder: (_, i) => _userCard(context, ref, users[i]),
            ),
    );
  }

  Widget _userCard(
    BuildContext context,
    WidgetRef ref,
    Map<String, Object?> u,
  ) {
    final active = u['active'] != false;
    final admin = u['role'] == 'admin';
    // م209 — موظفُ الرواتب المرتبط إن وُجد. والصفُّ الغائب يُقال صراحةً
    // («محذوف») ولا يُخفى: الربطُ المعلَّق حقيقةٌ يجب أن يراها المدير.
    final linkedEmpId = StaffEmployeeLink.employeeIdOf(u);
    final linkedEmp = linkedEmpId == null
        ? null
        : ref.watch(reposProvider).employees.getById(linkedEmpId);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: active
              ? GlassColors.of(context).line
              : GlassColors.of(context).red.withValues(alpha: .35),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _editSheet(context, ref, existing: u),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: admin
                      ? (GlassColors.active(context)
                            ? GlassColors.of(
                                context,
                              ).gold.withValues(alpha: .16)
                            : const Color.fromRGBO(201, 162, 75, .16))
                      : GlassColors.of(context).surface2,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  admin
                      ? Icons.admin_panel_settings_rounded
                      : Icons.person_rounded,
                  size: 22,
                  color: admin
                      ? GlassColors.of(context).goldDark
                      : GlassColors.of(context).mut,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${u['name'] ?? ''}',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: active
                            ? GlassColors.of(context).brandText
                            : GlassColors.of(context).mut,
                      ),
                    ),
                    Text(
                      '@${u['username']}'
                      ' • ${admin ? 'إدارة' : 'موظف'}'
                      '${'${u['shift'] ?? ''}'.isEmpty ? '' : ' • ${u['shift']}'}',
                      style: TextStyle(
                        fontSize: 11,
                        color: GlassColors.of(context).mut2,
                      ),
                    ),
                    if (linkedEmpId != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(
                          children: [
                            Icon(
                              Icons.link_rounded,
                              size: 12,
                              color: (GlassColors.active(context)
                                  ? GlassColors.of(context).brandIcon
                                  : GlassColors.of(context).brand),
                            ),
                            const SizedBox(width: 3),
                            Flexible(
                              child: Text(
                                'موظف الرواتب: '
                                '${linkedEmp == null ? 'محذوف' : linkedEmp['name'] ?? ''}',
                                key: const Key('staff-linked-employee'),
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: (GlassColors.active(context)
                                      ? GlassColors.of(context).brandIcon
                                      : GlassColors.of(context).brand),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              if (!active)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: GlassColors.of(context).red.withValues(alpha: .10),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    'موقوف',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: GlassColors.of(context).red,
                    ),
                  ),
                ),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: GlassColors.of(context).mut,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editSheet(
    BuildContext context,
    WidgetRef ref, {
    Map<String, Object?>? existing,
  }) async {
    final store = StaffStore(ref.read(reposProvider).settings);
    final editing = existing != null;
    final nameC = TextEditingController(text: '${existing?['name'] ?? ''}');
    final userC = TextEditingController(text: '${existing?['username'] ?? ''}');
    final passC = TextEditingController();
    var role = '${existing?['role'] ?? 'staff'}';
    var shift = '${existing?['shift'] ?? ''}';
    var active = existing?['active'] != false;
    // م191/ب-٢ — القراءة عبر [effectivePerm]: لولاها لكان أولُ حفظٍ
    // لحسابٍ قديم يكتب `false` صريحاً للمفاتيح الجديدة **فيسلبه** ما كان
    // موروثاً له صامتاً — نفس صنف العلة التي أُصلحت لمفاتيح الإرث.
    final perms = <String, bool>{
      for (final p in kStaffPerms)
        p.key: existing?['perms'] is Map
            ? effectivePerm(existing!['perms'] as Map, p.key)
            : kReceptionistTemplate[p.key] ?? false,
    };
    // ═══ م191/ب-١ — صلاحيات الإرث: تُحفظ وتُعرَض ولا تُخترع ═══
    // مفاتيحُ يحملها حسابٌ قديم وليست في [kStaffPerms] (مثل `finance.view`
    // قبل م122). كانت خريطةُ المحرر تُبنى من [kStaffPerms] وحدها ثم تُكتب
    // **كاملةً** فوق القديمة — فأولُ تعديلٍ لأي حقلٍ يُسقطها صامتاً،
    // والإدارة لا ترى ما أسقطته ولا ما بقي. الآن تُحمَل معها وتُعرَض في
    // قسمٍ مستقل يُطفأ منه عن قصد؛ ولا تظهر لحسابٍ جديد فلا تُمنَح خطأً.
    final legacyKeys = <String>[
      if (existing?['perms'] is Map)
        for (final e in (existing!['perms'] as Map).entries)
          if (!kStaffPerms.any((p) => p.key == '${e.key}')) '${e.key}',
    ]..sort();
    for (final k in legacyKeys) {
      perms[k] = (existing!['perms'] as Map)[k] == true;
    }
    // م-عزل (ج) — عيادات الموظف (فارغة = الكل). قائمةُ الخيارات = كل عيادات
    // الإعدادات ∪ ما هو محفوظ للموظف (عيادةٌ حُذفت من الإعدادات تبقى ظاهرةً
    // ليُطفئها المدير عن قصد بدل أن تُمحى صامتةً).
    final clinicSel = <String>{...staffClinicsOf(existing)};
    final clinicOptions = <String>[
      for (final e in (ref.read(appConfigProvider)['clinics'] is List
          ? ref.read(appConfigProvider)['clinics'] as List
          : const []))
        if ('$e'.trim().isNotEmpty) '$e'.trim(),
    ];
    for (final c in clinicSel) {
      if (!clinicOptions.contains(c)) clinicOptions.add(c);
    }
    String? err;

    // نسخة الكمبيوتر: محرر الموظف حوار مركزي بدل الورقة السفلية —
    // مسار الهاتف كما هو حرفياً.
    Widget staffBody(BuildContext sheetCtx) => StatefulBuilder(
      builder: (sheetCtx, setLocal) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetCtx).viewInsets.bottom,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetCtx).size.height * .9,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: GlassColors.of(sheetCtx).line,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  editing ? 'تعديل موظف' : 'موظف جديد',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                    color: GlassColors.of(sheetCtx).brandText,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameC,
                  decoration: const InputDecoration(labelText: 'الاسم الظاهر'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: userC,
                  enabled: !editing,
                  decoration: InputDecoration(
                    labelText: 'اسم الدخول',
                    helperText: editing
                        ? 'اسم الدخول لا يتغير بعد الإنشاء'
                        : null,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: passC,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: editing
                        ? 'كلمة مرور جديدة (اتركها فارغة للإبقاء)'
                        : 'كلمة المرور',
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'staff', label: Text('موظف')),
                          ButtonSegment(value: 'admin', label: Text('إدارة')),
                        ],
                        selected: {role},
                        onSelectionChanged: (s) =>
                            setLocal(() => role = s.first),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: '', label: Text('بلا وردية')),
                          ButtonSegment(value: 'صباحي', label: Text('صباحي')),
                          ButtonSegment(value: 'مسائي', label: Text('مسائي')),
                        ],
                        selected: {shift},
                        onSelectionChanged: (s) =>
                            setLocal(() => shift = s.first),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'الحساب نشط',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: GlassColors.of(sheetCtx).brandText,
                        ),
                      ),
                    ),
                    Switch(
                      value: active,
                      onChanged: (v) => setLocal(() => active = v),
                    ),
                  ],
                ),
                // م-عزل (ج) — «العيادات»: اختيارٌ متعدد (هاتف وسطح مكتب: الورقة
                // نفسُها). بلا اختيار = كل العيادات.
                const SizedBox(height: 4),
                Text(
                  'العيادات',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: GlassColors.of(sheetCtx).brandText,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  key: const Key('staff-clinics'),
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final c in clinicOptions)
                      FilterChip(
                        key: Key('staff-clinic-$c'),
                        label: Text(c, style: const TextStyle(fontSize: 12)),
                        selected: clinicSel.contains(c),
                        onSelected: (v) => setLocal(() {
                          if (v) {
                            clinicSel.add(c);
                          } else {
                            clinicSel.remove(c);
                          }
                        }),
                      ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    kStaffClinicsHintAr,
                    key: const Key('staff-clinics-hint'),
                    style: TextStyle(
                      fontSize: 10.5,
                      color: GlassColors.of(sheetCtx).mut2,
                    ),
                  ),
                ),
                if (role != 'admin') ...[
                  const Divider(height: 22),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'الصلاحيات',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: GlassColors.of(sheetCtx).brandText,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () => setLocal(() {
                          perms
                            ..clear()
                            ..addAll(kReceptionistTemplate);
                        }),
                        icon: const Icon(Icons.badge_rounded, size: 15),
                        label: const Text(
                          'قالب موظف استعلامات',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                  for (final p in kStaffPerms)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            p.label,
                            style: TextStyle(
                              fontSize: 12,
                              color: GlassColors.of(sheetCtx).ink,
                            ),
                          ),
                        ),
                        Switch(
                          value: perms[p.key] ?? false,
                          onChanged: (v) => setLocal(() => perms[p.key] = v),
                        ),
                      ],
                    ),
                  // م191/ب-١ — قسم الإرث (لا يظهر إلا إن وُجد).
                  if (legacyKeys.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      'صلاحيات قديمة على هذا الحساب',
                      key: const Key('staff-legacy-perms'),
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: GlassColors.of(sheetCtx).mut2,
                      ),
                    ),
                    Text(
                      'من إصدارٍ سابق — يمكنك إطفاؤها ولا تُمنح لجديد.',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: GlassColors.of(sheetCtx).mut2,
                      ),
                    ),
                    for (final k in legacyKeys)
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              k,
                              style: TextStyle(
                                fontSize: 12,
                                color: GlassColors.of(sheetCtx).ink,
                              ),
                            ),
                          ),
                          Switch(
                            key: Key('staff-legacy-$k'),
                            value: perms[k] ?? false,
                            onChanged: (v) => setLocal(() => perms[k] = v),
                          ),
                        ],
                      ),
                  ],
                ] else
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'الإدارة تملك كل الصلاحيات تلقائياً.',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: GlassColors.of(sheetCtx).mut2,
                      ),
                    ),
                  ),
                if (err != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      err!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: GlassColors.of(sheetCtx).red,
                      ),
                    ),
                  ),
                const SizedBox(height: 14),
                FilledButton(
                  key: const Key('staff-save'),
                  style: FilledButton.styleFrom(
                    backgroundColor: GlassColors.of(sheetCtx).brand600,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                    ),
                  ),
                  onPressed: () {
                    final nm = nameC.text.trim();
                    final un = normalizeUsername(userC.text);
                    if (nm.isEmpty || un.isEmpty) {
                      setLocal(() => err = 'أدخل الاسم واسم الدخول');
                      return;
                    }
                    if (!editing && passC.text.length < 4) {
                      setLocal(() => err = 'كلمة المرور 4 محارف على الأقل');
                      return;
                    }
                    if (!editing && store.byUsername(un) != null) {
                      setLocal(() => err = 'اسم الدخول مستعمل');
                      return;
                    }
                    // حماية: لا يُوقَف/يُنزَل آخرُ حساب إدارةٍ نشط.
                    if (editing &&
                        existing['role'] == 'admin' &&
                        (role != 'admin' || !active)) {
                      final otherAdmin = store.listActive().any(
                        (x) =>
                            x['role'] == 'admin' &&
                            '${x['id']}' != '${existing['id']}',
                      );
                      if (!otherAdmin) {
                        setLocal(
                          () => err = 'لا يمكن إيقاف أو تنزيل آخر حساب إدارة',
                        );
                        return;
                      }
                    }
                    Navigator.pop(sheetCtx, true);
                  },
                  child: Text(
                    editing ? 'حفظ التعديلات' : 'إنشاء الموظف',
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final saved = isDesktopUi(context)
        ? await showDesktopDialog<bool>(context, width: 520, builder: staffBody)
        : await showModalBottomSheet<bool>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            backgroundColor: GlassColors.of(context).surface,
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
            builder: staffBody,
          );

    if (saved != true) return;
    final id = store.upsert(
      id: editing ? '${existing['id']}' : null,
      username: normalizeUsername(userC.text),
      name: nameC.text.trim(),
      role: role,
      shift: shift,
      perms: perms,
      active: active,
    );
    if (passC.text.isNotEmpty) store.setPassword(id, passC.text);
    // م-عزل (ج) — بعد upsert (الذي يحمل الحقل القديم عبر ...base) فنكتب
    // التغيير فقط؛ بلا تغيير لا كتابة.
    store.setClinics(id, clinicSel);
    recordAudit(
      ref.read(reposProvider).db,
      action: editing ? 'staff.edit' : 'staff.add',
      entity: 'staff',
      entityId: id,
      detail: {
        'by': currentStaffName(),
        'username': normalizeUsername(userC.text),
        'role': role,
        'active': active,
        'clinics': (clinicSel.toList()..sort()),
        if (passC.text.isNotEmpty) 'passwordChanged': true,
      },
    );
    ref.read(_staffRevProvider.notifier).state++;
  }
}
