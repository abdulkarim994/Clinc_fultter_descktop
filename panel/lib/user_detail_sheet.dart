/// ورقة تفاصيل المستخدم وعملياته — قلب المرحلة ٢.
///
/// كل العمليات المطلوبة في مواصفة المالك، موصولة بدوال النظام المعتمد:
/// الحالة (تجميد/حظر/تفعيل) · الاشتراك (خطة/انتهاء/إعادة تعيين/نقل) ·
/// الحدود (عيادات/أجهزة/تخزين/رفع صور) · التواصل (إشعار/رسالة) ·
/// الأجهزة (قائمة + إبطال) · السجلات (نشاط/عمليات) · الخطر (خروج
/// إجباري/حذف نهائي بتأكيد كتابي).
///
/// «إعادة المزامنة» الوحيدة المتروكة عمداً: لا دالة لها على الخادم —
/// المزامنة تلقائية في تطبيق العيادة ولا تحتاج دفعاً إدارياً.
library;

import 'package:flutter/material.dart';

import 'admin_api.dart';
import 'brand.dart';
import 'toast.dart';
import 'stats_models.dart' show humanBytes;
import 'staff_secret.dart';
import 'ui_kit.dart' show Gap, LimitState, limitColor, limitStateOf;
import 'user_models.dart';

/// يفتح الورقة ويعيد true إن نُفِّذت عملية تغيّر البيانات (فيُنعش الأب).
Future<bool?> showUserDetailSheet(
  BuildContext context,
  AdminApi api,
  UserRow user,
) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Brand.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _UserDetailSheet(api: api, user: user),
  );
}

class _UserDetailSheet extends StatefulWidget {
  const _UserDetailSheet({required this.api, required this.user});
  final AdminApi api;
  final UserRow user;

  @override
  State<_UserDetailSheet> createState() => _UserDetailSheetState();
}

class _UserDetailSheetState extends State<_UserDetailSheet> {
  bool _changed = false;
  bool _busy = false;

  // ── م8: التجديد والترقية ──
  List<PlanRow>? _plans; // الخطط النشطة لخيار الترقية (تُحمَّل عند الفتح)
  int _chipDays = 90;
  final _customDaysCtl = TextEditingController();
  String? _renewPlan; // null = إبقاء الخطة الحالية
  bool _fromNow = false;

  /// تجسيد نتيجة التجديد فوراً في البطاقة دون إعادة فتح الورقة.
  String? _statusOverride;
  String? _planOverride;
  DateTime? _expiryOverride;

  /// م350 — صفُّ المستخدم الحيُّ: يبدأ بما وصل من القائمة ويُستبدل بصفِّ
  /// الخادم بعد كلِّ عمليةٍ ناجحة ([_refreshUser]) — فالرأسُ والحواراتُ تقرأ
  /// **الحقيقةَ** لا القيمَ التي فُتحت بها الورقة.
  late UserRow _u = widget.user;
  UserRow get u => _u;

  DateTime? get _effExpiry => _expiryOverride ?? u.expiresAt;
  String get _effPlan =>
      _planOverride ?? (u.planCode.isEmpty ? '—' : u.planCode);
  String get _effStatusLabel => _statusOverride == null ? u.statusLabel : 'نشط';

  /// المدة الفعالة: الحقل المخصص يغلب الرقاقات إن مُلئ.
  int get _renewDays => int.tryParse(_customDaysCtl.text.trim()) ?? _chipDays;

  /// معاينة الانتهاء الجديد بنفس دلالة الخادم تماماً.
  DateTime get _previewExpiry {
    final now = DateTime.now();
    final cur = _effExpiry;
    final base = (_fromNow || cur == null || cur.isBefore(now)) ? now : cur;
    return base.add(Duration(days: _renewDays));
  }

  @override
  void initState() {
    super.initState();
    if (!u.hasCounts) _fetchInitialCounts();
    // تحميل الخطط لخيار الترقية — فشله لا يعطل الورقة (يخفي الخيار فقط).
    widget.api
        .listPlans()
        .then((p) {
          if (mounted) setState(() => _plans = p);
        })
        .catchError((_) {});
  }

  @override
  void dispose() {
    _customDaysCtl.dispose();
    super.dispose();
  }

  /// تنفيذ عملية بتغذية راجعة موحدة: تعطيل أثناء التنفيذ + رسالة نجاح/فشل.
  Future<void> _run(String doneMsg, Future<void> Function() op) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await op();
      _changed = true;
      _snack(doneMsg);
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
    } catch (e) {
      _snack('خطأ غير متوقع: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    // م349 — كان SnackBar داخل Scaffold الشاشة الخلفية فتغطّيه هذه الورقة
    // نفسُها. الآن على الطبقة الجذرية فوق الورقة والحوارات والتبويبات.
    showToast(context, msg, error: error);
  }

  // ═══ م350 — نافذةُ نجاحٍ وسطَ الشاشة + إنعاشُ الصفِّ من الخادم ═══
  //
  // بلاغُ المالك: «عند تطبيقها تطلع نافذة منبثقة وسط الشاشة بدل الإشعار …
  // ما بتطلع لحتى تطلع بشكل حقيقي، وبمجرد إغلاق النافذة بتحدّث المعلومات
  // أعلى الشاشة بشكل فعلي». فالنافذةُ **بعد** نجاح الخادم فقط، والإنعاشُ من
  // `admin_user_row` لا من قيمٍ محلية — ومَن يفتح حوارَ الحدود بعدها يجد
  // القيمَ الجديدة فعلاً (كان يقرأ الصفَّ القديم).

  /// ينفّذ [op]، وعند النجاح يعرض نافذةَ نجاحٍ بالتفاصيل ثم يُنعش الصفّ.
  Future<void> _runCelebrate({
    required String title,
    required String intro,
    required List<(String, String)> rows,
    required Future<void> Function() op,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await op();
      _changed = true;
      await _successDialog(title: title, intro: intro, rows: rows);
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
    } catch (e) {
      _snack('خطأ غير متوقع: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// نافذةٌ وسطَ الشاشة تذكر المستخدمَ وما تغيّر — ثم إنعاشٌ من الخادم.
  Future<void> _successDialog({
    required String title,
    required String intro,
    required List<(String, String)> rows,
  }) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        key: const Key('op-success'),
        icon: const Icon(
          Icons.check_circle_rounded,
          color: Brand.green,
          size: 40,
        ),
        title: Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              intro,
              key: const Key('op-success-intro'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, height: 1.6),
            ),
            const SizedBox(height: 12),
            for (final r in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Text(
                      r.$1,
                      style: const TextStyle(fontSize: 12, color: Brand.mut),
                    ),
                    const Spacer(),
                    Text(
                      r.$2,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        actions: [
          FilledButton(
            key: const Key('op-success-ok'),
            onPressed: () => Navigator.pop(c),
            child: const Text('تم'),
          ),
        ],
      ),
    );
    await _refreshUser();
  }

  /// يجلب صفَّ المستخدم من الخادم ويستبدل به الحاليَّ (ويُسقط القيمَ المحلية
  /// المؤقّتة). أفضلُ جهد: فشلُه يُبقي ما لدينا ويُعلن.
  Future<void> _fetchInitialCounts() async {
    final initial = u;
    try {
      final row = await widget.api.userRow(initial.userId);
      if (mounted &&
          !_busy &&
          !_changed &&
          identical(initial, u) &&
          row.userId == initial.userId) {
        setState(() => _u = row);
      }
    } catch (_) {
      // Keep the verified identity and leave missing totals explicitly unknown.
    }
  }

  Future<void> _refreshUser() async {
    try {
      final fresh = await widget.api.userRow(u.userId);
      if (!mounted) return;
      setState(() {
        _u = fresh;
        _statusOverride = null;
        _planOverride = null;
        _expiryOverride = null;
      });
    } on AdminApiException catch (e) {
      _snack(
        'تمّت العملية، لكن تعذّر تحديث البيانات: ${e.message}',
        error: true,
      );
    } catch (_) {
      _snack('تمّت العملية، لكن تعذّر تحديث البيانات.', error: true);
    }
  }

  /// «قبل → بعد» — وإن لم يتغيّر فالقيمةُ وحدَها.
  static String _diff(String before, String after) =>
      before == after ? after : '$before → $after';

  /// تأكيد بسيط بنقرتين للعمليات المتوسطة الخطورة.
  Future<bool> _confirm(
    String title,
    String body, {
    String yes = 'تأكيد',
    Color color = Brand.brand,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 16)),
        content: Text(body, style: const TextStyle(fontSize: 13.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: color,
              minimumSize: const Size(90, 42),
            ),
            onPressed: () => Navigator.pop(c, true),
            child: Text(yes),
          ),
        ],
      ),
    );
    return ok == true;
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: .88,
      maxChildSize: .95,
      minChildSize: .5,
      builder: (context, scroll) => Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: Brand.line,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: ListView(
              key: const Key('user-sheet'),
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 30),
              children: [
                _header(),
                const SizedBox(height: 10),
                _infoCard(),
                const SizedBox(height: 12),
                _renewalCard(),
                _section('الحالة', Icons.toggle_on_rounded, _statusActions()),
                _section(
                  'الاشتراك',
                  Icons.workspace_premium_rounded,
                  _subscriptionActions(),
                ),
                _section(
                  'الحدود والصلاحيات',
                  Icons.tune_rounded,
                  _limitsActions(),
                ),
                _section(
                  'التواصل',
                  Icons.notifications_active_rounded,
                  _messagingActions(),
                ),
                _section('الأجهزة', Icons.devices_rounded, [
                  _actionTile(
                    key: const Key('op-devices'),
                    icon: Icons.devices_other_rounded,
                    label: 'عرض الأجهزة وإبطالها',
                    onTap: _showDevices,
                  ),
                  // م194 — بعد «الخروج من كل الأجهزة»: مَن التقط الإبطال
                  // فعلاً ومَن ما يزال أوفلاين بجلسته القديمة.
                  _actionTile(
                    key: const Key('op-session-state'),
                    icon: Icons.verified_user_rounded,
                    label: 'حالة الجلسات (بعد الخروج الإجباري)',
                    onTap: _showSessionState,
                  ),
                ]),
                _section('السجلات', Icons.receipt_long_rounded, [
                  _actionTile(
                    key: const Key('op-activity'),
                    icon: Icons.timeline_rounded,
                    label: 'سجل النشاط (من تطبيق العيادة)',
                    onTap: () => _showLogs(
                      'سجل النشاط',
                      () => widget.api.userActivity(u.userId),
                    ),
                  ),
                  _actionTile(
                    key: const Key('op-audit'),
                    icon: Icons.admin_panel_settings_rounded,
                    label: 'سجل العمليات الإدارية عليه',
                    onTap: () => _showLogs(
                      'سجل العمليات الإدارية',
                      () => widget.api.userAudit(u.userId),
                    ),
                  ),
                ]),
                _section(
                  'منطقة الخطر',
                  Icons.warning_amber_rounded,
                  _dangerActions(),
                  danger: true,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── الرأس والمعلومات ─────────────────────────────────────────────────────

  Widget _header() {
    return Row(
      children: [
        CircleAvatar(
          radius: 24,
          backgroundColor: Brand.brand.withValues(alpha: .12),
          child: Text(
            u.fullName.isEmpty ? '؟' : u.fullName.characters.first,
            style: const TextStyle(
              fontSize: 20,
              color: Brand.brand700,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                u.fullName.isEmpty ? '(بلا اسم)' : u.fullName,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                u.email,
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.right,
                style: const TextStyle(fontSize: 12.5, color: Brand.mut),
              ),
            ],
          ),
        ),
        IconButton(
          onPressed: () => Navigator.pop(context, _changed),
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );
  }

  // ═══ م351 — رأسُ المعلومات: تسلسلٌ بصريٌّ بدل 13 معلومةً في Wrap واحد ═══
  //
  // بلاغُ المالك: «المعلومات أوّل الشاشة فايتة ببعضها … بدي الترتيب دقيق جداً
  // وحديث». الجذرُ: `Wrap` واحدٌ يحشد الحالةَ والتواريخَ والأعدادَ والحدودَ
  // بحجمٍ واحدٍ بلا تجميعٍ ولا محاذاة. الآن أربعُ طبقاتٍ يفصل بينها خطّ:
  //   ١) شريطُ الحالة (الحالة · الخطة · الانتهاء + المتبقّي)
  //   ٢) المؤشرات (العيادات · المرضى · الصور) — أرقامٌ كبيرةٌ محاذاة
  //   ٣) الاستهلاكُ مقابل الحدّ (الأجهزة · التخزين) — «س من ص» بشريط
  //   ٤) الجهازُ والاتصال — جدولٌ صغيرٌ محاذى (منصة · دخول · ظهور · IP · تسجيل)

  Widget _infoCard() {
    String d(DateTime? t) => t == null ? '—' : t.toString().substring(0, 16);
    String day(DateTime? t) => t == null ? '—' : t.toString().substring(0, 10);
    final expiry = _effExpiry;
    final daysLeft = expiry?.difference(DateTime.now()).inDays;
    final status = _effStatusLabel;
    final statusColor = switch (status) {
      'نشط' => Brand.green,
      'محظور' => Brand.red,
      'مجمَّد' || 'مجمد' => Brand.amber,
      'منتهٍ' || 'منتهي' => Brand.red,
      _ => Brand.mut,
    };
    final expiryHint = daysLeft == null
        ? null
        : daysLeft < 0
        ? 'منتهٍ منذ ${-daysLeft} يوماً'
        : 'بعد $daysLeft يوماً';
    final quota = u.storageLimitBytes;
    return Card(
      child: Padding(
        padding: EdgeInsets.all(Gap.pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ١) شريطُ الحالة
            Row(
              key: const Key('info-status-strip'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _tile(
                    'الحالة',
                    status,
                    key: const Key('info-status'),
                    pillColor: statusColor,
                  ),
                ),
                Expanded(
                  child: _tile('الخطة', _effPlan, key: const Key('info-plan')),
                ),
                Expanded(
                  child: _tile(
                    'الانتهاء',
                    day(expiry),
                    key: const Key('info-expiry'),
                    hint: expiryHint,
                    hintColor: (daysLeft != null && daysLeft < 7)
                        ? Brand.red
                        : Brand.mut,
                  ),
                ),
              ],
            ),
            _hr(),
            // ٢) المؤشرات
            if (!u.hasCounts)
              TextButton(
                onPressed: _fetchInitialCounts,
                child: const Text('تحديث إحصاءات الاستخدام'),
              )
            else
              Row(
                key: const Key('info-kpis'),
                children: [
                  Expanded(
                    child: _kpi(
                      'العيادات',
                      u.clinics,
                      allowed: u.maxClinics,
                      key: const Key('kpi-clinics'),
                    ),
                  ),
                  Expanded(
                    child: _kpi(
                      'المرضى',
                      u.patients,
                      key: const Key('kpi-patients'),
                    ),
                  ),
                  Expanded(
                    child: _kpi(
                      'الصور',
                      u.xrays,
                      sub: humanBytes(u.storageUsed),
                      key: const Key('kpi-xrays'),
                    ),
                  ),
                ],
              ),
            _hr(),
            // ٣) الاستهلاكُ مقابل الحدّ
            _usageRow(
              'الأجهزة',
              used: u.deviceCount,
              allowed: u.maxDevices,
              key: const Key('usage-devices'),
            ),
            SizedBox(height: Gap.item),
            _usageRow(
              'التخزين',
              used: u.storageUsed,
              allowed: quota,
              fmt: humanBytes,
              unknownLabel: 'من الخطة',
              key: const Key('usage-storage'),
            ),
            _hr(),
            // ٤) الجهازُ والاتصال
            _kvGrid(
              key: const Key('info-connection'),
              rows: [
                (
                  'المنصة',
                  [
                    u.platform,
                    u.appVersion,
                  ].where((s) => s.isNotEmpty).join(' · '),
                ),
                ('آخر دخول', d(u.lastLogin)),
                ('آخر ظهور', d(u.lastSeen)),
                ('آخر IP', u.lastIp.isEmpty ? '—' : u.lastIp),
                ('التسجيل', d(u.createdAt)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _hr() => Padding(
    padding: EdgeInsets.symmetric(vertical: Gap.item + 2),
    child: const Divider(height: 1, color: Brand.line),
  );

  /// خانةُ شريط الحالة: عنوانٌ صغيرٌ فوق قيمةٍ (أو رقاقةٍ ملوّنة) وتلميحٍ اختياري.
  Widget _tile(
    String label,
    String value, {
    Key? key,
    Color? pillColor,
    String? hint,
    Color hintColor = Brand.mut,
  }) {
    return Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 10.5, color: Brand.mut)),
        SizedBox(height: Gap.tight),
        if (pillColor != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: pillColor.withValues(alpha: .12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                color: pillColor,
              ),
            ),
          )
        else
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
          ),
        if (hint != null) ...[
          SizedBox(height: Gap.tight),
          Text(hint, style: TextStyle(fontSize: 10.5, color: hintColor)),
        ],
      ],
    );
  }

  /// مؤشرٌ برقمٍ كبير — ومع [allowed] يُقرأ «س من ص» ويتلوّن عند التجاوز.
  Widget _kpi(String label, int value, {Key? key, int? allowed, String? sub}) {
    final st = allowed == null
        ? LimitState.unknown
        : limitStateOf(value, allowed);
    final over = st == LimitState.over;
    return Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 10.5, color: Brand.mut)),
        SizedBox(height: Gap.tight),
        Text(
          allowed == null || allowed <= 0 ? '$value' : '$value من $allowed',
          textDirection: TextDirection.rtl,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: over ? Brand.red : Brand.ink,
          ),
        ),
        if (sub != null || over)
          Text(
            over ? 'فوق حدّ الخطة' : sub!,
            style: TextStyle(
              fontSize: 10.5,
              color: over ? Brand.red : Brand.mut,
            ),
          ),
      ],
    );
  }

  /// صفُّ استهلاكٍ: «س من ص» + شريطُ نسبةٍ يتلوّن بحالة الحدّ.
  Widget _usageRow(
    String label, {
    required int used,
    required int? allowed,
    String Function(int)? fmt,
    String unknownLabel = '∞',
    Key? key,
  }) {
    String f(int v) => fmt == null ? '$v' : fmt(v);
    final known = allowed != null && allowed > 0;
    final st = known ? limitStateOf(used, allowed) : LimitState.unknown;
    final c = limitColor(st);
    final ratio = known ? (used / allowed).clamp(0.0, 1.0) : 0.0;
    return Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(label, style: const TextStyle(fontSize: 12, color: Brand.mut)),
            const Spacer(),
            Text(
              known
                  ? '${f(used)} من ${f(allowed)}'
                  : '${f(used)} · $unknownLabel',
              textDirection: TextDirection.rtl,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                color: st == LimitState.unknown ? Brand.ink : c,
              ),
            ),
          ],
        ),
        SizedBox(height: Gap.tight),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: known ? ratio : 0,
            minHeight: 5,
            backgroundColor: Brand.line,
            color: c,
          ),
        ),
      ],
    );
  }

  /// جدولُ (مفتاح: قيمة) بعمودَين محاذيَين — لا Wrap يتراقص.
  Widget _kvGrid({required List<(String, String)> rows, Key? key}) {
    return Table(
      key: key,
      columnWidths: const {0: IntrinsicColumnWidth(), 1: FlexColumnWidth()},
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        for (final r in rows)
          TableRow(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  r.$1,
                  style: const TextStyle(fontSize: 11.5, color: Brand.mut),
                ),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 14),
                child: Text(
                  r.$2.isEmpty ? '—' : r.$2,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }

  // ── م8: بطاقة التجديد والترقية ───────────────────────────────────────────

  Widget _renewalCard() {
    final d = _previewExpiry;
    final preview =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
    final plans = _plans;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        color: Brand.brand.withValues(alpha: .04),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Brand.brand.withValues(alpha: .25)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(
                    Icons.autorenew_rounded,
                    size: 16,
                    color: Brand.brand700,
                  ),
                  SizedBox(width: 6),
                  Text(
                    'التجديد والترقية',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final n in const [30, 90, 180, 365])
                    ChoiceChip(
                      key: Key('renew-days-$n'),
                      label: Text(
                        '+$n يوماً',
                        style: const TextStyle(fontSize: 12),
                      ),
                      selected:
                          _customDaysCtl.text.trim().isEmpty && _chipDays == n,
                      onSelected: (_) => setState(() {
                        _chipDays = n;
                        _customDaysCtl.clear();
                      }),
                    ),
                  SizedBox(
                    width: 110,
                    child: TextField(
                      key: const Key('renew-custom'),
                      controller: _customDaysCtl,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(fontSize: 12.5),
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'أيام مخصصة',
                        labelStyle: TextStyle(fontSize: 11.5),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ],
              ),
              if (plans != null && plans.isNotEmpty) ...[
                const SizedBox(height: 10),
                DropdownButtonFormField<String?>(
                  key: const Key('renew-plan'),
                  initialValue: _renewPlan,
                  isDense: true,
                  style: const TextStyle(fontSize: 12.5, color: Brand.ink),
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'الخطة مع التجديد',
                    labelStyle: TextStyle(fontSize: 11.5),
                  ),
                  items: [
                    DropdownMenuItem<String?>(
                      value: null,
                      child: Text('إبقاء الحالية ($_effPlan)'),
                    ),
                    for (final p in plans)
                      DropdownMenuItem<String?>(
                        value: p.code,
                        child: Text('${p.name} (${p.code})'),
                      ),
                  ],
                  onChanged: (v) => setState(() => _renewPlan = v),
                ),
              ],
              CheckboxListTile(
                key: const Key('renew-from-now'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text(
                  'التجديد من اليوم (تجاهل المدة المتبقية)',
                  style: TextStyle(fontSize: 12.5),
                ),
                value: _fromNow,
                onChanged: (v) => setState(() => _fromNow = v ?? false),
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'الانتهاء الجديد: $preview',
                      key: const Key('renew-preview'),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Brand.brand700,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    key: const Key('renew-submit'),
                    onPressed: _busy ? null : _renewNow,
                    style: FilledButton.styleFrom(
                      backgroundColor: Brand.brand,
                      minimumSize: const Size(0, 40),
                    ),
                    icon: const Icon(Icons.autorenew_rounded, size: 17),
                    label: const Text('تجديد الآن'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _renewNow() async {
    final days = _renewDays;
    if (days < 1 || days > 3650) {
      _snack('مدة التجديد بين يوم واحد و3650 يوماً.', error: true);
      return;
    }
    final d = _previewExpiry;
    final preview =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
    final planNote = _renewPlan == null
        ? ''
        : '\nالخطة الجديدة: $_renewPlan (بدل $_effPlan).';
    final baseNote = _fromNow
        ? 'من اليوم (المتبقي يُتجاهل عمداً).'
        : 'يضاف على المتبقي إن وُجد.';
    if (!await _confirm(
      'تجديد الاشتراك؟',
      '${u.email}\n+$days يوماً — $baseNote$planNote\n'
          'الانتهاء الجديد: $preview\n'
          'الحالة ستصير «نشط» ويلتقطها التطبيق في التحقق التالي.',
      yes: 'تجديد',
    )) {
      return;
    }
    // مثل _run لكن رسالة النجاح من **نتيجة الخادم** لا من المعاينة المحلية.
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final r = await widget.api.renewSubscription(
        u.userId,
        days: days,
        plan: _renewPlan,
        fromNow: _fromNow,
      );
      _changed = true;
      if (mounted) {
        setState(() {
          _statusOverride = r.status;
          _planOverride = r.planCode.isEmpty ? null : r.planCode;
          _expiryOverride = r.expiresAt;
          _renewPlan = null;
          _fromNow = false;
          _customDaysCtl.clear();
        });
      }
      final e = r.expiresAt;
      // م350 — نافذةٌ وسطَ الشاشة **بعد** نجاح الخادم، ثم إنعاشُ الرأس منه.
      await _successDialog(
        title: 'تمّ التجديد بنجاح',
        intro:
            'جُدِّد اشتراك ${u.fullName.isEmpty ? u.email : u.fullName} '
            'بنجاح.',
        rows: [
          ('المستخدم', u.email),
          ('الخطة', r.planCode.isEmpty ? _effPlan : r.planCode),
          ('الحالة', 'نشط'),
          ('الانتهاء الجديد', e == null ? '—' : e.toString().substring(0, 10)),
        ],
      );
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
    } catch (e) {
      _snack('خطأ غير متوقع: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── مجموعات العمليات ─────────────────────────────────────────────────────

  List<Widget> _statusActions() {
    final frozen = u.status == 'frozen';
    final banned = u.status == 'banned';
    return [
      _actionTile(
        key: const Key('op-freeze'),
        icon: frozen ? Icons.play_circle_rounded : Icons.ac_unit_rounded,
        label: frozen ? 'إلغاء تجميد الاشتراك' : 'تجميد الاشتراك',
        onTap: () async {
          final to = frozen ? 'active' : 'frozen';
          if (!await _confirm(
            frozen ? 'إلغاء التجميد؟' : 'تجميد الاشتراك؟',
            frozen
                ? 'يعود الحساب نشطاً ويستطيع المزامنة.'
                : 'يُمنع الحساب من الاستخدام حتى إلغاء التجميد.',
          )) {
            return;
          }
          await _run(
            frozen ? 'أُلغي التجميد.' : 'جُمِّد الاشتراك.',
            () => widget.api.setStatus(u.userId, to),
          );
        },
      ),
      _actionTile(
        key: const Key('op-ban'),
        icon: banned ? Icons.how_to_reg_rounded : Icons.block_rounded,
        label: banned ? 'فك الحظر (إعادة تفعيل)' : 'حظر الحساب',
        color: banned ? Brand.green : Brand.red,
        onTap: () async {
          final to = banned ? 'active' : 'banned';
          if (!await _confirm(
            banned ? 'فك الحظر؟' : 'حظر الحساب؟',
            banned
                ? 'يعود الحساب نشطاً بكامل صلاحياته.'
                : 'الحظر أشد من التجميد — يُغلق الوصول حتى فكّه.',
            color: banned ? Brand.green : Brand.red,
          )) {
            return;
          }
          await _run(
            banned ? 'فُكّ الحظر.' : 'حُظر الحساب.',
            () => widget.api.setStatus(u.userId, to),
          );
        },
      ),
    ];
  }

  List<Widget> _subscriptionActions() => [
    _actionTile(
      key: const Key('op-plan'),
      icon: Icons.swap_horiz_rounded,
      label: 'تغيير الخطة',
      onTap: _changePlan,
    ),
    _actionTile(
      key: const Key('op-expiry'),
      icon: Icons.event_rounded,
      label: 'تعديل تاريخ الانتهاء',
      onTap: _changeExpiry,
    ),
    _actionTile(
      key: const Key('op-reset'),
      icon: Icons.restart_alt_rounded,
      label: 'إعادة تعيين الترخيص',
      onTap: () async {
        if (!await _confirm(
          'إعادة تعيين الترخيص؟',
          'يُعاد اشتراك المستخدم لحالته الأولية (كأنه لم يفعّل).',
          color: Brand.amber,
        )) {
          return;
        }
        await _run(
          'أُعيد تعيين الترخيص.',
          () => widget.api.resetLicense(u.userId),
        );
      },
    ),
    _actionTile(
      key: const Key('op-transfer'),
      icon: Icons.move_down_rounded,
      label: 'نقل الترخيص لمستخدم آخر',
      onTap: _transferLicense,
    ),
  ];

  List<Widget> _limitsActions() => [
    _actionTile(
      key: const Key('op-features'),
      icon: Icons.tune_rounded,
      label: 'تعديل الحدود (عيادات/أجهزة/رفع الصور…)',
      onTap: _editFeatures,
    ),
    _actionTile(
      key: const Key('op-quota'),
      icon: Icons.sd_storage_rounded,
      label: 'تعديل حد التخزين',
      onTap: _editQuota,
    ),
    // م192/د — تخفيضُ خطةٍ ترك عياداتٍ فوق الحد: هنا يغيّر المزوّد
    // العياداتِ النشطة نيابةً عن المستخدم (طلبه في التطبيق: «راجع مزوّد
    // الخدمة»). الباقي قراءةً فقط في التطبيق — بياناته محفوظة، لا حذف.
    _actionTile(
      key: const Key('op-active-clinics'),
      icon: Icons.storefront_rounded,
      label: 'العيادات النشطة (بعد تخفيض الخطة)',
      onTap: _editActiveClinics,
    ),
    // م192/د — مساحة إضافية فوق حصة الخطة (تنجو من تغيير الخطة).
    _actionTile(
      key: const Key('op-extra-storage'),
      icon: Icons.add_chart_rounded,
      label: 'مساحة إضافية فوق الخطة',
      onTap: _editExtraStorage,
    ),
    // م197 — المبلَّغ مقابل المحسوب من الصفوف، وزرّ إعادة الحساب.
    _actionTile(
      key: const Key('op-storage-truth'),
      icon: Icons.calculate_rounded,
      label: 'المساحة الحقيقية وإعادة الحساب',
      onTap: _showStorageTruth,
    ),
    // م203 — إعادةُ تعيين كلمة مرور المدير لنظام المسؤولين في التطبيق.
    _actionTile(
      key: const Key('op-staff-password'),
      icon: Icons.lock_reset_rounded,
      label: 'إعادة تعيين كلمة مرور المدير',
      onTap: _resetStaffPassword,
    ),
  ];

  List<Widget> _messagingActions() => [
    _actionTile(
      key: const Key('op-notify'),
      icon: Icons.notifications_rounded,
      label: 'إرسال إشعار',
      onTap: () => _sendMessage('notice'),
    ),
    _actionTile(
      key: const Key('op-message'),
      icon: Icons.mail_rounded,
      label: 'إرسال رسالة',
      onTap: () => _sendMessage('message'),
    ),
  ];

  List<Widget> _dangerActions() => [
    _actionTile(
      key: const Key('op-logout'),
      icon: Icons.logout_rounded,
      label: 'تسجيل خروج إجباري من كل الأجهزة',
      color: Brand.amber,
      onTap: () async {
        if (!await _confirm(
          'خروج إجباري؟',
          'تُبطل كل جلسات المستخدم فوراً ويُجبر على الدخول من جديد.',
          color: Brand.amber,
        )) {
          return;
        }
        await _run(
          'نُفِّذ الخروج الإجباري.',
          () => widget.api.hardLogout(u.userId),
        );
      },
    ),
    _actionTile(
      key: const Key('op-delete'),
      icon: Icons.delete_forever_rounded,
      label: 'حذف الحساب نهائياً',
      color: Brand.red,
      onTap: _deleteAccount,
    ),
  ];

  /// م194 — حوار حالة الجلسات: الحقبة، وقت آخر إبطال، وكل جهازٍ فعّال مع
  /// «التقط الإبطال» أو «لم يتصل بعد» (فيعرف المالك أن الأمر سرى فعلاً).
  Future<void> _showSessionState() async {
    SessionState st;
    try {
      st = await widget.api.sessionState(u.userId);
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حالة الجلسات', style: TextStyle(fontSize: 16)),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'حقبة الجلسة: ${st.epoch}',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                st.bumpedAt == null
                    ? 'لم يُنفَّذ خروجٌ إجباري بعد.'
                    : 'آخر إبطال: ${st.bumpedAt}',
                style: const TextStyle(fontSize: 11.5),
              ),
              const SizedBox(height: 10),
              if (st.devices.isEmpty)
                const Text('لا أجهزة فعّالة.', style: TextStyle(fontSize: 12))
              else
                for (final d in st.devices)
                  ListTile(
                    key: Key('sess-dev-${d.deviceId}'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      d.caughtUp
                          ? Icons.check_circle_rounded
                          : Icons.schedule_rounded,
                      size: 18,
                      color: d.caughtUp ? Brand.green : Brand.amber,
                    ),
                    title: Text(
                      d.deviceId.isEmpty ? '(جهاز)' : d.deviceId,
                      style: const TextStyle(fontSize: 12),
                    ),
                    subtitle: Text(
                      d.caughtUp
                          ? 'اتصل بعد الإبطال — سرى عليه'
                          : 'لم يتصل بعد — سيخرج فور اتصاله',
                      style: const TextStyle(fontSize: 10.5),
                    ),
                  ),
              if (st.pending.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '${st.pending.length} جهازاً لم يتصل بعد. الإبطال مسجَّل '
                  'ويسري تلقائياً عند أول اتصالٍ لكلٍّ منها.',
                  style: const TextStyle(fontSize: 11.5, height: 1.6),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  /// م197 — «المساحة الحقيقية»: بلاغ المالك كان أن العدّاد يُظهر «آخر شي
  /// رفعته» لا كل صور الحساب. الجذر أن `report_my_storage` كتابةٌ مطلقة،
  /// فجهازٌ جديد بخريطة أحجامٍ فارغة يدهس رقم الحساب بأول تبليغ.
  ///
  ///  اللوحة تُظهر الرقمين معاً — المبلَّغ من الأجهزة، والمحسوب بإعادة عدّ
  ///  صفوف الأشعة — فيُرى الانحراف قياساً لا تخميناً. وزرّ إعادة الحساب
  ///  يثبّت المحسوب مكان المبلَّغ. **عدٌّ فقط**: لا يُحذف ولا يُلمس أي ملفٍ
  ///  أو صورة.
  Future<void> _showStorageTruth() async {
    StorageTruth st;
    try {
      st = await widget.api.storageTruth(u.userId);
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    var busy = false;
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setInner) => AlertDialog(
          key: const Key('storage-truth-dialog'),
          title: const Text('المساحة الحقيقية', style: TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _truthRow(
                  'المبلَّغ من الأجهزة',
                  '${humanBytes(st.reportedBytes)} · '
                      '${st.reportedFiles} صورة',
                  key: 'st-reported',
                ),
                _truthRow(
                  'المحسوب من صفوف الحساب',
                  '${humanBytes(st.realBytes)} · ${st.realFiles} صورة',
                  key: 'st-real',
                  strong: true,
                ),
                _truthRow(
                  'حصة الخطة',
                  humanBytes(st.quotaBytes),
                  key: 'st-quota',
                ),
                const SizedBox(height: 8),
                // م198 — مكوّنا الرقم: من أين جاء بالضبط، فيصير الانحراف
                // قابلاً للتفسير بدل رقمٍ معلَّقٍ لا يُعرف مصدره.
                Text(
                  'من صفوف الحساب ${humanBytes(st.rowsBytes)} · '
                  'من تقارير الأجهزة ${humanBytes(st.deviceBytes)}',
                  key: const Key('st-components'),
                  style: const TextStyle(fontSize: 11, height: 1.6),
                ),
                const SizedBox(height: 4),
                Text(
                  'دقيقٌ بحجمٍ مسجَّل: ${st.exactFiles} صورة · '
                  'مُقدَّرٌ بمتوسط الحساب: ${st.estimatedFiles} صورة',
                  key: const Key('st-breakdown'),
                  style: const TextStyle(fontSize: 11, height: 1.6),
                ),
                const SizedBox(height: 8),
                Text(
                  st.drifted
                      ? 'الرقم المبلَّغ أقل من الحقيقة — جهازٌ بلّغ '
                            'مساهمته وحدها فدهس رقم الحساب. أعد الحساب '
                            'لتثبيت المحسوب.'
                      : 'الرقمان متوافقان — لا انحراف.',
                  key: const Key('st-verdict'),
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.6,
                    fontWeight: FontWeight.w700,
                    color: st.drifted ? Brand.amber : Brand.green,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'إعادة الحساب عدٌّ فقط: لا يُحذف ولا يُلمس أي ملفٍ '
                  'أو صورة.',
                  style: TextStyle(fontSize: 10.5, height: 1.6),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(c),
              child: const Text('إغلاق'),
            ),
            FilledButton(
              key: const Key('st-recount'),
              onPressed: busy
                  ? null
                  : () async {
                      setInner(() => busy = true);
                      try {
                        final fresh = await widget.api.storageRecount(u.userId);
                        st = fresh;
                        setInner(() => busy = false);
                        _snack(
                          'أُعيد الحساب: '
                          '${humanBytes(fresh.realBytes)} · '
                          '${fresh.realFiles} صورة.',
                        );
                      } on AdminApiException catch (e) {
                        setInner(() => busy = false);
                        _snack(e.message, error: true);
                      }
                    },
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    )
                  : const Text('إعادة حساب مساحة الحساب'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _truthRow(
    String label,
    String value, {
    required String key,
    bool strong = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Row(
        children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 12))),
          Text(
            value,
            key: Key(key),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: strong ? FontWeight.w900 : FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  /// م203 — إعادةُ تعيين كلمة مرور المدير لنظام المسؤولين في التطبيق.
  ///
  ///  طلب المالك: «أحياناً صاحب الحساب ينسى كلمة المرور أو لا يحتفظ بكود
  ///  إعادة التعيين»، وقرارُه: **الأسلوبان معاً** باختيار المسؤول:
  ///
  ///   • **كلمةٌ مباشرة** — تعمل فوراً على أجهزته. الأسرع، وتقتضي أن يبلّغه
  ///     المسؤول الكلمةَ الجديدة.
  ///   • **رمزُ استرداد** — يُعرض مرةً واحدة، يبلّغه المسؤول للعيادة فتُدخله
  ///     وتختار كلمتها بنفسها. أقلُّ خطراً: المسؤول لا يعرف كلمةَ المرور
  ///     النهائية، والرمزُ يُستهلَك مرةً واحدة.
  ///
  ///  والبصمةُ تُحسب **في اللوحة** بنفس خوارزمية التطبيق (PBKDF2-HMAC-SHA256،
  ///  120000 تكرار) ويستلمها الخادم جاهزةً — فلا كلمةَ مرورٍ صريحة تسافر
  ///  ولا تُخزَّن، ولا تُظهر العملية كلمةَ المرور الحالية ولا تقرؤها.
  Future<void> _resetStaffPassword() async {
    List<StaffAccount> staff;
    try {
      staff = await widget.api.listStaff(u.userId);
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    if (staff.isEmpty) {
      // الحالةُ الشائعة: الحسابُ يعمل بالوضع الفردي (نظام الموظفين غير
      // مُفعَّل) — فلا كلمةَ مرور مديرٍ أصلاً. نصارح المسؤول بذلك بدل
      // إظهار حوارٍ فارغ.
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          key: const Key('staff-none-dialog'),
          title: const Text('لا حسابات موظفين', style: TextStyle(fontSize: 16)),
          content: const Text(
            'هذا الحساب لم يُفعّل نظام الموظفين، فلا توجد كلمة مرور مدير '
            'لإعادة تعيينها. صاحبُ الحساب يدخل بحسابه السحابي مباشرةً.',
            style: TextStyle(fontSize: 12.5, height: 1.7),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      );
      return;
    }

    // الافتراضُ أولُ حسابِ إدارةٍ نشط — وهو «المدير» في عرف التطبيق.
    final admins = [
      for (final a in staff)
        if (a.isAdmin && a.active) a,
    ];
    final initial = admins.isNotEmpty ? admins.first : staff.first;

    final res = await showDialog<_StaffResetResult>(
      context: context,
      barrierDismissible: false,
      builder: (c) => _StaffResetDialog(staff: staff, initial: initial),
    );
    if (res == null || !mounted) return;

    try {
      await widget.api.resetStaffSecret(
        u.userId,
        res.staffId,
        passwordHash: res.passwordHash,
        recoveryHash: res.recoveryHash,
      );
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    // العرضُ مرةً واحدة: بعد إغلاق هذا الحوار لا سبيل لاستعادة القيمة —
    // لأننا لا نخزّنها في أي مكان (لا في اللوحة ولا في الخادم).
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        key: const Key('staff-reset-done'),
        title: Text(
          res.isPassword ? 'كلمة المرور الجديدة' : 'رمز الاسترداد',
          style: const TextStyle(fontSize: 16),
        ),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                res.isPassword
                    ? 'أبلغ صاحب الحساب بهذه الكلمة. تعمل فوراً على هاتفه '
                          'وكمبيوتره، وجلساتُه القديمة ستُخرَج تلقائياً.'
                    : 'أبلغ صاحب الحساب بهذا الرمز. يُدخله في التطبيق '
                          '(نسيت كلمة المرور) ويختار كلمتَه الجديدة بنفسه. '
                          'يُستعمل مرةً واحدة.',
                style: const TextStyle(fontSize: 12, height: 1.7),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: Brand.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Brand.line),
                ),
                child: SelectableText(
                  res.plain,
                  key: const Key('staff-reset-value'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.5,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'لن تظهر هذه القيمة مرةً أخرى — لا نحفظها في أي مكان.',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.6,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            key: const Key('staff-reset-done-ok'),
            onPressed: () => Navigator.pop(c),
            child: const Text('فهمت'),
          ),
        ],
      ),
    );
    if (mounted) {
      _snack(
        res.isPassword
            ? 'أُعيد تعيين كلمة مرور «${res.username}»'
            : 'صدر رمز استرداد لـ«${res.username}»',
      );
    }
  }

  // ── حوارات العمليات ─────────────────────────────────────────────────────

  /// م192/د — حوار العيادات النشطة: يجلب الحالة الحية من الخادم (كل
  /// العيادات/النشطة/الحد/القراءة-فقط) ثم يتيح اختيار النشطة ضمن الحد.
  /// غير المختار يصير قراءةً فقط في التطبيق فور تحققه التالي — لا حذف.
  Future<void> _editActiveClinics() async {
    UserClinics uc;
    try {
      uc = await widget.api.getClinics(u.userId);
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    if (uc.clinics.isEmpty) {
      _snack('لا عيادات مُزامَنة لهذا الحساب بعد.', error: true);
      return;
    }
    final max = uc.maxClinics;
    final picked = {...uc.active.where(uc.clinics.contains)};
    final saved = await showDialog<List<String>>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setSt) => AlertDialog(
          title: const Text('العيادات النشطة', style: TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  max > 0
                      ? 'حد الخطة: $max — المختار يبقى للكتابة، والباقي '
                            'قراءةً فقط (بياناته محفوظة، لا يُحذف شيء).'
                      : 'لا حدّ لهذه الخطة — القائمة تُمسح تلقائياً.',
                  style: const TextStyle(fontSize: 12, height: 1.6),
                ),
                const SizedBox(height: 8),
                for (final cl in uc.clinics)
                  CheckboxListTile(
                    key: Key('ac-pick-$cl'),
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(cl, style: const TextStyle(fontSize: 13)),
                    subtitle: uc.readonly.contains(cl)
                        ? const Text(
                            'قراءة فقط حالياً',
                            style: TextStyle(fontSize: 10.5),
                          )
                        : null,
                    value: picked.contains(cl),
                    onChanged: (v) => setSt(() {
                      if (v == true) {
                        if (max > 0 && picked.length >= max) return;
                        picked.add(cl);
                      } else {
                        picked.remove(cl);
                      }
                    }),
                  ),
                const SizedBox(height: 4),
                Text(
                  'المختار: ${picked.length}${max > 0 ? ' من $max' : ''}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('ac-save'),
              onPressed: picked.isEmpty
                  ? null
                  : () => Navigator.pop(c, picked.toList()),
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
    if (saved == null) return;
    await _run(
      'حُدّثت العيادات النشطة.',
      () => widget.api.setActiveClinics(u.userId, saved),
    );
  }

  /// م192/د — حوار المساحة الإضافية (بالميغابايت). صفر يزيلها. تُجمع فوق
  /// أساس الخطة في الحصة النهائية وتنجو من تغيير الخطة.
  Future<void> _editExtraStorage() async {
    UserClinics uc;
    try {
      uc = await widget.api.getClinics(u.userId);
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    final ctl = TextEditingController(
      text: uc.extraStorageMb > 0 ? '${uc.extraStorageMb}' : '',
    );
    final mb = await showDialog<int>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text(
          'مساحة إضافية فوق الخطة',
          style: TextStyle(fontSize: 16),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'تُضاف فوق حصة الخطة الأساسية (الإجمالي = الأساسية + '
              'الإضافية)، وتبقى مع الحساب مهما تغيّرت خطته. '
              'صفر أو فراغ يزيلها.',
              style: TextStyle(fontSize: 12, height: 1.6),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('extra-mb-field'),
              controller: ctl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'الميغابايت (مثال: 30720 = 30GB)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('extra-save'),
            onPressed: () =>
                Navigator.pop(c, int.tryParse(ctl.text.trim()) ?? 0),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (mb == null) return;
    if (mb < 0) {
      _snack('القيمة لا تكون سالبة.', error: true);
      return;
    }
    await _runCelebrate(
      title: mb == 0 ? 'أُزيلت المساحة الإضافية' : 'ضُبطت المساحة الإضافية',
      intro:
          'طُبِّق التعديل على '
          '${u.fullName.isEmpty ? u.email : u.fullName}.',
      rows: [('المساحة الإضافية (م.ب)', _diff('${uc.extraStorageMb}', '$mb'))],
      op: () => widget.api.setExtraStorage(u.userId, mb),
    );
  }

  Future<void> _changePlan() async {
    List<PlanRow> plans;
    try {
      plans = await widget.api.listPlans();
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    final code = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('اختر الخطة', style: TextStyle(fontSize: 16)),
        children: [
          for (final p in plans)
            SimpleDialogOption(
              key: Key('plan-opt-${p.code}'),
              onPressed: () => Navigator.pop(c, p.code),
              child: Row(
                children: [
                  Icon(
                    p.code == u.planCode
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_off_rounded,
                    size: 18,
                    color: Brand.brand,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${p.name} (${p.code})',
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                          ),
                        ),
                        Text(
                          'عيادات ${p.features['max_clinics'] ?? '—'} · '
                          'أجهزة ${p.features['max_devices'] ?? '—'} · '
                          'تخزين ${p.features['storage_mb'] ?? '—'} م.ب',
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
        ],
      ),
    );
    if (code == null || code == u.planCode) return;
    final before = u.planCode.isEmpty ? '—' : u.planCode;
    await _runCelebrate(
      title: 'تمّ تغيير الخطة بنجاح',
      intro:
          'طُبِّقت خطة «$code» على '
          '${u.fullName.isEmpty ? u.email : u.fullName} بنجاح.',
      rows: [('المستخدم', u.email), ('الخطة', _diff(before, code))],
      op: () => widget.api.setPlan(u.userId, code),
    );
  }

  Future<void> _changeExpiry() async {
    final now = DateTime.now();
    final initial = u.expiresAt == null || u.expiresAt!.isBefore(now)
        ? now.add(const Duration(days: 365))
        : u.expiresAt!;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: now.subtract(const Duration(days: 1)),
      lastDate: DateTime(2100),
      helpText: 'تاريخ انتهاء الاشتراك الجديد',
    );
    if (picked == null) return;
    // نهاية اليوم المختار — لا ينتهي الاشتراك صباح يومه الأخير.
    final at = DateTime(picked.year, picked.month, picked.day, 23, 59, 59);
    await _run(
      'حُدِّث الانتهاء إلى ${picked.toString().substring(0, 10)}.',
      () => widget.api.setExpiry(u.userId, at),
    );
  }

  Future<void> _transferLicense() async {
    UsersPage page;
    try {
      page = await widget.api.listUsers(limit: 200, offset: 0);
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    final others = [
      for (final r in page.rows)
        if (r.userId != u.userId) r,
    ];
    final target = await showDialog<UserRow>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('نقل الترخيص إلى…', style: TextStyle(fontSize: 16)),
        children: [
          for (final r in others)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, r),
              child: Text(
                '${r.fullName.isEmpty ? '(بلا اسم)' : r.fullName} — ${r.email}',
                style: const TextStyle(fontSize: 13),
              ),
            ),
        ],
      ),
    );
    if (target == null) return;
    if (!await _confirm(
      'نقل الترخيص؟',
      'يُنقل اشتراك ${u.email} كاملاً إلى ${target.email}.',
      color: Brand.amber,
    )) {
      return;
    }
    await _run(
      'نُقل الترخيص إلى ${target.email}.',
      () => widget.api.transferLicense(u.userId, target.userId),
    );
  }

  Future<void> _editFeatures() async {
    // القيم الفعالة الحالية أساس التحرير — والمفاتيح مفاتيح النظام المعتمد.
    final clinics = TextEditingController(
      text: '${u.features['max_clinics'] ?? 1}',
    );
    final devices = TextEditingController(
      text: '${u.features['max_devices'] ?? 1}',
    );
    final storage = TextEditingController(
      text: '${u.features['storage_mb'] ?? 200}',
    );
    bool allowXray = u.features['allow_xray'] != false;
    bool reports = u.features['reports'] != false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setD) => AlertDialog(
          title: const Text(
            'تعديل الحدود والصلاحيات',
            style: TextStyle(fontSize: 16),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: const Key('feat-clinics'),
                  controller: clinics,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'عدد العيادات المسموح',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('feat-devices'),
                  controller: devices,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'عدد الأجهزة المسموح',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('feat-storage'),
                  controller: storage,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'التخزين (ميغابايت)',
                  ),
                ),
                SwitchListTile(
                  key: const Key('feat-xray'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'السماح برفع صور الأشعة',
                    style: TextStyle(fontSize: 13.5),
                  ),
                  value: allowXray,
                  onChanged: (v) => setD(() => allowXray = v),
                ),
                SwitchListTile(
                  key: const Key('feat-reports'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'التقارير',
                    style: TextStyle(fontSize: 13.5),
                  ),
                  value: reports,
                  onChanged: (v) => setD(() => reports = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('feat-save'),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final f = <String, dynamic>{
      ...u.features,
      'max_clinics': int.tryParse(clinics.text.trim()) ?? 1,
      'max_devices': int.tryParse(devices.text.trim()) ?? 1,
      'storage_mb': int.tryParse(storage.text.trim()) ?? 200,
      'allow_xray': allowXray,
      'reports': reports,
    };
    // م350 — نافذةُ نجاحٍ تذكر ما تغيّر (قبل → بعد)، ثم إنعاشٌ من الخادم كي
    // يجد مَن يفتح الحوارَ ثانيةً القيمَ الجديدة فعلاً.
    String yn(bool v) => v ? 'مسموح' : 'موقوف';
    await _runCelebrate(
      title: 'حُفظت الحدود بنجاح',
      intro:
          'طُبِّقت الحدودُ الجديدة على '
          '${u.fullName.isEmpty ? u.email : u.fullName}.',
      rows: [
        (
          'العيادات',
          _diff('${u.features['max_clinics'] ?? 1}', '${f['max_clinics']}'),
        ),
        (
          'الأجهزة',
          _diff('${u.features['max_devices'] ?? 1}', '${f['max_devices']}'),
        ),
        (
          'التخزين (م.ب)',
          _diff('${u.features['storage_mb'] ?? 200}', '${f['storage_mb']}'),
        ),
        (
          'رفع الأشعة',
          _diff(yn(u.features['allow_xray'] != false), yn(allowXray)),
        ),
        ('التقارير', _diff(yn(u.features['reports'] != false), yn(reports))),
      ],
      op: () => widget.api.setFeatures(u.userId, f),
    );
  }

  Future<void> _editQuota() async {
    final ctl = TextEditingController(
      text: u.storageQuota == null
          ? ''
          : '${(u.storageQuota! / (1024 * 1024)).round()}',
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حد التخزين المخصص', style: TextStyle(fontSize: 16)),
        content: TextField(
          key: const Key('quota-field'),
          controller: ctl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'الحد بالميغابايت (فارغ = يرث حد الخطة)',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('quota-save'),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final txt = ctl.text.trim();
    final int? bytes = txt.isEmpty
        ? null
        : (int.tryParse(txt) ?? 0) * 1024 * 1024;
    final before = u.storageQuota == null
        ? 'من الخطة'
        : humanBytes(u.storageQuota!);
    final after = bytes == null ? 'من الخطة' : humanBytes(bytes);
    await _runCelebrate(
      title: 'حُفظ حد التخزين بنجاح',
      intro:
          'طُبِّق حدُّ التخزين الجديد على '
          '${u.fullName.isEmpty ? u.email : u.fullName}.',
      rows: [('حد التخزين', _diff(before, after))],
      op: () => widget.api.setStorageQuota(u.userId, bytes),
    );
  }

  Future<void> _sendMessage(String kind) async {
    final title = TextEditingController();
    final body = TextEditingController();
    // المرحلة هـ: حقول غنية اختيارية (صورة + زر إجراء برابط).
    final image = TextEditingController();
    final label = TextEditingController();
    final link = TextEditingController();
    final isNotice = kind == 'notice';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          isNotice ? 'إرسال إشعار' : 'إرسال رسالة',
          style: const TextStyle(fontSize: 16),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('msg-title'),
                controller: title,
                decoration: const InputDecoration(labelText: 'العنوان'),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('msg-body'),
                controller: body,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'النص'),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('msg-image'),
                controller: image,
                decoration: const InputDecoration(
                  labelText: 'رابط صورة (اختياري)',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('msg-label'),
                controller: label,
                decoration: const InputDecoration(
                  labelText: 'عنوان زر الإجراء (اختياري)',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('msg-link'),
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
            onPressed: () => Navigator.pop(c, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('msg-send'),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('إرسال'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (title.text.trim().isEmpty) {
      _snack('العنوان مطلوب.', error: true);
      return;
    }
    await _run(
      isNotice ? 'أُرسل الإشعار.' : 'أُرسلت الرسالة.',
      () => widget.api.sendNotification(
        u.userId,
        title.text.trim(),
        body.text.trim(),
        kind,
        imageUrl: image.text.trim(),
        actionLabel: label.text.trim(),
        actionUrl: link.text.trim(),
      ),
    );
  }

  Future<void> _showDevices() async {
    List<DeviceRow> devices;
    try {
      devices = await widget.api.userDevices(u.userId);
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    final activeCount = devices.where((d) => !d.revoked).length;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          'الأجهزة ($activeCount نشط)',
          style: const TextStyle(fontSize: 16),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: devices.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'لا أجهزة مسجلة بعد — السجل يمتلئ حين يبدأ تطبيق '
                    'العيادة بالتحقق من الترخيص.',
                    style: TextStyle(fontSize: 13, color: Brand.mut),
                  ),
                )
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final d in devices)
                      Padding(
                        key: Key('device-${d.id}'),
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              d.revoked
                                  ? Icons.phonelink_erase_rounded
                                  : Icons.smartphone_rounded,
                              size: 20,
                              color: d.revoked ? Brand.red : Brand.brand,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    d.displayName,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    [
                                      d.platform.isEmpty ? null : d.platform,
                                      d.osVersion.isEmpty ? null : d.osVersion,
                                      d.appVersion.isEmpty
                                          ? null
                                          : 'v${d.appVersion}',
                                    ].whereType<String>().join(' · '),
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: Brand.mut,
                                    ),
                                  ),
                                  Text(
                                    'آخر مزامنة: ${_short(d.lastSync ?? d.lastSeen)}'
                                    ' · ${d.statusLabel}',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: d.revoked ? Brand.red : Brand.mut,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (!d.revoked)
                              TextButton(
                                key: Key('device-revoke-${d.id}'),
                                onPressed: () async {
                                  Navigator.pop(c);
                                  if (!await _confirm(
                                    'إبطال الجهاز؟',
                                    'يفقد هذا الجهاز ترخيصه عند أول تحقق.',
                                    color: Brand.red,
                                  )) {
                                    return;
                                  }
                                  await _run(
                                    'أُبطل الجهاز.',
                                    () => widget.api.revokeDevice(d.id),
                                  );
                                },
                                child: const Text(
                                  'إبطال',
                                  style: TextStyle(color: Brand.red),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
        actions: [
          if (activeCount > 0)
            TextButton.icon(
              key: const Key('devices-reset'),
              onPressed: () async {
                Navigator.pop(c);
                if (!await _confirm(
                  'إعادة تعيين كل الأجهزة؟',
                  'تُبطَل كل أجهزة المستخدم، فيبدأ بجهازٍ نظيف عند تحقّقه '
                      'التالي. مفيدٌ حين يغيّر هاتفه.',
                  color: Brand.amber,
                )) {
                  return;
                }
                await _run(
                  'أُعيد تعيين الأجهزة.',
                  () => widget.api.resetDevices(u.userId),
                );
              },
              icon: const Icon(
                Icons.restart_alt_rounded,
                size: 16,
                color: Brand.amber,
              ),
              label: const Text(
                'إعادة تعيين',
                style: TextStyle(color: Brand.amber, fontSize: 12.5),
              ),
            ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  String _short(DateTime? t) => t == null ? '—' : t.toString().substring(0, 16);

  Future<void> _showLogs(
    String title,
    Future<List<LogRow>> Function() fetch,
  ) async {
    List<LogRow> rows;
    try {
      rows = await fetch();
    } on AdminApiException catch (e) {
      _snack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 16)),
        content: SizedBox(
          width: double.maxFinite,
          height: 380,
          child: rows.isEmpty
              ? const Center(
                  child: Text(
                    'لا سجلات بعد',
                    style: TextStyle(color: Brand.mut),
                  ),
                )
              : ListView.separated(
                  itemCount: rows.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final r = rows[i];
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        r.title,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      subtitle: Text(
                        r.subtitle,
                        style: const TextStyle(fontSize: 11),
                      ),
                      trailing: Text(
                        r.at == null ? '' : r.at.toString().substring(0, 16),
                        style: const TextStyle(fontSize: 10, color: Brand.mut),
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteAccount() async {
    // تأكيد كتابي — الحذف يسقط بيانات المزامنة كلها ولا رجوع عنه.
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setD) => AlertDialog(
          title: const Text(
            'حذف الحساب نهائياً',
            style: TextStyle(fontSize: 16, color: Brand.red),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'سيُحذف حساب ${u.email} وكل بياناته المزامنة نهائياً. '
                'هذا الإجراء لا رجوع عنه.\n\nاكتب «حذف» للتأكيد:',
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('delete-confirm-field'),
                controller: ctl,
                onChanged: (_) => setD(() {}),
                decoration: const InputDecoration(hintText: 'حذف'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('delete-confirm-btn'),
              style: FilledButton.styleFrom(
                backgroundColor: Brand.red,
                minimumSize: const Size(90, 42),
              ),
              onPressed: ctl.text.trim() == 'حذف'
                  ? () => Navigator.pop(c, true)
                  : null,
              child: const Text('احذف نهائياً'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _run(
      'حُذف الحساب نهائياً.',
      () => widget.api.deleteAccount(u.userId),
    );
    if (mounted) Navigator.pop(context, true);
  }

  // ── لبنات ────────────────────────────────────────────────────────────────

  Widget _section(
    String title,
    IconData icon,
    List<Widget> children, {
    bool danger = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        color: danger ? const Color(0xFFFFF7F7) : null,
        shape: danger
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: Brand.red.withValues(alpha: .3)),
              )
            : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    icon,
                    size: 16,
                    color: danger ? Brand.red : Brand.brand700,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: danger ? Brand.red : Brand.ink,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              ...children,
            ],
          ),
        ),
      ),
    );
  }

  Widget _actionTile({
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    Color color = Brand.brand,
  }) {
    return ListTile(
      key: key,
      dense: true,
      enabled: !_busy,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(icon, size: 20, color: color),
      title: Text(label, style: const TextStyle(fontSize: 13.5)),
      trailing: const Icon(
        Icons.chevron_left_rounded,
        size: 18,
        color: Brand.mut,
      ),
      onTap: onTap,
    );
  }
}

/// م203 — نتيجةُ حوار إعادة التعيين: البصمةُ للخادم، والقيمةُ الصريحة
/// **للعرض مرةً واحدة** ولا تُخزَّن.
class _StaffResetResult {
  const _StaffResetResult({
    required this.staffId,
    required this.username,
    required this.plain,
    required this.isPassword,
    this.passwordHash,
    this.recoveryHash,
  });
  final String staffId;
  final String username;
  final String plain;
  final bool isPassword;
  final String? passwordHash;
  final String? recoveryHash;
}

/// م203 — حوارُ إعادة التعيين: اختيارُ الحساب ثم الأسلوب.
class _StaffResetDialog extends StatefulWidget {
  const _StaffResetDialog({required this.staff, required this.initial});
  final List<StaffAccount> staff;
  final StaffAccount initial;

  @override
  State<_StaffResetDialog> createState() => _StaffResetDialogState();
}

class _StaffResetDialogState extends State<_StaffResetDialog> {
  late StaffAccount _sel = widget.initial;
  bool _password = true; // الأسلوب: كلمةٌ مباشرة أم رمزُ استرداد
  final _pwdCtl = TextEditingController();
  bool _busy = false;
  String _err = '';

  @override
  void dispose() {
    _pwdCtl.dispose();
    super.dispose();
  }

  /// حسابُ البصمة قد يستغرق أجزاءً من الثانية (120000 تكرار) — نُظهر
  /// انتظاراً بدل تجميدٍ صامت.
  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _err = '';
    });
    try {
      if (_password) {
        // كلمةٌ يكتبها المسؤول، أو مؤقتةٌ مولَّدة إن ترك الحقل فارغاً.
        final typed = _pwdCtl.text.trim();
        if (typed.isNotEmpty && typed.length < 4) {
          setState(() {
            _busy = false;
            _err = 'كلمة المرور قصيرة جداً (4 محارف على الأقل).';
          });
          return;
        }
        final plain = typed.isEmpty ? generateTempPassword() : typed;
        final hash = hashSecret(plain);
        if (!mounted) return;
        Navigator.pop(
          context,
          _StaffResetResult(
            staffId: _sel.id,
            username: _sel.username,
            plain: plain,
            isPassword: true,
            passwordHash: hash,
          ),
        );
      } else {
        final code = generateRecoveryCode();
        // التطبيع قبل التجزئة — كما يفعل التطبيق عند التحقق. بلا هذا
        // يفشل الرمز لأن المستخدم يُدخله بشُرَطٍ أو بأحرفٍ صغيرة.
        final hash = hashSecret(normalizeCode(code));
        if (!mounted) return;
        Navigator.pop(
          context,
          _StaffResetResult(
            staffId: _sel.id,
            username: _sel.username,
            plain: code,
            isPassword: false,
            recoveryHash: hash,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _err = 'تعذّر التوليد: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('staff-reset-dialog'),
      title: const Text(
        'إعادة تعيين كلمة مرور المدير',
        style: TextStyle(fontSize: 16),
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'الحساب المستهدف',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              DropdownButtonFormField<String>(
                key: const Key('staff-reset-pick'),
                initialValue: _sel.id,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final a in widget.staff)
                    DropdownMenuItem(
                      value: a.id,
                      child: Text(
                        '${a.name.isEmpty ? a.username : a.name} — '
                        '${a.isAdmin ? 'إدارة' : 'موظف'}'
                        '${a.active ? '' : ' (موقوف)'}',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (v) => setState(
                        () => _sel = widget.staff.firstWhere(
                          (a) => a.id == v,
                          orElse: () => _sel,
                        ),
                      ),
              ),
              const SizedBox(height: 12),
              const Text(
                'الأسلوب',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
              RadioGroup<bool>(
                groupValue: _password,
                onChanged: (v) {
                  if (_busy) return;
                  setState(() => _password = v ?? true);
                },
                child: Column(
                  children: [
                    RadioListTile<bool>(
                      key: const Key('staff-reset-mode-password'),
                      value: true,
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'كلمة مرور جديدة تعمل مباشرة',
                        style: TextStyle(fontSize: 12.5),
                      ),
                      subtitle: const Text(
                        'تُبلغه بها، وتعمل فوراً على هاتفه وكمبيوتره.',
                        style: TextStyle(fontSize: 10.5),
                      ),
                    ),
                    RadioListTile<bool>(
                      key: const Key('staff-reset-mode-code'),
                      value: false,
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'رمز استرداد يختار به كلمته بنفسه',
                        style: TextStyle(fontSize: 12.5),
                      ),
                      subtitle: const Text(
                        'أقلّ خطراً: لا تعرف كلمته النهائية، '
                        'والرمز يُستعمل مرةً واحدة.',
                        style: TextStyle(fontSize: 10.5),
                      ),
                    ),
                  ],
                ),
              ),
              if (_password) ...[
                const SizedBox(height: 6),
                TextField(
                  key: const Key('staff-reset-pwd'),
                  controller: _pwdCtl,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                    labelText: 'كلمة المرور (اتركها فارغة لتوليد مؤقتة)',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              if (_sel.hasRecovery && _password) ...[
                const SizedBox(height: 8),
                const Text(
                  'ملاحظة: لهذا الحساب رمزُ استردادٍ معلَّق، وسيُلغى '
                  'بتعيين كلمةٍ جديدة — فلا يبقى بيانان يفتحان الحساب.',
                  key: Key('staff-reset-recovery-note'),
                  style: TextStyle(fontSize: 11, height: 1.6),
                ),
              ],
              const SizedBox(height: 8),
              const Text(
                'لا تُعرض كلمةُ المرور الحالية ولا يمكن قراءتها — تُخزَّن '
                'مُجزّأةً فقط. والعملية تُسجَّل في سجل العمليات الإدارية.',
                style: TextStyle(fontSize: 10.5, height: 1.6),
              ),
              if (_err.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  _err,
                  key: const Key('staff-reset-err'),
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Brand.red,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const Key('staff-reset-ok'),
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                )
              : Text(_password ? 'تعيين' : 'توليد الرمز'),
        ),
      ],
    );
  }
}
