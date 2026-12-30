/// م-عزل (المرحلة 10) — قسم «حسابات العيادات» في الإعدادات (للمالك وحده).
///
/// يتكلم مع دالة الحافة `clinic-accounts` فقط ([ClinicAccountsApi]): قائمة
/// الأعضاء، إنشاء حساب (بريد · كلمة مرور · تسمية · دور · عيادات متعددة)،
/// تعديل العيادات، إيقاف/إعادة تفعيل، إعادة تعيين كلمة المرور. حالات
/// التحميل والخطأ ظاهرة، وكلُّ فعلٍ يعيد جلب القائمة بعد نجاحه.
///
/// الشاشةُ نفسُها للهاتف وسطح المكتب (قسمٌ داخل `SettingsScreen`). الإخفاءُ
/// عن الأعضاء يتمّ عند إدراج القسم ([clinicAccountsVisibleProvider]) — والدالةُ
/// ترفض غيرَ المالك خادمياً أيضاً (`forbidden_not_owner`).
library;

import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/utils/exclusive_action.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../data/cloud/clinic_accounts_client.dart';
import '../../data/cloud/clinic_permissions.dart';

String clinicRoleLabelAr(String role) =>
    role == 'admin' ? 'مدير (كل العيادات)' : 'حساب عيادة';

class ClinicAccountsSection extends ConsumerStatefulWidget {
  const ClinicAccountsSection({super.key});

  @override
  ConsumerState<ClinicAccountsSection> createState() =>
      _ClinicAccountsSectionState();
}

class _ClinicAccountsSectionState extends ConsumerState<ClinicAccountsSection> {
  List<ClinicAccount>? _items;
  String? _error;
  bool _loading = true;
  bool _acting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  ClinicAccountsApi? get _api => ref.read(clinicAccountsApiProvider);

  Future<void> _load() async {
    if (!mounted || !ref.read(clinicAccountsVisibleProvider)) return;
    final epoch = ref.read(accountEpochProvider);
    final api = _api;
    if (api == null) {
      setState(() {
        _loading = false;
        _error = 'إدارة الحسابات تتطلّب اتصالاً سحابياً';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await api.list();
      if (!mounted || ref.read(accountEpochProvider) != epoch ||
          !ref.read(clinicAccountsVisibleProvider)) {
        return;
      }
      setState(() {
        _items = list;
        _loading = false;
      });
    } on ClinicAccountsException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'تعذّر تحميل الحسابات — حاول مجدداً';
      });
    }
  }

  void _snack(String m) {
    if (!mounted) return;
    showAppToast(context, m);
  }

  /// يشغّل فعلاً على الخادم ثم يعيد التحميل؛ الخطأُ يُعرض ولا يُسقط الشاشة.
  Future<void> _run(
    Future<void> Function(ClinicAccountsApi api) action,
    String okMsg,
  ) async {
    final api = _api;
    if (api == null || _acting || ref.read(subscriptionReadOnlyProvider) ||
        !ref.read(clinicAccountsVisibleProvider)) {
      return;
    }
    setState(() => _acting = true);
    try {
      await action(api);
      _snack(okMsg);
      await _load();
    } on ClinicAccountsException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('تعذّر تنفيذ العملية — حاول مجدداً');
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _create()=>runExclusive(this,'clinicAccount',()=>_createImpl());
  Future<void> _createImpl() async {
    final epoch=ref.read(accountEpochProvider);
    final v = await showDialog<_NewAccount>(
      context: context,
      builder: (_) => _CreateAccountDialog(clinics: ref.read(clinicsProvider)),
    );
    if (v == null || !mounted || epoch!=ref.read(accountEpochProvider)) return;
    await _run((api) async {
      await api.create(
        email: v.email,
        password: v.password,
        label: v.label,
        role: v.role,
        clinics: v.clinics,
      );
    }, 'تم إنشاء الحساب');
  }

  Future<void> _editClinics(ClinicAccount a)=>runExclusive(this,'clinicAccount',()=>_editClinicsImpl(a));
  Future<void> _editClinicsImpl(ClinicAccount a) async {
    final epoch=ref.read(accountEpochProvider);
    final v = await showDialog<List<String>>(
      context: context,
      builder: (_) => _ClinicsPickDialog(
        title: 'عيادات «${a.label.isEmpty ? a.email : a.label}»',
        all: ref.read(clinicsProvider),
        initial: a.clinics,
      ),
    );
    if (v == null || !mounted || epoch!=ref.read(accountEpochProvider)) return;
    await _run((api) => api.updateClinics(a.userId, v), 'تم تحديث العيادات');
  }

  Future<void> _editPermissions(ClinicAccount a)=>runExclusive(this,'clinicAccount',()=>_editPermissionsImpl(a));
  Future<void> _editPermissionsImpl(ClinicAccount a) async {
    final epoch=ref.read(accountEpochProvider);
    final value = await showDialog<ClinicPermissions>(
      context: context,
      builder: (_) => _PermissionsDialog(initial: a.permissions),
    );
    if (value == null || !mounted || epoch!=ref.read(accountEpochProvider)) return;
    await _run(
      (api) => api.updatePermissions(a.userId, value),
      'تم تحديث صلاحيات الحساب',
    );
  }

  Future<void> _resetPassword(ClinicAccount a)=>runExclusive(this,'clinicAccount',()=>_resetPasswordImpl(a));
  Future<void> _resetPasswordImpl(ClinicAccount a) async {
    final epoch=ref.read(accountEpochProvider);
    final v = await showDialog<String>(
      context: context,
      builder: (_) => const _PasswordDialog(),
    );
    if (v == null || !mounted || epoch!=ref.read(accountEpochProvider)) return;
    await _run((api) => api.resetPassword(a.userId, v), 'تم تغيير كلمة المرور');
  }

  Future<void> _toggle(ClinicAccount a)=>runExclusive(this,'clinicAccount',()=>_toggleImpl(a));
  Future<void> _toggleImpl(ClinicAccount a) async {
    final epoch=ref.read(accountEpochProvider);
    final revoke = a.active;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(revoke ? 'إيقاف الحساب' : 'إعادة تفعيل الحساب'),
        content: Text(
          revoke
              ? 'سيتوقف هذا الحساب فوراً عن الوصول إلى بياناتك، ويُقفل جهازه. '
                    'يمكنك إعادة تفعيله لاحقاً.'
              : 'سيعود هذا الحساب إلى العمل ويُكمل رفع ما لديه.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(revoke ? 'إيقاف' : 'تفعيل'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || epoch!=ref.read(accountEpochProvider)) return;
    await _run(
      (api) => revoke ? api.revoke(a.userId) : api.reactivate(a.userId),
      revoke ? 'تم إيقاف الحساب' : 'تمت إعادة التفعيل',
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(clinicAccountsVisibleProvider)) return const SizedBox.shrink();
    final items = _items;
    return Column(
      key: const Key('clinic-accounts-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                key: const Key('ca-add'),
                onPressed: (_loading || _acting || ref.watch(subscriptionReadOnlyProvider)) ? null : _create,
                icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                label: const Text('إضافة حساب عيادة'),
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              key: const Key('ca-refresh'),
              tooltip: 'تحديث',
              onPressed: (_loading || _acting) ? null : _load,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 32),
            child: Center(
              child: CircularProgressIndicator(key: Key('ca-loading')),
            ),
          )
        else if (_error != null)
          Column(
            children: [
              Text(
                _error!,
                key: const Key('ca-error'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFB3261E), height: 1.6),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                key: const Key('ca-retry'),
                onPressed: _load,
                child: const Text('إعادة المحاولة'),
              ),
            ],
          )
        else if (items == null || items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'لا توجد حسابات عيادات بعد',
              key: Key('ca-empty'),
              textAlign: TextAlign.center,
            ),
          )
        else
          for (final a in items) _row(a),
      ],
    );
  }

  Widget _row(ClinicAccount a) {
    final clinics = a.role == 'admin'
        ? 'كل العيادات'
        : (a.clinics.isEmpty ? 'بلا عيادات' : a.clinics.join('، '));
    return Card(
      key: Key('ca-row-${a.userId}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        title: Text(
          a.label.isEmpty ? a.email : a.label,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          '${a.email}\n${clinicRoleLabelAr(a.role)} · $clinics'
          '${a.active ? '' : '\nموقوف'}',
          style: const TextStyle(height: 1.5),
        ),
        isThreeLine: true,
        leading: Icon(
          a.active ? Icons.verified_user_rounded : Icons.block_rounded,
          color: a.active ? const Color(0xFF2E7D32) : const Color(0xFFB3261E),
        ),
        trailing: PopupMenuButton<String>(
          key: Key('ca-menu-${a.userId}'),
          enabled: !_acting && !ref.watch(subscriptionReadOnlyProvider),
          onSelected: (v) {
            switch (v) {
              case 'clinics':
                unawaited(_editClinics(a));
              case 'permissions':
                unawaited(_editPermissions(a));
              case 'toggle':
                unawaited(_toggle(a));
              case 'password':
                unawaited(_resetPassword(a));
            }
          },
          itemBuilder: (_) => [
            if (a.role == 'clinic')
              const PopupMenuItem(
                value: 'clinics',
                child: Text('تعديل العيادات'),
              ),
            if (a.role == 'clinic')
              const PopupMenuItem(
                value: 'permissions',
                child: Text('صلاحيات القراءة'),
              ),
            PopupMenuItem(
              value: 'toggle',
              child: Text(a.active ? 'إيقاف الحساب' : 'إعادة التفعيل'),
            ),
            const PopupMenuItem(
              value: 'password',
              child: Text('إعادة تعيين كلمة المرور'),
            ),
          ],
        ),
      ),
    );
  }
}

class _PermissionsDialog extends StatefulWidget {
  const _PermissionsDialog({required this.initial});
  final ClinicPermissions initial;

  @override
  State<_PermissionsDialog> createState() => _PermissionsDialogState();
}

class _PermissionsDialogState extends State<_PermissionsDialog> {
  late bool _patients = widget.initial.patientsRecords;
  // الأشعة تبقى مغلقة إلى أن يُراجع عامل تخزين الصور الخارجي.
  final bool _xrays = false;
  late bool _finance = widget.initial.finance;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('صلاحيات القراءة'),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'تُطبّق هذه الصلاحيات على البيانات التي يستطيع الحساب قراءتها. '
            'المواعيد والدور متاحان دائماً للإضافة والتعديل.',
          ),
          CheckboxListTile(
            key: const Key('ca-permission-patients'),
            value: _patients,
            title: const Text('المرضى والعلاجات'),
            onChanged: (v) => setState(() => _patients = v == true),
          ),
          CheckboxListTile(
            key: const Key('ca-permission-xrays'),
            value: _xrays,
            title: const Text('الأشعة'),
            subtitle: const Text('غير متاح حتى تأمين خدمة الصور'),
            onChanged: null,
          ),
          CheckboxListTile(
            key: const Key('ca-permission-finance'),
            value: _finance,
            title: const Text('الأرباح والمصروفات'),
            onChanged: (v) => setState(() => _finance = v == true),
          ),
          const CheckboxListTile(
            key: Key('ca-permission-inventory'),
            value: false,
            title: Text('المخزون'),
            subtitle: Text('لا توجد وحدة مخزون في هذا الإصدار'),
            onChanged: null,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton(
        key: const Key('ca-permissions-save'),
        onPressed: () => Navigator.pop(
          context,
          ClinicPermissions(
            patientsRecords: _patients,
            xrays: _xrays,
            finance: _finance,
          ),
        ),
        child: const Text('حفظ'),
      ),
    ],
  );
}

class _NewAccount {
  const _NewAccount(
    this.email,
    this.password,
    this.label,
    this.role,
    this.clinics,
  );
  final String email, password, label, role;
  final List<String> clinics;
}

/// اختيارٌ متعدد للعيادات (مربعات اختيار).
class _ClinicChecks extends StatelessWidget {
  const _ClinicChecks({
    required this.all,
    required this.selected,
    required this.onChanged,
  });
  final List<String> all;
  final Set<String> selected;
  final void Function(String clinic, bool on) onChanged;

  @override
  Widget build(BuildContext context) {
    if (all.isEmpty) {
      return const Text('لا توجد عيادات في إعدادات الحساب بعد');
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final c in all)
          CheckboxListTile(
            key: Key('ca-clinic-$c'),
            dense: true,
            value: selected.contains(c),
            title: Text(c),
            onChanged: (v) => onChanged(c, v == true),
          ),
      ],
    );
  }
}

class _CreateAccountDialog extends StatefulWidget {
  const _CreateAccountDialog({required this.clinics});
  final List<String> clinics;

  @override
  State<_CreateAccountDialog> createState() => _CreateAccountDialogState();
}

class _CreateAccountDialogState extends State<_CreateAccountDialog> {
  final _email = TextEditingController();
  final _pass = TextEditingController();
  final _label = TextEditingController();
  String _role = 'clinic';
  final Set<String> _sel = {};
  String? _err;

  @override
  void dispose() {
    _email.dispose();
    _pass.dispose();
    _label.dispose();
    super.dispose();
  }

  void _submit() {
    if(ModalRoute.of(context)?.isCurrent!=true)return;
    final email = _email.text.trim();
    if (!email.contains('@') || !email.contains('.')) {
      setState(() => _err = clinicAccountsErrorAr('invalid_email'));
      return;
    }
    if (_pass.text.length < 8) {
      setState(() => _err = clinicAccountsErrorAr('weak_password'));
      return;
    }
    if (_label.text.trim().isEmpty) {
      setState(() => _err = 'اكتب تسمية للحساب (مثل: استقبال العيادة 1)');
      return;
    }
    if (_role == 'clinic' && _sel.isEmpty) {
      setState(() => _err = clinicAccountsErrorAr('clinics_required'));
      return;
    }
    Navigator.pop(
      context,
      _NewAccount(
        email,
        _pass.text,
        _label.text.trim(),
        _role,
        _role == 'clinic'
            ? widget.clinics.where(_sel.contains).toList()
            : const [],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('حساب عيادة جديد'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('ca-new-label'),
                controller: _label,
                decoration: const InputDecoration(labelText: 'التسمية'),
              ),
              TextField(
                key: const Key('ca-new-email'),
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: 'البريد الإلكتروني',
                ),
              ),
              TextField(
                key: const Key('ca-new-pass'),
                controller: _pass,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'كلمة المرور (8 أحرف على الأقل)',
                ),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                key: const Key('ca-new-role'),
                initialValue: _role,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'الدور'),
                items: const [
                  DropdownMenuItem(
                    value: 'clinic',
                    child: Text(
                      'حساب عيادة (عيادات محددة)',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  DropdownMenuItem(
                    value: 'admin',
                    child: Text(
                      'مدير (كل العيادات)',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _role = v ?? 'clinic'),
              ),
              if (_role == 'clinic') ...[
                const SizedBox(height: 8),
                const Text('العيادات المسموحة'),
                _ClinicChecks(
                  all: widget.clinics,
                  selected: _sel,
                  onChanged: (c, on) =>
                      setState(() => on ? _sel.add(c) : _sel.remove(c)),
                ),
              ],
              if (_err != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _err!,
                    key: const Key('ca-new-err'),
                    style: const TextStyle(color: Color(0xFFB3261E)),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const Key('ca-new-submit'),
          onPressed: _submit,
          child: const Text('إنشاء'),
        ),
      ],
    );
  }
}

class _ClinicsPickDialog extends StatefulWidget {
  const _ClinicsPickDialog({
    required this.title,
    required this.all,
    required this.initial,
  });
  final String title;
  final List<String> all;
  final List<String> initial;

  @override
  State<_ClinicsPickDialog> createState() => _ClinicsPickDialogState();
}

class _ClinicsPickDialogState extends State<_ClinicsPickDialog> {
  late final Set<String> _sel = {...widget.initial};

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: _ClinicChecks(
            all: widget.all,
            selected: _sel,
            onChanged: (c, on) =>
                setState(() => on ? _sel.add(c) : _sel.remove(c)),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const Key('ca-clinics-save'),
          onPressed: _sel.isEmpty
              ? null
              : () => Navigator.pop(
                  context,
                  widget.all.where(_sel.contains).toList(),
                ),
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog();

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _c = TextEditingController();
  String? _err;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('كلمة مرور جديدة'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const Key('ca-pw-field'),
            controller: _c,
            obscureText: true,
            decoration: const InputDecoration(labelText: '8 أحرف على الأقل'),
          ),
          if (_err != null)
            Text(_err!, style: const TextStyle(color: Color(0xFFB3261E))),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const Key('ca-pw-save'),
          onPressed: () {
            if (_c.text.length < 8) {
              setState(() => _err = clinicAccountsErrorAr('weak_password'));
              return;
            }
            Navigator.pop(context, _c.text);
          },
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}
