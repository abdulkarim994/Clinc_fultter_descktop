/// شاشة إدارة المستخدمين (المرحلة ٢): قائمة كل الحسابات ببطاقات غنية +
/// بحث فوري + مرشّح حالة — والنقر يفتح ورقة العمليات الكاملة.
library;

import 'dart:async';
import 'package:flutter/material.dart';

import 'admin_api.dart';
import 'brand.dart';
import 'stats_models.dart' show humanBytes;
import 'user_detail_sheet.dart';
import 'ui_kit.dart';
import 'user_models.dart';

class UsersScreen extends StatefulWidget {
  const UsersScreen({super.key, required this.api});
  final AdminApi api;

  @override
  State<UsersScreen> createState() => UsersScreenState();
}

class UsersScreenState extends State<UsersScreen> {
  final _searchCtl = TextEditingController();
  String _query = '';
  String? _statusFilter; // null = الكل

  /// م321 — 🔴 فلترُ «متجاوز الحدّ»: يحوّل البيانات إلى **عمل**.
  ///
  /// جدولٌ يعرض الحدودَ حسنٌ، لكنّ المالكَ لا يقرأ ٢٧ بطاقةً ليجد ثلاثاً.
  /// فالفلترُ هو ما يجعل المعلومةَ قابلةً للتصرّف.
  bool _onlyOver = false;

  /// م321 — كثافةُ العرض. **مضغوطٌ افتراضاً** لأن السؤالَ الأوّلَ في قائمةٍ
  /// من 27 حساباً هو «مَن يحتاج انتباهي؟» لا «كم امتلأ فلان بالضبط؟».
  /// والموسَّعُ يعطي أشرطةَ الامتلاء لمن أراد المقدار.
  bool _expanded = false;

  /// خططُ النظام بأكوادها — لمقارنة الحدِّ الفعّال بحدِّ الخطة المعلَن.
  ///
  /// نداءٌ واحدٌ عند التحميل (الخططُ سبعٌ لا تتغيّر أثناء التصفّح)، وفشلُه
  /// **لا يُسقط الشاشة**: تختفي شارةُ «حدودٌ معدَّلة» وحدَها ويبقى كلُّ
  /// شيءٍ آخرَ يعمل — فمعلومةٌ ثانويةٌ لا تُعطّل قائمةَ المستخدمين.
  Map<String, PlanRow> _plans = const {};
  UsersPage? _page;
  final List<UserRow> _rows = [];
  String _error = '';
  bool _loading = true;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  int _generation = 0;
  final Set<int> _failedCounts = {};
  bool _moreFailed = false;

  Future<void> _load() async {
    final request = ++_generation;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _moreFailed = false;
      _error = '';
      _failedCounts.clear();
    });
    unawaited(_loadPlans(request));
    await _fetch(request, 0);
  }

  Future<void> _loadPlans(int request) async {
    try {
      final plans = await widget.api.listPlans();
      if (mounted && _generation == request) {
        setState(() => _plans = {for (final plan in plans) plan.code: plan});
      }
    } catch (_) {
      // Plan badges are optional. Account status comes from the directory.
    }
  }

  Future<void> _fetch(int request, int offset) async {
    try {
      final api = widget.api;
      final p = api is DirectoryApi
          ? await (api as DirectoryApi).directory(limit: 100, offset: offset)
          : await api.listUsers(limit: 100, offset: offset);
      if (!mounted || request != _generation) return;
      setState(() {
        _page = p;
        if (offset == 0) _rows.clear();
        _rows.addAll(p.rows);
        _loading = _loadingMore = false;
      });
      if (p.rows.any((u) => !u.hasCounts)) {
        unawaited(_counts(request, offset));
      }
    } catch (e) {
      if (!mounted || request != _generation) return;
      setState(() {
        _loading = _loadingMore = false;
        if (offset == 0) {
          _error = e is AdminApiException
              ? e.message
              : 'تعذّر تحميل المستخدمين.';
        } else {
          _moreFailed = true;
        }
      });
    }
  }

  Future<void> _counts(int request, int offset) async {
    try {
      final page = await widget.api.listUsers(limit: 100, offset: offset);
      if (!mounted || request != _generation) return;
      // A concurrent signup/deletion can shift a page. Never match by index.
      final byId = {for (final row in page.rows) row.userId: row};
      setState(() {
        for (int i = offset; i < _rows.length && i < offset + 100; i++) {
          final fresh = byId[_rows[i].userId];
          if (fresh != null && fresh.hasCounts) {
            _rows[i] = fresh;
          } else {
            _failedCounts.add(offset);
          }
        }
      });
    } catch (_) {
      if (mounted && request == _generation) {
        setState(() => _failedCounts.add(offset));
      }
    }
  }

  Future<void> _loadMore() async {
    if (_loading ||
        _loadingMore ||
        _page == null ||
        _rows.length >= _page!.total) {
      return;
    }
    setState(() {
      _loadingMore = true;
      _moreFailed = false;
    });
    await _fetch(_generation, _rows.length);
  }

  List<UserRow> get _filtered {
    final q = _query.trim().toLowerCase();
    return [
      for (final r in _rows)
        if ((q.isEmpty ||
                r.fullName.toLowerCase().contains(q) ||
                r.email.toLowerCase().contains(q)) &&
            (_statusFilter == null ||
                (_statusFilter == 'expired'
                    ? r.isExpired
                    : r.status == _statusFilter && !r.isExpired)) &&
            (!_onlyOver || _overLimits(r).isNotEmpty))
          r,
    ];
  }

  /// عددُ الحسابات المتجاوزة — يظهر في تسمية الفلتر.
  int get _overCount => _rows.where((r) => _overLimits(r).isNotEmpty).length;

  Future<void> _openUser(UserRow u) async {
    final changed = await showUserDetailSheet(context, widget.api, u);
    if (mounted && changed == true) _load();
  }

  Color _statusColor(UserRow u) => u.isExpired
      ? Brand.red
      : switch (u.status) {
          'active' => Brand.green,
          'trial' => Brand.amber,
          'frozen' => Brand.mut,
          'banned' => Brand.red,
          _ => Brand.mut,
        };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'المستخدمون',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            key: const Key('users-density'),
            tooltip: _expanded ? 'عرضٌ مضغوط' : 'عرضٌ موسَّع',
            onPressed: () => setState(() => _expanded = !_expanded),
            icon: Icon(
              _expanded
                  ? Icons.view_agenda_outlined
                  : Icons.view_stream_rounded,
            ),
          ),
          IconButton(
            key: const Key('users-refresh'),
            tooltip: 'تحديث',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_failedCounts.isNotEmpty)
            TextButton.icon(
              onPressed: () {
                final pending = _failedCounts.toList();
                setState(_failedCounts.clear);
                for (final offset in pending) {
                  unawaited(_counts(_generation, offset));
                }
              },
              icon: const Icon(Icons.refresh),
              label: const Text('إعادة تحميل إحصاءات الاستخدام'),
            ),
          // ── البحث + مرشّح الحالة ──
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: TextField(
              key: const Key('users-search'),
              controller: _searchCtl,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'بحث بالاسم أو البريد',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () {
                          _searchCtl.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
            ),
          ),
          SizedBox(
            height: 50,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                // م321 — 🔴 «متجاوز الحدّ» أوّلاً وبلونٍ مميّز: هو الفلترُ
                // الذي يجيب سؤالَ المالك العمليّ «مَن عندي فوق حدِّه؟».
                // وعدّادُه ظاهرٌ في التسمية فيعرف الجوابَ بلا نقر.
                Padding(
                  padding: EdgeInsetsDirectional.only(end: Gap.item),
                  child: FilterChip(
                    key: const Key('users-filter-over'),
                    avatar: Icon(
                      Icons.priority_high_rounded,
                      size: 16,
                      color: _onlyOver ? Colors.white : Brand.red,
                    ),
                    label: Text(
                      _rows.any((r) => !r.hasCounts)
                          ? 'متجاوز الحدّ'
                          : 'متجاوز الحدّ ($_overCount)',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: _onlyOver ? Colors.white : Brand.red,
                      ),
                    ),
                    selected: _onlyOver,
                    selectedColor: Brand.red,
                    checkmarkColor: Colors.white,
                    side: BorderSide(color: Brand.red.withValues(alpha: .5)),
                    onSelected: (v) => setState(() => _onlyOver = v),
                  ),
                ),
                Padding(
                  padding: EdgeInsetsDirectional.only(end: Gap.item),
                  child: const SizedBox(
                    height: 22,
                    child: VerticalDivider(width: 1, color: Brand.line),
                  ),
                ),
                for (final f in [
                  (null, 'الكل'),
                  ('active', 'نشط'),
                  ('trial', 'تجريبي'),
                  ('expired', 'منتهٍ'),
                  ('frozen', 'مجمَّد'),
                  ('banned', 'محظور'),
                ])
                  Padding(
                    padding: EdgeInsetsDirectional.only(end: Gap.tight + 2),
                    child: ChoiceChip(
                      key: Key('users-filter-${f.$1 ?? 'all'}'),
                      label: Text(f.$2, style: const TextStyle(fontSize: 12)),
                      selected: _statusFilter == f.$1,
                      onSelected: (_) => setState(() => _statusFilter = f.$1),
                    ),
                  ),
              ],
            ),
          ),
          // ── القائمة ──
          Expanded(child: _body()),
        ],
      ),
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
    final rows = _filtered;
    if (rows.isEmpty && _page != null && _rows.length < _page!.total) {
      return Center(
        child: TextButton(
          onPressed: _loadingMore ? null : _loadMore,
          child: const Text('متابعة البحث في الحسابات التالية'),
        ),
      );
    }
    if (rows.isEmpty) {
      return const Center(
        child: Text('لا نتائج', style: TextStyle(color: Brand.mut)),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (!_moreFailed &&
              n.metrics.pixels > n.metrics.maxScrollExtent - 300) {
            _loadMore();
          }
          return false;
        },
        child: ListView.builder(
          key: const Key('users-list'),
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
          itemCount:
              rows.length +
              (_loadingMore || _moreFailed || _rows.length < _page!.total
                  ? 1
                  : 0),
          itemBuilder: (context, i) {
            if (i >= rows.length) {
              if (!_loadingMore) {
                return TextButton(
                  onPressed: _loadMore,
                  child: Text(
                    _moreFailed ? 'إعادة تحميل الصفحة التالية' : 'المزيد',
                  ),
                );
              }
              return const Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            return _userCard(rows[i]);
          },
        ),
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════
  //  م321 — البطاقةُ بثلاثة مستوياتٍ بدل كتلةٍ واحدة
  // ══════════════════════════════════════════════════════════════════
  //
  //  بلاغُ المالك: «الدنيا فايتة ببعضها … بدي إياها منظّمة · الإيميلات
  //  أوضح · كم عيادة لديه وكم مسموح بالخطة والخطة المطبَّقة والحدّ».
  //
  //  والترتيبُ الجديد يقرأ من الأعلى إلى الأسفل كسؤالٍ بعد سؤال:
  //    ١) **مَن؟**   الاسمُ + شارةُ الحالة + شارةُ التجاوز إن وُجد.
  //    ٢) **هويتُه** البريدُ في صندوقٍ واضحٍ قابلٍ للتحديد + الخطةُ المطبَّقة.
  //    ٣) **حدودُه** ثلاثةُ أشرطة: عيادات · أجهزة · تخزين — «مستعمَل من مسموح».
  //
  //  والمسافةُ بين المستويات (`Gap.group`) **ضِعفُ** المسافة داخلها
  //  (`Gap.item`) — وهذا وحدَه ما يُنهي «فايتة ببعضها».

  Widget _userCard(UserRow u) {
    final c = _statusColor(u);
    final over = _overLimits(u);

    // الشريطُ الجانبيُّ يُقرأ قبل النصّ: أحمرُ لتجاوزٍ · أحمرُ لانتهاء.
    final flag = over.isNotEmpty
        ? Brand.red
        : (u.isExpired ? Brand.redSoft : null);

    return PanelCard(
      key: Key('user-card-${u.userId}'),
      onTap: () => _openUser(u),
      flagColor: flag,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ─────── ١) مَن؟ ───────
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 19,
                backgroundColor: Brand.brand.withValues(alpha: .1),
                child: Text(
                  u.fullName.isEmpty ? '؟' : u.fullName.characters.first,
                  style: const TextStyle(
                    color: Brand.brand700,
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
              ),
              SizedBox(width: Gap.item),
              Expanded(
                child: Text(
                  u.fullName.isEmpty ? '(بلا اسم)' : u.fullName,
                  maxLines: 2,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15.5,
                    height: 1.2,
                  ),
                ),
              ),
              SizedBox(width: Gap.item),
              Pill(u.statusLabel, color: c),
            ],
          ),

          // شارةُ التجاوز — تُسمّي ما تجاوزه لا «خطأ» مجرَّداً.
          if (over.isNotEmpty) ...[
            SizedBox(height: Gap.item),
            Pill(
              'تجاوز الحدّ: ${over.join(' · ')}',
              color: Brand.red,
              icon: Icons.priority_high_rounded,
              strong: true,
            ),
          ],

          SizedBox(height: Gap.group),

          // ─────── ٢) هويتُه: البريدُ والخطة ───────
          EmailText(u.email),
          SizedBox(height: Gap.item),
          Wrap(
            spacing: Gap.item,
            runSpacing: Gap.item,
            children: [
              Pill(
                u.hasPlan ? u.planCode : 'بلا اشتراك',
                color: u.hasPlan ? Brand.brand : Brand.mut,
                icon: Icons.workspace_premium_rounded,
              ),
              if (_isCustomised(u))
                const Pill(
                  'حدودٌ معدَّلة',
                  color: Brand.gold,
                  icon: Icons.tune_rounded,
                ),
              Pill(
                u.expiresAt == null
                    ? 'بلا انتهاء'
                    : 'حتى ${u.expiresAt!.toString().substring(0, 10)}',
                color: u.isExpired ? Brand.red : Brand.mut,
                icon: Icons.event_rounded,
              ),
            ],
          ),

          SizedBox(height: Gap.group),

          // ─────── ٣) حدودُه ───────
          //
          // 🔴 **ثلاثةُ أعمدةٍ لا ثلاثةُ أسطر.** أوّلُ صياغةٍ رصّت الأشرطةَ
          // رأسياً فصارت البطاقةُ ~300 نقطة ⇒ **بطاقتان في الشاشة** من 27
          // حساباً. وهذا يعالج التلاصقَ بخلق مشكلةٍ أسوأ: لا ترى قائمتَك.
          // كشفه اختبارٌ قائمٌ حين خرجت البطاقةُ الثانيةُ عن نافذة 600 نقطة.
          //
          // والعرضُ صفٌّ واحدٌ على الشاشات العريضة، ويعود أسطراً دون 560
          // نقطة — فلا تُضغط الأرقامُ على نافذةٍ ضيّقة.
          if (!u.hasCounts)
            const Text(
              'إحصاءات الاستخدام غير متاحة بعد',
              style: TextStyle(color: Brand.mut, fontSize: 12),
            )
          else if (!_expanded)
            // مضغوط: سطرٌ واحدٌ يحمل نفسَ الأرقام بلا أشرطة.
            Wrap(
              spacing: Gap.item,
              runSpacing: Gap.item,
              children: [
                LimitChip(
                  label: 'عيادات',
                  icon: Icons.store_rounded,
                  used: u.clinics,
                  allowed: u.maxClinics,
                ),
                LimitChip(
                  label: 'أجهزة',
                  icon: Icons.devices_rounded,
                  used: u.deviceCount,
                  allowed: u.maxDevices,
                ),
                LimitChip(
                  label: 'تخزين',
                  icon: Icons.sd_storage_rounded,
                  used: u.storageUsed,
                  allowed: u.storageLimitBytes,
                  valueText: u.storageLimitBytes == null
                      ? humanBytes(u.storageUsed)
                      : '${humanBytes(u.storageUsed)}/'
                            '${humanBytes(u.storageLimitBytes!)}',
                ),
                LimitChip(
                  label: 'مرضى',
                  icon: Icons.people_alt_rounded,
                  used: u.patients,
                  allowed: null,
                ),
              ],
            )
          else ...[
            SectionLabel('الحدود المطبَّقة'),
            LayoutBuilder(
              builder: (context, box) {
                final bars = [
                  LimitBar(
                    barKey: Key('lim-clinics-${u.userId}'),
                    label: 'العيادات',
                    icon: Icons.store_rounded,
                    used: u.clinics,
                    allowed: u.maxClinics,
                  ),
                  LimitBar(
                    barKey: Key('lim-devices-${u.userId}'),
                    label: 'الأجهزة',
                    icon: Icons.devices_rounded,
                    used: u.deviceCount,
                    allowed: u.maxDevices,
                  ),
                  LimitBar(
                    barKey: Key('lim-storage-${u.userId}'),
                    label: 'التخزين',
                    icon: Icons.sd_storage_rounded,
                    used: u.storageUsed,
                    allowed: u.storageLimitBytes,
                    valueText: u.storageLimitBytes == null
                        ? humanBytes(u.storageUsed)
                        : '${humanBytes(u.storageUsed)} / '
                              '${humanBytes(u.storageLimitBytes!)}',
                  ),
                ];
                // 🔴 العتبةُ 760 لا 560: بعرض 560 يصير العمودُ **176 نقطة**
                // فتفيض تسميةُ الحدِّ وقيمتُه (قِيس: فيضٌ بـ88 نقطة). و700
                // تعطي ~220 لكلِّ عمودٍ وهو أدنى ما يتّسع لـ«التخزين» وقيمته.
                if (box.maxWidth < 700) {
                  return Column(
                    children: [
                      for (var i = 0; i < bars.length; i++) ...[
                        if (i > 0) SizedBox(height: Gap.item),
                        bars[i],
                      ],
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < bars.length; i++) ...[
                      if (i > 0) SizedBox(width: Gap.group),
                      Expanded(child: bars[i]),
                    ],
                  ],
                );
              },
            ),
          ],
          SizedBox(height: Gap.item),

          if (u.hasCounts)
            // حجمُ العمل — سطرٌ واحدٌ خفيف (لا حدَّ له فلا شريط).
            Row(
              children: [
                Icon(Icons.people_alt_rounded, size: 13, color: Brand.mut),
                SizedBox(width: Gap.tight),
                Text(
                  '${u.patients} مريض',
                  style: const TextStyle(fontSize: 11.5, color: Brand.mut),
                ),
                SizedBox(width: Gap.group),
                Icon(Icons.image_rounded, size: 13, color: Brand.mut),
                SizedBox(width: Gap.tight),
                Text(
                  '${u.xrays} صورة',
                  style: const TextStyle(fontSize: 11.5, color: Brand.mut),
                ),
              ],
            ),
        ],
      ),
    );
  }

  /// أسماءُ الحدود المتجاوَزة — تُسمّى في الشارة فيعرف المالك ماذا يفعل.
  ///
  /// 🔴 وهذه ليست حالةً فرضية: القياسُ على الإنتاج (2026-09-01) وجد **ثلاثةَ
  /// حساباتٍ** تتجاوز حدَّ العيادات و**اثنين** يتجاوزان التخزين — ولم يكن
  /// شيءٌ من ذلك ظاهراً في اللوحة، لأن المستعمَل كان يُعرض بلا المسموح.
  List<String> _overLimits(UserRow u) => [
    if (u.hasCounts && limitStateOf(u.clinics, u.maxClinics) == LimitState.over)
      'العيادات',
    if (limitStateOf(u.deviceCount, u.maxDevices) == LimitState.over) 'الأجهزة',
    if (limitStateOf(u.storageUsed, u.storageLimitBytes) == LimitState.over)
      'التخزين',
  ];

  /// هل حدودُ الحساب **تخالف** حدودَ خطته المعلنة؟
  ///
  /// يُقارن الحدُّ الفعّال (من الخادم) بحدِّ الخطة الخام. فإن اختلفا فللحساب
  /// تجاوزٌ خاصٌّ يجب أن يُعلَن — وإلا قرأ المالكُ «pro» وظنَّ الحدَّ خمساً
  /// وهو اثنتان. (مقيس: ستةُ حساباتٍ في الإنتاج حدودُها معدَّلة.)
  bool _isCustomised(UserRow u) {
    final plan = _plans[u.planCode];
    if (plan == null || !u.hasPlan) return false;
    for (final k in const ['max_clinics', 'max_devices', 'storage_mb']) {
      final a = plan.features[k];
      final b = u.features[k];
      if (a == null && b == null) continue;
      if ('$a' != '$b') return true;
    }
    return false;
  }
}
