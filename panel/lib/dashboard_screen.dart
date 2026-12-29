/// لوحة المعلومات — المرحلة ١ على النظام المعتمد: عدّادات لحظية من
/// `admin-monitor` + ثلاثة أشرطة حصص (قاعدة 500م.ب · تخزين سوبابيس 5غ.ب ·
/// R2 10غ.ب) — وقسم R2 يعرض حالة «غير مربوط» الصادقة حتى تُضبط اعتمادات
/// Cloudflare في الإعدادات الخاصة.
library;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import 'admin_api.dart';
import 'brand.dart';
import 'login_screen.dart';
import 'stats_models.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, required this.api, this.onAccess});
  final ValueChanged<bool>? onAccess;
  final AdminApi api;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  DashboardData? _data;
  String _error = '';
  bool _schemaMissing = false;
  bool _notAdmin = false;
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
      _schemaMissing = false;
      _notAdmin = false;
    });
    try {
      // العضوية أولاً — رسالة «ليس إدارة» أوضح من خطأ RPC عام.
      final admin = await widget.api.isAdmin();
      if (!mounted) return;
      widget.onAccess?.call(admin);
      if (!admin) {
        setState(() {
          _notAdmin = true;
          _loading = false;
        });
        return;
      }
      final d = await widget.api.loadDashboard();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
      });
    } on AdminApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _schemaMissing = e.schemaMissing;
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

  Future<void> _logout() async {
    await widget.api.signOut();
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => LoginScreen(api: widget.api)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'لوحة التحكم',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            key: const Key('dash-refresh'),
            tooltip: 'تحديث',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            key: const Key('dash-logout'),
            tooltip: 'خروج',
            onPressed: _logout,
            icon: const Icon(Icons.logout_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(onRefresh: _load, child: _body()),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_notAdmin) {
      return _notice(
        key: const Key('dash-not-admin'),
        icon: Icons.gpp_bad_rounded,
        color: Brand.red,
        title: 'هذا الحساب ليس عضو إدارة',
        body:
            'دخولك صحيح، لكن حسابك (${widget.api.sessionEmail}) ليس في '
            'جدول admins على الخادم.',
      );
    }
    if (_schemaMissing) {
      return _notice(
        key: const Key('dash-schema-missing'),
        icon: Icons.pending_actions_rounded,
        color: Brand.amber,
        title: 'دوال النظام غير موجودة',
        body:
            'الخادم لا يحمل دوال نظام التراخيص — راجع حالة الهجرات '
            'المطبقة على المشروع.',
      );
    }
    if (_error.isNotEmpty) {
      return _notice(
        key: const Key('dash-error'),
        icon: Icons.error_outline_rounded,
        color: Brand.red,
        title: 'تعذّر التحميل',
        body: _error,
      );
    }
    final s = _data!.snap;
    final ts = DateFormat('yyyy-MM-dd HH:mm').format(_data!.loadedAt);

    return ListView(
      key: const Key('dash-list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(14),
      children: [
        _sectionTitle('نظرة عامة', Icons.dashboard_rounded),
        _grid([
          _stat(
            'المستخدمون',
            '${s.usersTotal}',
            Icons.people_alt_rounded,
            Brand.brand,
          ),
          _stat(
            'نشطون الآن',
            '${s.activeNow}',
            Icons.podcasts_rounded,
            Brand.green,
            hint: 'حضور خلال ١٥ دقيقة',
          ),
          _stat(
            'جدد اليوم',
            '${s.newToday}',
            Icons.person_add_alt_rounded,
            Brand.brand,
          ),
          _stat(
            'جدد (٧ أيام)',
            '${s.newWeek}',
            Icons.person_add_alt_rounded,
            Brand.brand,
          ),
          _stat(
            'جدد (٣٠ يوماً)',
            '${s.newMonth}',
            Icons.person_add_alt_rounded,
            Brand.brand,
          ),
        ]),
        const SizedBox(height: 10),
        _sectionTitle('الاشتراكات', Icons.workspace_premium_rounded),
        _grid([
          _stat('نشطة', '${s.subsActive}', Icons.verified_rounded, Brand.green),
          _stat(
            'تجريبية',
            '${s.subsTrial}',
            Icons.hourglass_top_rounded,
            Brand.amber,
          ),
          _stat(
            'منتهية',
            '${s.subsExpired}',
            Icons.event_busy_rounded,
            Brand.red,
          ),
          _stat(
            'تنتهي قريباً',
            '${s.expiringSoon}',
            Icons.notification_important_rounded,
            Brand.amber,
            hint: 'خلال ٧ أيام',
          ),
          _stat('مجمَّدون', '${s.frozen}', Icons.ac_unit_rounded, Brand.mut),
          _stat('محظورون', '${s.banned}', Icons.block_rounded, Brand.red),
        ]),
        const SizedBox(height: 10),
        _sectionTitle('تخزين صور الأشعة (R2)', Icons.image_rounded),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (s.r2Configured) ...[
                  _quotaBar(
                    keyId: 'r2-usage',
                    label: 'المستهلك من R2 (${humanBytes(s.r2LimitBytes)})',
                    used: s.r2Bytes,
                    ratio: s.r2Ratio,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _kv('عدد الملفات', '${s.r2Objects}'),
                      const SizedBox(width: 24),
                      _kv('المتبقي', humanBytes(s.r2LimitBytes - s.r2Bytes)),
                    ],
                  ),
                ] else ...[
                  Row(
                    children: [
                      _kv('المتعقَّب داخلياً', humanBytes(s.r2TrackedBytes)),
                      const SizedBox(width: 24),
                      _kv('عدد الصور', '${s.r2TrackedFiles}'),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    key: const Key('r2-pending'),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Brand.gold.withValues(alpha: .1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Brand.gold.withValues(alpha: .4),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.link_rounded,
                          size: 18,
                          color: Brand.goldDark,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            s.r2FromFallback
                                ? 'تعذّر الوصول لدالة الحافة admin-monitor — '
                                      'الأرقام من القاعدة مباشرة، وقسم R2 يحتاجها.'
                                : 'أرقام Cloudflare الكاملة (المساحة، المتبقي، '
                                      'التوقعات) تتفعّل فور ضبط اعتمادات R2 في '
                                      'إعدادات النظام الخاصة.',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Brand.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        _sectionTitle('سوبابيس — الحصص المجانية', Icons.storage_rounded),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _quotaBar(
                  keyId: 'db-usage',
                  label: 'قاعدة البيانات (${humanBytes(s.dbLimitBytes)})',
                  used: s.dbBytes,
                  ratio: s.dbRatio,
                ),
                const SizedBox(height: 14),
                _quotaBar(
                  keyId: 'sbstorage-usage',
                  label: 'تخزين سوبابيس (${humanBytes(s.sbStorageLimitBytes)})',
                  used: s.sbStorageBytes,
                  ratio: s.sbStorageRatio,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _kv('كائنات تخزين سوبابيس', '${s.sbStorageObjects}'),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        _sectionTitle('النسخ والاستعادة', Icons.restore_rounded),
        BackupHealthCard(s.backup, key: const Key('backup-health')),
        const SizedBox(height: 14),
        Center(
          child: Text(
            'آخر تحديث: $ts · ${widget.api.sessionEmail}',
            key: const Key('dash-updated-at'),
            style: const TextStyle(fontSize: 11.5, color: Brand.mut),
          ),
        ),
        const SizedBox(height: 20),
      ],
    );
  }

  // ── لبنات العرض ───────────────────────────────────────────────────────────

  /// شريط حصة موحّد: تسمية + نسبة + شريط بتلوين تحذيري 80/90٪.
  Widget _quotaBar({
    required String keyId,
    required String label,
    required int used,
    required double ratio,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          Text(
            '${humanBytes(used)} (${(ratio * 100).toStringAsFixed(1)}٪)',
            key: Key(keyId),
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: Brand.brand,
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: LinearProgressIndicator(
          value: ratio,
          minHeight: 10,
          backgroundColor: Brand.line,
          color: ratio > .9
              ? Brand.red
              : ratio > .8
              ? Brand.amber
              : Brand.brand,
        ),
      ),
    ],
  );

  Widget _sectionTitle(String t, IconData icon) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 10, 4, 8),
    child: Row(
      children: [
        Icon(icon, size: 18, color: Brand.brand700),
        const SizedBox(width: 6),
        Text(
          t,
          style: const TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w700,
            color: Brand.ink,
          ),
        ),
      ],
    ),
  );

  /// شبكة بطاقات متجاوبة: عمودان على الهاتف، ثلاثة فما فوق على الشاشات
  /// الأعرض — بلا فيضان مهما ضاق العرض (درس م133 في تطبيق العيادة).
  Widget _grid(List<Widget> cards) => LayoutBuilder(
    builder: (context, box) {
      final cols = box.maxWidth >= 900
          ? 4
          : box.maxWidth >= 600
          ? 3
          : 2;
      return GridView.count(
        crossAxisCount: cols,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 1.55,
        children: cards,
      );
    },
  );

  Widget _stat(
    String label,
    String value,
    IconData icon,
    Color color, {
    String? hint,
  }) => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Brand.mut,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w800,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (hint != null)
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                hint,
                maxLines: 1,
                style: const TextStyle(fontSize: 10.5, color: Brand.mut),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _kv(String k, String v) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(k, style: const TextStyle(fontSize: 11.5, color: Brand.mut)),
      Text(
        v,
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: Brand.ink,
        ),
      ),
    ],
  );

  Widget _notice({
    required Key key,
    required IconData icon,
    required Color color,
    required String title,
    required String body,
  }) => ListView(
    physics: const AlwaysScrollableScrollPhysics(),
    padding: const EdgeInsets.all(24),
    children: [
      const SizedBox(height: 60),
      Icon(icon, key: key, size: 64, color: color),
      const SizedBox(height: 16),
      Text(
        title,
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: Brand.ink,
        ),
      ),
      const SizedBox(height: 8),
      Text(
        body,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 13.5, color: Brand.mut),
      ),
      const SizedBox(height: 20),
      Center(
        child: OutlinedButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('إعادة المحاولة'),
        ),
      ),
    ],
  );
}

/// حالة الأرشيف وفحص الاستعادة منفصلان، فقد يكون آخر فحص لنسخة أقدم.
class BackupHealthCard extends StatelessWidget {
  const BackupHealthCard(this.health, {super.key});
  final BackupHealth health;

  @override
  Widget build(BuildContext context) {
    final h = health;
    String stamp(DateTime date) =>
        DateFormat('yyyy/MM/dd HH:mm').format(date.toLocal());
    final title = !h.hasArchive
        ? 'لا تتوفر معلومات عن النسخ بعد'
        : h.expired
        ? 'انتهت صلاحية آخر نسخة مسجّلة'
        : h.overdue
        ? 'مرّ أكثر من يوم على آخر نسخة مسجّلة'
        : 'آخر نسخة مسجّلة';
    const detail = TextStyle(color: Brand.mut, fontSize: 13, height: 1.6);
    const alert = TextStyle(color: Brand.red, fontWeight: FontWeight.w600);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: h.expired || h.overdue
                  ? alert
                  : const TextStyle(
                      color: Brand.ink,
                      fontWeight: FontWeight.w700,
                    ),
            ),
            if (h.hasArchive) ...[
              const SizedBox(height: 4),
              Text(
                stamp(h.latest!),
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.right,
              ),
              Text(
                [
                  if (h.format == 1) 'نسخة قديمة بتغطية جزئية',
                  h.includesImages ? 'تشمل ملفات الصور' : 'لا تشمل ملفات الصور',
                ].join(' · '),
                style: detail,
              ),
              if (!h.expired)
                Text(
                  'تنتهي في \u2066${stamp(h.expires!)}\u2069',
                  style: detail,
                ),
              if (!h.checked)
                const Text('لم تُفحص استعادة هذه النسخة بعد', style: detail),
            ],
            if (h.hasCheck) ...[
              const Divider(height: 24),
              const Text(
                'آخر فحص استعادة معزول',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              Text(
                '\u2066${stamp(h.lastCheck!)}\u2069 · ${h.elapsedMs} مللي ثانية',
                style: detail,
              ),
              if (h.checkedArchive != h.latest)
                Text(
                  'للنسخة المؤرخة في \u2066${stamp(h.checkedArchive!)}\u2069',
                  style: detail,
                ),
              if (h.unresolvedLinks == null)
                const Text('لم تصل نتيجة مطابقة الروابط', style: detail)
              else if (h.unresolvedLinks! > 0)
                Text(
                  'روابط سجلات تحتاج مراجعة · ${h.unresolvedLinks}',
                  style: alert,
                ),
              const Text(
                'المدة تخصّ الفحص فقط، ولا تقيس زمن تشغيل المركز.',
                style: detail,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
