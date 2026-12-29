/// شاشة الإعدادات (المرحلة ٦): الفترة التجريبية (تفعيل + مدة) + فترة السماح
/// دون اتصال + **المفتاح الرئيسي: بوابة الإجبار** (بتأكيدٍ مشدَّد) + حالة R2.
library;

import 'package:flutter/material.dart';

import 'admin_api.dart';
import 'brand.dart';
import 'toast.dart';
import 'config_models.dart';
import 'security_models.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.api});
  final AdminApi api;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  SystemConfig? _cfg;
  String _error = '';
  bool _loading = true;
  bool _busy = false;

  // المرحلة ١٠: التقرير الأمني يُحمَّل مستقلاً — فشله لا يعطّل تحرير الإعدادات.
  SecurityReport? _sec;
  bool _secLoading = true;

  // المرحلة هـ: حقول «تحديث التطبيق» — controllers تُملأ عند تحميل الإعداد.
  final _updVersion = TextEditingController();
  final _updUrl = TextEditingController();
  final _updNotes = TextEditingController();
  bool _updEnabled = false;
  bool _updForceAll = false;

  /// م274/و-3 — أدنى نسخةٍ مدعومة. **هذا الحقلُ يمنع الاستعمال لا يُنبّه**،
  /// ولذلك يُحفظ بزرٍّ مستقلٍّ وتأكيدٍ صريح: خطأٌ فيه يُقفل عياداتٍ تعمل.
  final _minVersion = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
    _loadSecurity();
  }

  @override
  void dispose() {
    _updVersion.dispose();
    _updUrl.dispose();
    _updNotes.dispose();
    _minVersion.dispose();
    super.dispose();
  }

  Future<void> _loadSecurity() async {
    setState(() => _secLoading = true);
    try {
      final r = await widget.api.securityAudit();
      if (!mounted) return;
      setState(() {
        _sec = r;
        _secLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _secLoading = false); // البطاقة تعرض حالة تعذّرٍ لطيفة
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final c = await widget.api.getConfig();
      if (!mounted) return;
      _syncUpdateFields(c);
      setState(() {
        _cfg = c;
        _loading = false;
      });
    } on AdminApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'خطأ غير متوقع: $e';
        _loading = false;
      });
    }
  }

  // يزامن حقول «تحديث التطبيق» مع الإعداد المحمَّل (دون لمس القيمة إن كان
  // المستخدم يحرّر — نكتفي بالمزامنة عند التحميل/الحفظ لصورةٍ متسقة).
  void _syncUpdateFields(SystemConfig c) {
    _updEnabled = c.appUpdateEnabled;
    _updForceAll = c.appUpdateForceAll;
    _updVersion.text = c.appUpdateVersion;
    _updUrl.text = c.appUpdateUrl;
    _updNotes.text = c.appUpdateNotes;
    _minVersion.text = c.appMinVersion;
  }

  Future<void> _patch(
    String key,
    Map<String, Object?> patch,
    String doneMsg,
  ) async {
    if (_busy || _loading) return;
    setState(() => _busy = true);
    try {
      final c = await widget.api.setConfig(key, patch);
      if (!mounted) return;
      if (key == 'app_update') _syncUpdateFields(c);
      setState(() {
        _cfg = c;
        _busy = false;
      });
      showToast(context, doneMsg);
    } on AdminApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showToast(context, e.message, error: true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      showToast(
        context,
        'تعذّر تأكيد الحفظ. حدّث الإعدادات للتحقق.',
        error: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'الإعدادات',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            key: const Key('settings-refresh'),
            tooltip: 'تحديث',
            onPressed: _loading || _busy ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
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
    final c = _cfg!;
    return ListView(
      key: const Key('settings-list'),
      padding: const EdgeInsets.all(14),
      children: [
        _trialCard(c),
        const SizedBox(height: 10),
        _graceCard(c),
        const SizedBox(height: 10),
        _r2Card(c),
        const SizedBox(height: 10),
        _enforceCard(c),
        const SizedBox(height: 10),
        _graceCard(c, legacy: true),
        const SizedBox(height: 10),
        _broadcastCard(),
        const SizedBox(height: 10),
        _appUpdateCard(c),
        const SizedBox(height: 10),
        _minVersionCard(c),
        const SizedBox(height: 10),
        _securityCard(),
        const SizedBox(height: 20),
      ],
    );
  }

  // ── التقرير الأمني (المرحلة ١٠) ───────────────────────────────────────────
  Widget _securityCard() {
    final r = _sec;
    return _card(
      title: 'الحالة الأمنية',
      icon: Icons.verified_user_rounded,
      children: [
        if (_secLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (r == null)
          Row(
            children: [
              const Icon(
                Icons.info_outline_rounded,
                size: 18,
                color: Brand.mut,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'تعذّر تحميل التقرير الأمني الآن.',
                  style: TextStyle(fontSize: 12.5, color: Brand.mut),
                ),
              ),
              TextButton(
                key: const Key('sec-retry'),
                onPressed: _loadSecurity,
                child: const Text('إعادة'),
              ),
            ],
          )
        else ...[
          // ملخّص أخضر/أحمر.
          Row(
            children: [
              Icon(
                r.allGreen ? Icons.check_circle_rounded : Icons.error_rounded,
                size: 20,
                color: r.allGreen ? Brand.green : Brand.red,
              ),
              const SizedBox(width: 8),
              Text(
                'اجتاز ${r.passed} من ${r.total} فحصاً',
                key: const Key('sec-summary'),
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final c in r.checks)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    c.ok ? Icons.check_rounded : Icons.close_rounded,
                    size: 16,
                    color: c.ok ? Brand.green : Brand.red,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.label,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          c.detail,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Brand.mut,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          // ── أعلام الإجبار الفرعية + المتأثّرون (المرحلة «و») ──────────────
          const SizedBox(height: 10),
          Container(
            key: const Key('sec-guards'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: Brand.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Brand.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'ضوابط الإجبار الفرعية',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                _guardRow(
                  key: const Key('sec-guard-storage'),
                  label: 'إجبار التخزين',
                  on: r.enforceStorage,
                  over: r.storageOverUsers,
                ),
                _guardRow(
                  key: const Key('sec-guard-clinics'),
                  label: 'إجبار العيادات',
                  on: r.enforceClinics,
                  over: r.clinicsOverUsers,
                ),
                _guardRow(
                  key: const Key('sec-guard-devices'),
                  label: 'إجبار الأجهزة',
                  on: r.enforceDevices,
                  over: r.devicesOverUsers,
                ),
              ],
            ),
          ),
          // تحذير المحجوبين عند تفعيل الإجبار.
          if (r.enforce && r.gatedUsers > 0) ...[
            const SizedBox(height: 10),
            Container(
              key: const Key('sec-gated-warning'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Brand.amber.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Brand.amber.withValues(alpha: .4)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.warning_amber_rounded,
                    size: 18,
                    color: Brand.amber,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'الإجبار مفعَّل و${r.gatedUsers} حساب غير فعّال '
                      '(منتهٍ/بلا كود) سيُمنع عند تحقّقه التالي. راجعهم في '
                      '«المستخدمون» وجدّد أو أرسل أكواداً قبل أن يتأثروا.',
                      style: const TextStyle(fontSize: 11.5, height: 1.5),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              key: const Key('sec-refresh'),
              onPressed: _secLoading ? null : _loadSecurity,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('تحديث الفحص', style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ],
    );
  }

  // سطر ضابطٍ فرعي: التسمية + شارة مفعّل/مطفأ + تلميح المتأثّرين عند وجودهم.
  // مطفأ ومتأثّرون ⇒ تلميح كهرماني (فرصةٌ لمنعٍ مؤجّل)؛ مفعّل ومتأثّرون ⇒
  // أحمر (يُمنعون فعلاً).
  Widget _guardRow({
    required Key key,
    required String label,
    required bool on,
    required int over,
  }) {
    final Color hintColor = on ? Brand.red : Brand.amber;
    return Padding(
      key: key,
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: (on ? Brand.green : Brand.mut).withValues(alpha: .12),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              on ? 'مفعّل' : 'مطفأ',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: on ? Brand.green : Brand.mut,
              ),
            ),
          ),
          if (over > 0) ...[
            const SizedBox(width: 8),
            Icon(Icons.warning_amber_rounded, size: 14, color: hintColor),
            const SizedBox(width: 3),
            Text(
              '$over سيتأثّرون',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: hintColor,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ── الفترة التجريبية ────────────────────────────────────────────────────
  Widget _trialCard(SystemConfig c) => _card(
    title: 'الفترة التجريبية',
    icon: Icons.hourglass_top_rounded,
    children: [
      SwitchListTile(
        key: const Key('trial-enabled'),
        contentPadding: EdgeInsets.zero,
        title: const Text(
          'تفعيل الفترة التجريبية للحسابات الجديدة',
          style: TextStyle(fontSize: 13.5),
        ),
        subtitle: const Text(
          'الحساب الجديد يدخل الفترة التجريبية تلقائياً، وبعد انتهائها '
          'تظهر شاشة التفعيل.',
          style: TextStyle(fontSize: 11.5, color: Brand.mut),
        ),
        value: c.trialEnabled,
        onChanged: _busy
            ? null
            : (v) => _patch('trial', {
                'enabled': v,
              }, v ? 'فُعّلت الفترة التجريبية.' : 'أُوقفت الفترة التجريبية.'),
      ),
      const Divider(height: 18),
      const Text(
        'مدة الفترة التجريبية',
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 8),
      Opacity(
        opacity: c.trialEnabled ? 1 : .5,
        child: Wrap(
          spacing: 8,
          children: [
            for (final d in const [7, 14, 30, 60, 90])
              ChoiceChip(
                key: Key('trial-days-$d'),
                label: Text('$d يوماً', style: const TextStyle(fontSize: 12)),
                selected: c.trialDays == d,
                onSelected: (!c.trialEnabled || _busy)
                    ? null
                    : (_) => _patch('trial', {
                        'days': d,
                      }, 'مدة الفترة التجريبية: $d يوماً.'),
              ),
            ActionChip(
              key: const Key('trial-days-custom'),
              avatar: const Icon(Icons.edit_rounded, size: 15),
              label: const Text('مخصّص', style: TextStyle(fontSize: 12)),
              onPressed: (!c.trialEnabled || _busy) ? null : _customDays,
            ),
          ],
        ),
      ),
      const SizedBox(height: 6),
      Text(
        'الحالي: ${c.trialDays} يوماً',
        key: const Key('trial-days-current'),
        style: const TextStyle(fontSize: 11.5, color: Brand.mut),
      ),
    ],
  );

  Future<void> _customDays() async {
    final ctl = TextEditingController(text: '${_cfg!.trialDays}');
    final days = await showDialog<int>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('مدة مخصّصة', style: TextStyle(fontSize: 16)),
        content: TextField(
          key: const Key('trial-custom-field'),
          controller: ctl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'عدد الأيام (1–365)'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () {
              final n = int.tryParse(ctl.text.trim()) ?? 0;
              if (n < 1 || n > 365) return;
              Navigator.pop(d, n);
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (days != null) {
      await _patch('trial', {
        'days': days,
      }, 'مدة الفترة التجريبية: $days يوماً.');
    }
  }

  // ── فترة السماح دون اتصال ────────────────────────────────────────────────

  Widget _graceCard(SystemConfig c, {bool legacy = false}) {
    final current = legacy ? c.writeGraceDays : c.graceDays;
    final prefix = legacy ? 'write-grace' : 'grace';
    final title = legacy ? 'مزامنة الأعمال السابقة' : 'فترة السماح دون اتصال';
    Future<void> save(int days) async {
      if (days == current || _busy || _loading) return;
      await _patch(legacy ? 'gate' : 'license', {
        legacy ? 'grace_write_days' : 'grace_days': days,
      }, days == 0 ? 'أُلغيت المهلة.' : 'حُفظت المهلة لمدة $days يومًا.');
    }

    return _card(
      title: title,
      icon: legacy ? Icons.history_rounded : Icons.wifi_off_rounded,
      children: [
        Text(
          legacy
              ? 'مهلة الخادم لإتمام أعمال سابقة بعد انتهاء الاشتراك في الإصدارات القديمة. يبقى التطبيق المحدّث للقراءة فقط حتى التجديد.'
              : 'تبدأ المهلة من آخر تحقق ناجح من الاشتراك. يصل التغيير إلى الجهاز عند اتصاله وتحققه من جديد.',
          style: const TextStyle(fontSize: 12, color: Brand.mut),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final d in const [1, 3, 7, 14, 30])
              ChoiceChip(
                key: Key('$prefix-days-$d'),
                label: Text('$d يوماً', style: const TextStyle(fontSize: 12)),
                selected: current == d,
                onSelected: _busy ? null : (_) => save(d),
              ),
            ActionChip(
              key: Key('$prefix-custom'),
              avatar: const Icon(Icons.edit_rounded, size: 15),
              label: const Text('مخصّص'),
              onPressed: _busy
                  ? null
                  : () async {
                      final n = await _customGrace(title, current);
                      if (mounted && n != null) await save(n);
                    },
            ),
          ],
        ),
        Text(
          current == 0 ? 'بلا مهلة' : 'المدة الحالية $current يومًا',
          key: Key('$prefix-current'),
          style: const TextStyle(color: Brand.brand700),
        ),
      ],
    );
  }

  Future<int?> _customGrace(String title, int current) {
    final form = GlobalKey<FormState>();
    int? value;
    return showDialog<int>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: Form(
          key: form,
          child: TextFormField(
            key: const Key('grace-custom-field'),
            initialValue: '$current',
            keyboardType: TextInputType.number,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'عدد الأيام',
              helperText: 'أدخل صفرًا لإلغاء المهلة',
            ),
            validator: (raw) {
              final ascii = (raw ?? '').trim().replaceAllMapped(
                RegExp('[٠-٩۰-۹]'),
                (m) => (m[0]!.codeUnitAt(0) & 15).toString(),
              );
              if (!RegExp(r'^[0-9]{1,8}$').hasMatch(ascii)) {
                return 'أدخل عددًا صحيحًا من 0 إلى 99999999';
              }
              value = int.parse(ascii);
              return null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('grace-custom-save'),
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(dialog, value);
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
  }

  // ── حالة R2 ─────────────────────────────────────────────────────────────
  Widget _r2Card(SystemConfig c) => _card(
    title: 'تخزين Cloudflare R2',
    icon: Icons.cloud_rounded,
    children: [
      Row(
        children: [
          Icon(
            c.r2Configured
                ? Icons.check_circle_rounded
                : Icons.link_off_rounded,
            size: 18,
            color: c.r2Configured ? Brand.green : Brand.amber,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              c.r2Configured
                  ? 'مضبوط — أرقام R2 الكاملة تظهر في لوحة النظرة العامة.'
                  : 'غير مضبوط — الأرقام الكاملة تحتاج ربط رمز Cloudflare.',
              key: const Key('r2-status'),
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
        ],
      ),
    ],
  );

  // ── المفتاح الرئيسي: بوابة الإجبار ───────────────────────────────────────
  Widget _enforceCard(SystemConfig c) => Container(
    decoration: BoxDecoration(
      color: c.enforce ? Brand.red.withValues(alpha: .05) : Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(
        color: c.enforce
            ? Brand.red.withValues(alpha: .4)
            : Brand.gold.withValues(alpha: .5),
        width: 1.2,
      ),
    ),
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.gpp_maybe_rounded,
              size: 18,
              color: c.enforce ? Brand.red : Brand.gold,
            ),
            const SizedBox(width: 6),
            const Text(
              'بوابة الإجبار (المفتاح الرئيسي)',
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          c.enforce
              ? '⚠ الإجبار مفعَّل: التطبيق يمنع الاشتراكات غير الفعّالة '
                    'ويرفض مزامنتها. تأكد أنك وزّعت الأكواد أولاً.'
              : 'الإجبار مطفأ: كل الوظائف مفتوحة للجميع — النظام لا يمنع '
                    'شيئاً بعد. فعّله فقط بعد توزيع أكواد التفعيل.',
          style: TextStyle(
            fontSize: 12,
            height: 1.6,
            color: c.enforce ? Brand.red : Brand.mut,
          ),
        ),
        const SizedBox(height: 10),
        // Material شفاف: الحاوية الملوّنة أعلاه تخفي حبر ListTile وإلا
        // (تأكيد Flutter). الشفافية تُبقي خلفية البطاقة كما هي.
        Material(
          type: MaterialType.transparency,
          child: SwitchListTile(
            key: const Key('enforce-toggle'),
            contentPadding: EdgeInsets.zero,
            activeThumbColor: Brand.red,
            title: Text(
              c.enforce ? 'الإجبار مفعَّل' : 'الإجبار مطفأ',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            ),
            value: c.enforce,
            onChanged: _busy ? null : (v) => _confirmEnforce(v),
          ),
        ),
      ],
    ),
  );

  Future<void> _confirmEnforce(bool on) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        key: const Key('enforce-confirm'),
        title: Text(
          on ? 'تفعيل الإجبار؟' : 'إيقاف الإجبار؟',
          style: const TextStyle(fontSize: 16),
        ),
        content: Text(
          on
              ? 'سيبدأ التطبيق فوراً بمنع كل حسابٍ غير فعّال (منتهٍ/بلا كود) '
                    'من الاستخدام والمزامنة. تأكد أن مستخدميك الحاليين لديهم '
                    'اشتراكات فعّالة وأنك وزّعت الأكواد.'
              : 'ستعود كل الوظائف مفتوحةً للجميع بلا أي منع.',
          style: const TextStyle(fontSize: 13.5, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('enforce-confirm-yes'),
            style: FilledButton.styleFrom(
              backgroundColor: on ? Brand.red : Brand.brand,
            ),
            onPressed: () => Navigator.pop(d, true),
            child: Text(on ? 'نعم، فعّل الإجبار' : 'أوقف الإجبار'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _patch('gate', {
        'enforce': on,
      }, on ? 'فُعّلت بوابة الإجبار.' : 'أُوقفت بوابة الإجبار.');
    }
  }

  // ── المرحلة هـ: البثّ الجماعي ────────────────────────────────────────────
  Widget _broadcastCard() => Card(
    key: const Key('broadcast-card'),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.campaign_rounded,
                size: 17,
                color: Brand.brand700,
              ),
              const SizedBox(width: 6),
              const Text(
                'بثّ جماعي',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'إرسال إشعارٍ واحد لكل المستخدمين دفعةً واحدة (عنوان/نص وحقول '
            'اختيارية: صورة وزر إجراء برابط).',
            style: TextStyle(fontSize: 11.5, color: Brand.mut),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton.icon(
              key: const Key('broadcast-open'),
              onPressed: _busy ? null : _openBroadcast,
              icon: const Icon(Icons.send_rounded, size: 16),
              label: const Text('إنشاء بثّ'),
            ),
          ),
        ],
      ),
    ),
  );

  Future<void> _openBroadcast() async {
    final title = TextEditingController();
    final body = TextEditingController();
    final image = TextEditingController();
    final label = TextEditingController();
    final link = TextEditingController();
    final sent = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        key: const Key('broadcast-dialog'),
        title: const Text(
          'بثّ جماعي لكل المستخدمين',
          style: TextStyle(fontSize: 16),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('bc-title'),
                controller: title,
                decoration: const InputDecoration(labelText: 'العنوان'),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('bc-body'),
                controller: body,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'النص'),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('bc-image'),
                controller: image,
                decoration: const InputDecoration(
                  labelText: 'رابط صورة (اختياري)',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('bc-label'),
                controller: label,
                decoration: const InputDecoration(
                  labelText: 'عنوان زر الإجراء (اختياري)',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('bc-link'),
                controller: link,
                decoration: const InputDecoration(
                  labelText: 'رابط زر الإجراء (اختياري)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('bc-send'),
            onPressed: () => Navigator.pop(d, true),
            child: const Text('إرسال البثّ'),
          ),
        ],
      ),
    );
    if (sent != true) return;
    if (!mounted) return;
    if (title.text.trim().isEmpty) {
      showToast(context, 'العنوان مطلوب.', error: true);
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final count = await widget.api.broadcastNotification(
        title.text.trim(),
        body.text.trim(),
        'broadcast',
        imageUrl: image.text.trim(),
        actionLabel: label.text.trim(),
        actionUrl: link.text.trim(),
      );
      if (!mounted) return;
      setState(() => _busy = false);
      showToast(context, 'أُرسل البثّ إلى $count مستخدماً.');
    } on AdminApiException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showToast(context, e.message, error: true);
    }
  }

  // ── المرحلة هـ: تحديث التطبيق ─────────────────────────────────────────────
  Widget _appUpdateCard(SystemConfig c) => Card(
    key: const Key('appupdate-card'),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.system_update_rounded,
                size: 17,
                color: Brand.brand700,
              ),
              const SizedBox(width: 6),
              const Text(
                'تحديث التطبيق',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              key: const Key('appupdate-enabled'),
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'عرض لافتة التحديث داخل التطبيق',
                style: TextStyle(fontSize: 13.5),
              ),
              subtitle: const Text(
                'عند التفعيل يرى المستخدمون دعوةً للتحديث بالإصدار والرابط '
                'والملاحظات أدناه.',
                style: TextStyle(fontSize: 11.5, color: Brand.mut),
              ),
              value: _updEnabled,
              onChanged: _busy ? null : (v) => setState(() => _updEnabled = v),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('appupdate-version'),
            controller: _updVersion,
            decoration: const InputDecoration(
              labelText: 'الإصدار (مثال: 1.2.0)',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('appupdate-url'),
            controller: _updUrl,
            decoration: const InputDecoration(labelText: 'رابط التحديث'),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('appupdate-notes'),
            controller: _updNotes,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'ملاحظات الإصدار'),
          ),
          const SizedBox(height: 12),
          // م196 — «إرسال إشعار التحديث لكل النسخ» (قرار المالك).
          CheckboxListTile(
            key: const Key('upd-force-all'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _updForceAll,
            onChanged: _busy
                ? null
                : (v) => setState(() => _updForceAll = v == true),
            title: const Text(
              'إرسال إشعار التحديث لكل النسخ',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              _updForceAll
                  ? 'عند تفعيله، يتم إرسال الإشعار لجميع النسخ بغض النظر '
                        'عن رقم الإصدار.'
                  : 'عند تعطيله، يظهر الإشعار فقط للنسخ الأقدم من الإصدار '
                        'المحدد.',
              style: const TextStyle(fontSize: 11),
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton.icon(
              key: const Key('appupdate-save'),
              onPressed: _busy ? null : _saveAppUpdate,
              icon: const Icon(Icons.save_rounded, size: 16),
              label: const Text('حفظ إعداد التحديث'),
            ),
          ),
        ],
      ),
    ),
  );

  // ── م274/و-3: الحدُّ الأدنى المُلزِم للنسخة ──────────────────────────────
  //
  //  🔴 **هذا ليس إشعاراً — هذا مفتاحُ منعٍ.** من نسختُه أقدمُ من القيمة
  //  المكتوبة هنا **لا يستطيع فتحَ التطبيق** حتى يُحدّث. وهو لازمٌ حين
  //  تتغيّر صيغةُ بياناتٍ أو تُسدُّ ثغرةٌ أمنية: نسخةٌ قديمةٌ تظلّ تكتب
  //  بصيغةٍ لم تعد مفهومة، والعطلُ يظهر عند **غير صاحبها**.
  //
  //  ولذلك ثلاثةُ فوارقَ عن بقية الحقول:
  //    ١) **بطاقةٌ مستقلّةٌ بلونِ تحذير** لا حقلٌ مدفونٌ بين حقول الإشعار.
  //    ٢) **زرُّ حفظٍ خاصٌّ بها** — لا يُحفظ ضمناً مع «حفظ إعداد التحديث».
  //    ٣) **تأكيدٌ صريحٌ يذكر العاقبة** قبل التفعيل، وتأكيدٌ آخرُ للإلغاء.
  //
  //  وجانبُ التطبيق يفشل **مفتوحاً**: تعذُّرُ الجلب أو قيمةٌ غيرُ مفهومةٍ
  //  أو حقلٌ فارغٌ ⇒ لا حجب. فالخطرُ الوحيدُ هو قيمةٌ صحيحةٌ كُتبت خطأً —
  //  وهذا ما يحرسه التأكيد.
  Widget _minVersionCard(SystemConfig c) {
    final active = c.appMinVersion.trim().isNotEmpty;
    return Card(
      key: const Key('minversion-card'),
      color: active ? const Color(0xFFFFF4F2) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.block_rounded,
                  size: 17,
                  color: active ? Brand.red : Brand.mut,
                ),
                const SizedBox(width: 6),
                const Text(
                  'أدنى نسخة مدعومة (حجب)',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: active ? Brand.red : Brand.mut,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    active ? 'الحجب مفعَّل' : 'معطَّل',
                    key: const Key('minversion-state'),
                    style: const TextStyle(
                      fontSize: 11,
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'من نسخته أقدم من هذا الرقم لن يستطيع فتح التطبيق حتى يُحدّث — '
              'لا تنبيه بل منع. استعمله فقط عند تغيير صيغة بيانات أو سدّ '
              'ثغرة أمنية. اتركه فارغاً ليُعطَّل الحجب تماماً.',
              style: TextStyle(fontSize: 11.5, color: Brand.mut),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('minversion-field'),
              controller: _minVersion,
              decoration: const InputDecoration(
                labelText: 'أدنى نسخة مدعومة (مثال: 1.0.2262)',
                helperText: 'فارغ = لا حجب',
              ),
            ),
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.icon(
                key: const Key('minversion-save'),
                style: FilledButton.styleFrom(backgroundColor: Brand.red),
                onPressed: _busy ? null : _saveMinVersion,
                icon: const Icon(Icons.save_rounded, size: 16),
                label: const Text('حفظ حدّ الحجب'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _saveMinVersion() async {
    final v = _minVersion.text.trim();
    final clearing = v.isEmpty;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('minversion-confirm'),
        title: Text(clearing ? 'إلغاء الحجب؟' : 'تفعيل الحجب؟'),
        content: Text(
          clearing
              ? 'سيُلغى الحدُّ الأدنى، فيستطيع أصحابُ كلِّ النسخ الدخول.'
              : 'كلُّ من نسخته أقدم من «$v» لن يستطيع فتح التطبيق حتى '
                    'يُحدّث. تأكّد أن الرقم صحيح وأن رابط التحديث يعمل.',
          style: const TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            key: const Key('minversion-confirm-ok'),
            style: FilledButton.styleFrom(
              backgroundColor: clearing ? null : Brand.red,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(clearing ? 'إلغاء الحجب' : 'نعم، فعّل الحجب'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    // 🔴 يُرسَل **وحدَه** — والخادمُ يدمج تصحيحياً، فلا تُمسّ بقيةُ حقول
    // `app_update` ولا يُلمس هذا الحقلُ من زرِّ الإشعار.
    await _patch('app_update', {
      'min_version': v,
    }, clearing ? 'أُلغي حدُّ الحجب.' : 'فُعِّل حدُّ الحجب عند $v.');
  }

  Future<void> _saveAppUpdate() => _patch('app_update', {
    'enabled': _updEnabled,
    'version': _updVersion.text.trim(),
    'url': _updUrl.text.trim(),
    'notes': _updNotes.text.trim(),
    // م196 — يُدمج تصحيحياً في مفتاح app_update القائم (لا كسر عقد).
    'force_all': _updForceAll,
  }, 'حُفظ إعداد تحديث التطبيق.');

  Widget _card({
    required String title,
    required IconData icon,
    required List<Widget> children,
  }) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: Brand.brand700),
              const SizedBox(width: 6),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    ),
  );
}
