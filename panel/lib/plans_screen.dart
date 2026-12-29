/// شاشة الخطط (المرحلة ٧): إنشاء/تعديل/نسخ/حذف خطط الاشتراك، والمزايا
/// تُحرَّر كمفاتيح JSON — إضافة ميزة جديدة لا تتطلب أي تعديل كود.
///
/// قواعد الأمان في الواجهة (يفرضها الخادم أيضاً في 0054):
///  • «trial» محمية: رمزها لا يُحرَّر ولا تُحذف (التجريبية تعتمد عليه).
///  • الحذف متاح فقط لخطة بلا مشتركين وبلا أكواد — وإلا يُقترح التعطيل.
///  • النسخة الجديدة تبدأ معطَّلة كي تُراجع قبل الظهور في قوائم الاختيار.
library;

import 'dart:convert' show JsonEncoder, jsonDecode;

import 'package:flutter/material.dart';

import 'admin_api.dart';
import 'brand.dart';
import 'toast.dart';
import 'ui_kit.dart';
import 'plan_models.dart';

class PlansScreen extends StatefulWidget {
  const PlansScreen({super.key, required this.api});
  final AdminApi api;

  @override
  State<PlansScreen> createState() => _PlansScreenState();
}

class _PlansScreenState extends State<PlansScreen> {
  List<PlanDetail>? _plans;
  String _error = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final p = await widget.api.plansPage();
      setState(() {
        _plans = p;
        _loading = false;
      });
    } on AdminApiException catch (e) {
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'خطأ غير متوقع: $e';
        _loading = false;
      });
    }
  }

  void _snack(String msg, {bool err = false}) {
    if (!mounted) return;
    showToast(context, msg, error: err); // م349 — فوق كلِّ الأوراق والتبويبات
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'الخطط',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            key: const Key('plans-refresh'),
            tooltip: 'تحديث',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('plans-new-fab'),
        // وسم فريد — زرّان عائمان يعيشان معاً داخل IndexedStack الصدفة.
        heroTag: 'plans-fab',
        onPressed: () => _openEditor(null),
        icon: const Icon(Icons.add_rounded),
        label: const Text('خطة جديدة'),
        backgroundColor: Brand.brand,
        foregroundColor: Colors.white,
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                size: 48,
                color: Brand.red,
              ),
              const SizedBox(height: 10),
              Text(_error, textAlign: TextAlign.center),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      );
    }
    final plans = _plans ?? const [];
    if (plans.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'لا خطط بعد — أنشئ أولى الخطط بزر «خطة جديدة».',
            textAlign: TextAlign.center,
            style: TextStyle(color: Brand.mut),
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        key: const Key('plans-list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 90),
        itemCount: plans.length,
        itemBuilder: (context, i) => _planCard(plans[i]),
      ),
    );
  }

  // ── بطاقة الخطة ───────────────────────────────────────────────────────────

  Widget _planCard(PlanDetail p) {
    final col = p.isActive ? Brand.green : Brand.mut;
    final extra = p.extraFeatures;
    // م321 — الخطةُ المعطَّلةُ لا تُعلَن بشارةٍ وحدَها بل بشريطٍ جانبيٍّ رماديّ.
    return PanelCard(
      key: Key('plan-card-${p.id}'),
      flagColor: col,
      child: Padding(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                    ),
                  ),
                ),
                Container(
                  margin: const EdgeInsetsDirectional.only(start: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Brand.brand.withValues(alpha: .08),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    p.code,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: Brand.brand700,
                    ),
                  ),
                ),
                Container(
                  margin: const EdgeInsetsDirectional.only(start: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: col.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: col.withValues(alpha: .4)),
                  ),
                  child: Text(
                    p.isActive ? 'نشطة' : 'معطَّلة',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: col,
                    ),
                  ),
                ),
              ],
            ),
            if (p.description.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                p.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Brand.mut),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: Gap.group,
              runSpacing: Gap.item,
              children: [
                _mini(Icons.sd_storage_rounded, mbLabel(p.storageMb)),
                _mini(
                  Icons.local_hospital_rounded,
                  'عيادات: ${p.maxClinics == 0 ? '—' : p.maxClinics}',
                ),
                _mini(
                  Icons.devices_rounded,
                  'أجهزة: ${p.maxDevices == 0 ? '—' : p.maxDevices}',
                ),
                if (p.flag('allow_xray')) _mini(Icons.image_rounded, 'أشعة'),
                if (p.flag('reports')) _mini(Icons.bar_chart_rounded, 'تقارير'),
                if (p.flag('sync')) _mini(Icons.sync_rounded, 'مزامنة'),
                if (p.flag('backup'))
                  _mini(Icons.cloud_done_rounded, 'نسخ احتياطي'),
                if (extra.isNotEmpty)
                  _mini(Icons.data_object_rounded, '+${extra.length} إضافية'),
                if (p.isProtected) _mini(Icons.shield_rounded, 'محمية'),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'المشتركون: ${p.subscribers} (نشطون ${p.activeSubscribers}) · '
              'الأكواد: ${p.codes} (متاح ${p.unusedCodes})',
              style: const TextStyle(fontSize: 11.5, color: Brand.mut),
            ),
            const Divider(height: 16),
            Wrap(
              spacing: 2,
              children: [
                TextButton.icon(
                  key: Key('plan-edit-${p.id}'),
                  onPressed: () => _openEditor(p),
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: const Text('تعديل', style: TextStyle(fontSize: 12.5)),
                ),
                TextButton.icon(
                  key: Key('plan-copy-${p.id}'),
                  onPressed: () => _copy(p),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('نسخ', style: TextStyle(fontSize: 12.5)),
                ),
                TextButton.icon(
                  key: Key('plan-toggle-${p.id}'),
                  onPressed: () => _toggle(p),
                  icon: Icon(
                    p.isActive
                        ? Icons.pause_circle_outline_rounded
                        : Icons.play_circle_outline_rounded,
                    size: 16,
                    color: Brand.amber,
                  ),
                  label: Text(
                    p.isActive ? 'تعطيل' : 'تفعيل',
                    style: const TextStyle(fontSize: 12.5, color: Brand.amber),
                  ),
                ),
                if (!p.isProtected)
                  TextButton.icon(
                    key: Key('plan-delete-${p.id}'),
                    onPressed: () => _delete(p),
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      size: 16,
                      color: Brand.red,
                    ),
                    label: const Text(
                      'حذف',
                      style: TextStyle(fontSize: 12.5, color: Brand.red),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _mini(IconData icon, String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 13, color: Brand.mut),
      const SizedBox(width: 3),
      Text(text, style: const TextStyle(fontSize: 11.5, color: Brand.ink)),
    ],
  );

  // ── إنشاء/تعديل ──────────────────────────────────────────────────────────

  Future<void> _openEditor(PlanDetail? p) async {
    final nameCtl = TextEditingController(text: p?.name ?? '');
    final codeCtl = TextEditingController(text: p?.code ?? '');
    final descCtl = TextEditingController(text: p?.description ?? '');
    final storageCtl = TextEditingController(
      text: (p?.storageMb ?? 0) > 0 ? '${p!.storageMb}' : '',
    );
    final clinicsCtl = TextEditingController(
      text: (p?.maxClinics ?? 0) > 0 ? '${p!.maxClinics}' : '',
    );
    final devicesCtl = TextEditingController(
      text: (p?.maxDevices ?? 0) > 0 ? '${p!.maxDevices}' : '',
    );
    final extra = p?.extraFeatures ?? const <String, dynamic>{};
    final extraCtl = TextEditingController(
      text: extra.isEmpty
          ? ''
          : const JsonEncoder.withIndent('  ').convert(extra),
    );
    final flags = {
      'allow_xray': p?.flag('allow_xray') ?? false,
      'reports': p?.flag('reports') ?? false,
      'sync': p?.flag('sync') ?? false,
      'backup': p?.flag('backup') ?? false,
    };
    var active = p?.isActive ?? true;
    final protected = p?.isProtected ?? false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Brand.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(sheetCtx).viewInsets.bottom + 16,
        ),
        child: StatefulBuilder(
          builder: (sheetCtx, setSheet) => ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetCtx).size.height * .82,
            ),
            // زر الحفظ مثبَّت أسفل الورقة خارج منطقة التمرير — يبقى في
            // متناول الإبهام مهما طال النموذج.
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p == null ? 'خطة جديدة' : 'تعديل «${p.name}»',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 14),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          key: const Key('plan-name'),
                          controller: nameCtl,
                          decoration: const InputDecoration(
                            labelText: 'اسم الخطة',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const Key('plan-code'),
                          controller: codeCtl,
                          enabled: !protected,
                          textDirection: TextDirection.ltr,
                          decoration: InputDecoration(
                            labelText: 'الرمز (إنجليزي صغير)',
                            helperText: protected
                                ? 'رمز trial محمي — لا يتغير'
                                : 'حروف صغيرة وأرقام و«_» فقط، مثل: gold_2027',
                            helperStyle: const TextStyle(fontSize: 11),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const Key('plan-desc'),
                          controller: descCtl,
                          decoration: const InputDecoration(
                            labelText: 'الوصف (اختياري)',
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                key: const Key('plan-storage'),
                                controller: storageCtl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'تخزين (م.ب)',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                key: const Key('plan-clinics'),
                                controller: clinicsCtl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'العيادات',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                key: const Key('plan-devices'),
                                controller: devicesCtl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'الأجهزة',
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        const Text(
                          'المزايا',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final f in const [
                              ('allow_xray', 'أشعة'),
                              ('reports', 'تقارير'),
                              ('sync', 'مزامنة'),
                              ('backup', 'نسخ احتياطي'),
                            ])
                              FilterChip(
                                key: Key('plan-f-${f.$1}'),
                                label: Text(
                                  f.$2,
                                  style: const TextStyle(fontSize: 12),
                                ),
                                selected: flags[f.$1] ?? false,
                                onSelected: (v) =>
                                    setSheet(() => flags[f.$1] = v),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          key: const Key('plan-extra-json'),
                          controller: extraCtl,
                          maxLines: 3,
                          minLines: 2,
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12.5,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'مفاتيح إضافية (JSON اختياري)',
                            helperText:
                                'ميزة مستقبلية؟ أضف مفتاحها هنا — بلا تعديل كود. '
                                'مثال: {"ai_assist": true}',
                            helperStyle: TextStyle(fontSize: 11),
                            hintTextDirection: TextDirection.ltr,
                          ),
                        ),
                        const SizedBox(height: 6),
                        SwitchListTile(
                          key: const Key('plan-active-switch'),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text(
                            'نشطة (تظهر في قوائم الاختيار)',
                            style: TextStyle(fontSize: 13.5),
                          ),
                          value: active,
                          onChanged: (v) => setSheet(() => active = v),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const Key('plan-save'),
                    onPressed: () => _save(
                      sheetCtx,
                      id: p?.id,
                      name: nameCtl.text,
                      code: codeCtl.text,
                      desc: descCtl.text,
                      storage: storageCtl.text,
                      clinics: clinicsCtl.text,
                      devices: devicesCtl.text,
                      extraJson: extraCtl.text,
                      flags: flags,
                      active: active,
                    ),
                    child: Text(p == null ? 'إنشاء الخطة' : 'حفظ التعديلات'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _save(
    BuildContext sheetCtx, {
    String? id,
    required String name,
    required String code,
    required String desc,
    required String storage,
    required String clinics,
    required String devices,
    required String extraJson,
    required Map<String, bool> flags,
    required bool active,
  }) async {
    void sheetSnack(String msg) => showToast(sheetCtx, msg, error: true);

    final vName = name.trim();
    final vCode = code.trim().toLowerCase();
    if (vName.isEmpty) {
      sheetSnack('اسم الخطة مطلوب.');
      return;
    }
    if (!RegExp(r'^[a-z0-9_]{2,32}$').hasMatch(vCode)) {
      sheetSnack('الرمز: حروف إنجليزية صغيرة وأرقام و«_» فقط (2–32).');
      return;
    }

    // المفاتيح الإضافية الحرة أولاً، ثم الحقول المخصصة تعلوها.
    Map<String, dynamic> features;
    if (extraJson.trim().isEmpty) {
      features = {};
    } else {
      try {
        final decoded = jsonDecode(extraJson);
        if (decoded is! Map) throw const FormatException();
        features = decoded.cast<String, dynamic>();
      } catch (_) {
        sheetSnack('المفاتيح الإضافية ليست JSON صالحاً — مثال: {"x": true}');
        return;
      }
    }
    int num(String s) => int.tryParse(s.trim()) ?? 0;
    final st = num(storage), cl = num(clinics), dv = num(devices);
    if (st < 0 || cl < 0 || dv < 0) {
      sheetSnack('الحدود أرقام غير سالبة.');
      return;
    }
    if (st > 0) features['storage_mb'] = st;
    if (cl > 0) features['max_clinics'] = cl;
    if (dv > 0) features['max_devices'] = dv;
    for (final f in flags.entries) {
      if (f.value) features[f.key] = true;
    }

    try {
      await widget.api.upsertPlan(
        id: id,
        code: vCode,
        name: vName,
        description: desc.trim(),
        features: features,
        isActive: active,
      );
      if (!sheetCtx.mounted) return;
      Navigator.pop(sheetCtx);
      _snack(id == null ? 'أُنشئت الخطة.' : 'حُفظت التعديلات.');
      _load();
    } on AdminApiException catch (e) {
      if (!sheetCtx.mounted) return;
      sheetSnack(e.message);
    }
  }

  // ── نسخ ──────────────────────────────────────────────────────────────────

  Future<void> _copy(PlanDetail p) async {
    final codeCtl = TextEditingController(text: '${p.code}_copy');
    final nameCtl = TextEditingController(text: '${p.name} (نسخة)');
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        key: const Key('plan-copy-dialog'),
        title: const Text('نسخ الخطة', style: TextStyle(fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('copy-code'),
              controller: codeCtl,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'رمز النسخة'),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('copy-name'),
              controller: nameCtl,
              decoration: const InputDecoration(labelText: 'اسم النسخة'),
            ),
            const SizedBox(height: 8),
            const Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                'النسخة تبدأ معطَّلة — راجعها ثم فعّلها.',
                style: TextStyle(fontSize: 11.5, color: Brand.mut),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('copy-submit'),
            onPressed: () => Navigator.pop(d, true),
            child: const Text('نسخ'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final copy = await widget.api.copyPlan(
        p.id,
        code: codeCtl.text.trim().isEmpty ? null : codeCtl.text.trim(),
        name: nameCtl.text.trim().isEmpty ? null : nameCtl.text.trim(),
      );
      _snack('نُسخت الخطة باسم «${copy.name}» (معطَّلة حتى تفعيلها).');
      _load();
    } on AdminApiException catch (e) {
      _snack(e.message, err: true);
    }
  }

  // ── تفعيل/تعطيل ──────────────────────────────────────────────────────────

  Future<void> _toggle(PlanDetail p) async {
    if (p.isActive) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          key: const Key('plan-toggle-confirm'),
          title: Text(
            'تعطيل «${p.name}»؟',
            style: const TextStyle(fontSize: 16),
          ),
          content: const Text(
            'التعطيل يخفي الخطة عن قوائم الاختيار وتوليد الأكواد الجديدة. '
            'المشتركون الحاليون لا يتأثرون.',
            style: TextStyle(fontSize: 13.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('toggle-yes'),
              style: FilledButton.styleFrom(backgroundColor: Brand.amber),
              onPressed: () => Navigator.pop(d, true),
              child: const Text('تعطيل'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await widget.api.upsertPlan(
        id: p.id,
        code: p.code,
        name: p.name,
        description: p.description,
        features: p.features,
        isActive: !p.isActive,
      );
      _snack(p.isActive ? 'عُطِّلت الخطة.' : 'فُعِّلت الخطة.');
      _load();
    } on AdminApiException catch (e) {
      _snack(e.message, err: true);
    }
  }

  // ── حذف ──────────────────────────────────────────────────────────────────

  Future<void> _delete(PlanDetail p) async {
    if (p.inUse) {
      // مستعملة — الحذف محجوب على الخادم أصلاً؛ نوجّه للتعطيل بدلاً منه.
      await showDialog<void>(
        context: context,
        builder: (d) => AlertDialog(
          key: const Key('plan-inuse-dialog'),
          title: const Text('لا يمكن الحذف', style: TextStyle(fontSize: 16)),
          content: Text(
            'على «${p.name}» ${p.subscribers} مشترك و${p.codes} كود — الحذف '
            'يكسر سجلّهم. عطّل الخطة بدلاً من ذلك: تختفي من قوائم الاختيار '
            'ويبقى المشتركون الحاليون كما هم.',
            style: const TextStyle(fontSize: 13.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d),
              child: const Text('إغلاق'),
            ),
            if (p.isActive)
              FilledButton(
                key: const Key('inuse-deactivate'),
                style: FilledButton.styleFrom(backgroundColor: Brand.amber),
                onPressed: () {
                  Navigator.pop(d);
                  _toggle(p);
                },
                child: const Text('تعطيل الآن'),
              ),
          ],
        ),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        key: const Key('plan-delete-confirm'),
        title: Text('حذف «${p.name}»؟', style: const TextStyle(fontSize: 16)),
        content: const Text(
          'حذف نهائي — لا مشتركين ولا أكواد على هذه الخطة.',
          style: TextStyle(fontSize: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('plan-delete-yes'),
            style: FilledButton.styleFrom(backgroundColor: Brand.red),
            onPressed: () => Navigator.pop(d, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.deletePlan(p.id);
      _snack('حُذفت الخطة.');
      _load();
    } on AdminApiException catch (e) {
      _snack(e.message, err: true);
    }
  }
}
