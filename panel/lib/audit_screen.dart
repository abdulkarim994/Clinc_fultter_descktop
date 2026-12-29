/// شاشة سجل العمليات الشامل (المرحلة ٩): كل عمليات المشرفين — ترشيح بالفئة،
/// بحث بالبريد، حوار تفاصيل قبل/بعد بـ JSON منسّق، وتحميل تدريجي بالصفحات.
///
/// كل الأفعال مصدرها admin_audit الذي تملؤه دوال الخادم في كل عملية كتابة
/// (منذ المرحلة ٢) — فهذه الشاشة نافذة قراءة عليه لا أكثر.
library;

import 'dart:convert' show JsonEncoder;

import 'package:flutter/material.dart';

import 'admin_api.dart';
import 'audit_models.dart';
import 'brand.dart';
import 'toast.dart';
import 'ui_kit.dart';

class AuditScreen extends StatefulWidget {
  const AuditScreen({super.key, required this.api});
  final AdminApi api;

  @override
  State<AuditScreen> createState() => _AuditScreenState();
}

class _AuditScreenState extends State<AuditScreen> {
  static const _pageSize = 30;
  final _rows = <AuditEntry>[];
  final _searchCtl = TextEditingController();

  /// عدد الصفوف الخام المسحوبة من الخادم (قبل ترشيح الفئة المحلي) — أساس
  /// الإزاحة الصحيحة للصفحة التالية.
  int _rawFetched = 0;

  /// null = كل الفئات؛ وإلا نرسل أفعال الفئة المختارة (خادمنا يرشّح بفعلٍ
  /// واحد، فنجمع محلياً حين تضم الفئة أفعالاً عدة).
  AuditCategory? _category;
  String _search = '';
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String _error = '';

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

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
      _rows.clear();
    });
    try {
      final page = await widget.api.auditPage(
        search: _search.isEmpty ? null : _search,
        limit: _pageSize,
        offset: 0,
      );
      if (!mounted) return;
      setState(() {
        _rawFetched = page.rows.length;
        _rows.addAll(_applyCategory(page.rows));
        _total = page.total;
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

  Future<void> _loadMore() async {
    if (_loadingMore || _rawFetched >= _total) return;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.api.auditPage(
        search: _search.isEmpty ? null : _search,
        limit: _pageSize,
        offset: _rawFetched,
      );
      if (!mounted) return;
      setState(() {
        _rawFetched += page.rows.length;
        _rows.addAll(_applyCategory(page.rows));
        _loadingMore = false;
      });
    } on AdminApiException catch (e) {
      setState(() => _loadingMore = false);
      _snack(e.message, err: true);
    }
  }

  List<AuditEntry> _applyCategory(List<AuditEntry> incoming) {
    if (_category == null) return incoming;
    return [
      for (final e in incoming)
        if (e.category == _category) e,
    ];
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
          'سجل العمليات',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            key: const Key('audit-refresh'),
            tooltip: 'تحديث',
            onPressed: _loading ? null : _reset,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          _searchBar(),
          _categoryChips(),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  // _load يمسح الصفوف ويعيد ضبط الإزاحة بنفسه، فالإعادة نداءٌ له.
  void _reset() => _load();

  Widget _searchBar() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
    child: TextField(
      key: const Key('audit-search'),
      controller: _searchCtl,
      decoration: InputDecoration(
        isDense: true,
        hintText: 'بحث ببريد المشرف أو المستخدم…',
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        suffixIcon: _search.isEmpty
            ? null
            : IconButton(
                key: const Key('audit-search-clear'),
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () {
                  _searchCtl.clear();
                  setState(() => _search = '');
                  _reset();
                },
              ),
      ),
      onSubmitted: (v) {
        setState(() => _search = v.trim());
        _reset();
      },
    ),
  );

  Widget _categoryChips() => SizedBox(
    height: 44,
    child: ListView(
      key: const Key('audit-cats'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(end: 6),
          child: ChoiceChip(
            key: const Key('audit-cat-all'),
            label: const Text('الكل', style: TextStyle(fontSize: 12)),
            selected: _category == null,
            onSelected: (_) {
              setState(() => _category = null);
              _reset();
            },
          ),
        ),
        for (final c in AuditCategory.values)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: ChoiceChip(
              key: Key('audit-cat-${c.name}'),
              label: Text(
                auditCategoryLabel(c),
                style: const TextStyle(fontSize: 12),
              ),
              selected: _category == c,
              onSelected: (_) {
                setState(() => _category = c);
                _reset();
              },
            ),
          ),
      ],
    ),
  );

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
                onPressed: _reset,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      );
    }
    if (_rows.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('لا عمليات مطابقة.', style: TextStyle(color: Brand.mut)),
        ),
      );
    }
    final canMore = _rawFetched < _total;
    return RefreshIndicator(
      onRefresh: () async => _reset(),
      child: ListView.builder(
        key: const Key('audit-list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
        itemCount: _rows.length + (canMore ? 1 : 0),
        itemBuilder: (context, i) {
          if (i >= _rows.length) {
            // آخر عنصر: زر «حمّل المزيد» (يظهر ما دام في الخادم بقية).
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: _loadingMore
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : OutlinedButton.icon(
                        key: const Key('audit-load-more'),
                        onPressed: _loadMore,
                        icon: const Icon(Icons.expand_more_rounded, size: 18),
                        label: const Text('حمّل المزيد'),
                      ),
              ),
            );
          }
          return _entryTile(_rows[i]);
        },
      ),
    );
  }

  Color _catColor(AuditCategory c) => switch (c) {
    AuditCategory.subscription => Brand.brand,
    AuditCategory.status => Brand.amber,
    AuditCategory.limits => Brand.brand700,
    AuditCategory.codes => Brand.green,
    AuditCategory.comms => Brand.brand,
    AuditCategory.system => Brand.mut,
    AuditCategory.danger => Brand.red,
  };

  Widget _entryTile(AuditEntry e) {
    final col = _catColor(e.category);
    final when = e.at == null ? '' : e.at.toString().substring(0, 16);
    // م321 — لونُ الفئةِ على الحافّة: يُفرَز السجلُّ بالعينِ دون قراءةِ نصّ.
    // 🔴 السجلُّ يبقى كثيفاً عمداً — هو **دفترُ أحداثٍ** لا بطاقةَ حساب،
    //    والمالكُ يمسحه رأسيّاً بحثاً عن واقعةٍ، فالتنفُّسُ هنا يُبطئ لا يُريح.
    return PanelCard(
      key: Key('audit-row-${e.id}'),
      flagColor: col,
      padding: EdgeInsets.zero,
      child: ListTile(
        dense: true,
        onTap: () => _showDetail(e),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: col.withValues(alpha: .12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(_catIcon(e.category), size: 20, color: col),
        ),
        title: Text(
          e.label,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (e.targetEmail.isNotEmpty)
              Text(
                'على: ${e.targetEmail}',
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
            Text(
              '${e.actorEmail} · $when',
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10.5, color: Brand.mut),
            ),
          ],
        ),
        trailing: const Icon(
          Icons.chevron_left_rounded,
          size: 18,
          color: Brand.mut,
        ),
      ),
    );
  }

  IconData _catIcon(AuditCategory c) => switch (c) {
    AuditCategory.subscription => Icons.workspace_premium_rounded,
    AuditCategory.status => Icons.toggle_on_rounded,
    AuditCategory.limits => Icons.tune_rounded,
    AuditCategory.codes => Icons.vpn_key_rounded,
    AuditCategory.comms => Icons.notifications_rounded,
    AuditCategory.system => Icons.settings_rounded,
    AuditCategory.danger => Icons.warning_amber_rounded,
  };

  Future<void> _showDetail(AuditEntry e) async {
    const enc = JsonEncoder.withIndent('  ');
    String pretty(Object? v) => v == null ? '—' : enc.convert(v);
    final before = e.detail['before'];
    final after = e.detail['after'];
    // بلا صورة قبل/بعد ⇒ نعرض كامل detail كما هو.
    final plain = !e.hasBeforeAfter;

    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        key: const Key('audit-detail-dialog'),
        title: Text(e.label, style: const TextStyle(fontSize: 16)),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _kv('المشرف', e.actorEmail),
                if (e.targetEmail.isNotEmpty) _kv('المستخدم', e.targetEmail),
                _kv(
                  'الوقت',
                  e.at == null ? '—' : e.at.toString().substring(0, 19),
                ),
                const Divider(height: 18),
                if (plain)
                  _jsonBlock('التفاصيل', pretty(e.detail))
                else ...[
                  _jsonBlock('قبل', pretty(before)),
                  const SizedBox(height: 8),
                  _jsonBlock('بعد', pretty(after)),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 60,
          child: Text(
            k,
            style: const TextStyle(fontSize: 11.5, color: Brand.mut),
          ),
        ),
        Expanded(
          child: Text(
            v,
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 12.5),
          ),
        ),
      ],
    ),
  );

  Widget _jsonBlock(String label, String json) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 3),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Brand.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Brand.line),
        ),
        child: SelectableText(
          json,
          textDirection: TextDirection.ltr,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
        ),
      ),
    ],
  );
}
