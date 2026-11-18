/// ف4/الديون — **جلسةُ البحث السحابيّ في الديون** (منطقٌ بلا واجهة).
///
/// تشترك فيها شاشتا الديون (الهاتف `debts_section` والمكتب `debts_desktop`)
/// عبر لوحةٍ واحدة (`debts_cloud_search_panel.dart`) — قاعدةُ المنصّتين.
///
/// ## ما تضمنه
///
///  * **عرضٌ فقط**: الصفوفُ في الذاكرة ([rows]) ولا تُدمَج في القاعدة
///    المحلية (لا `mergePage`) ⇒ لا يتغيّر عددُ المرضى ولا الديون محلياً.
///  * **20 ثم «المزيد» 20** بـkeyset (التاريخ تنازلاً + المعرّف)، و**بلا
///    تكرار**: معرّفٌ رُئي لا يُضاف ثانيةً حتى لو أعاده الخادم.
///  * **الردودُ القديمة تُسقط**: كلُّ بحثٍ جديدٍ يرفع رقمَ الجيل، وردٌّ يحمل
///    جيلاً أقدمَ يُهمل (كتابةٌ سريعةٌ لا تُظهر نتائجَ حرفٍ سابق).
///  * **«تعذّر الوصول» ≠ «لا نتائج»**: [error] للأولى و[noResults] للثانية،
///    ولا تجتمعان.
library;

import '../../data/cloud/debts_cloud_transport.dart';

/// معاييرُ البحث الحاليّة (اسمٌ و/أو مدى تاريخ + حالةٌ + عيادة).
class DebtsCloudCriteria {
  const DebtsCloudCriteria({
    this.q = '',
    this.from,
    this.to,
    this.status,
    this.clinic,
  });

  final String q;
  final String? from;
  final String? to;
  final String? status;
  final String? clinic;

  /// لا يُسأل الخادم إلا باسمٍ من حرفين فأكثر **أو** بمدى تاريخٍ مكتمل.
  bool get isRunnable =>
      q.trim().length >= 2 ||
      ((from ?? '').isNotEmpty && (to ?? '').isNotEmpty);
}

class DebtsCloudSearchSession {
  DebtsCloudSearchSession(this._transport, {this.pageSize = kDebtsCloudPageSize});

  /// `null` = لا قناةَ سحابية ⇒ كلُّ بحثٍ يُنتج [error] (لا «لا نتائج»).
  final DebtsCloudSearchTransport? _transport;
  final int pageSize;

  final List<DebtCloudRow> rows = [];
  final Set<String> _seen = {};
  DebtsCloudCriteria _criteria = const DebtsCloudCriteria();
  int _gen = 0;

  bool loading = false;
  bool hasMore = false;
  bool error = false;
  bool searched = false;

  /// «لا نتائج» صادقة: سؤالٌ نجح وعاد فارغاً.
  bool get noResults => searched && !error && !loading && rows.isEmpty;

  DebtsCloudCriteria get criteria => _criteria;

  /// بحثٌ جديدٌ من الصفحة الأولى. يُلغي ما قبله (الجيل).
  Future<void> search(DebtsCloudCriteria c) async {
    _criteria = c;
    final gen = ++_gen;
    rows.clear();
    _seen.clear();
    hasMore = false;
    error = false;
    searched = false;
    if (!c.isRunnable) {
      loading = false;
      return;
    }
    await _fetch(gen, afterDate: null, afterId: null);
  }

  /// الصفحةُ التالية (20 أخرى) للمعايير نفسِها.
  Future<void> more() async {
    if (loading || !hasMore || rows.isEmpty) return;
    final last = rows.last;
    await _fetch(_gen, afterDate: last.date, afterId: last.id);
  }

  Future<void> _fetch(
    int gen, {
    required String? afterDate,
    required String? afterId,
  }) async {
    final t = _transport;
    loading = true;
    try {
      if (t == null) throw StateError('لا قناةَ سحابية');
      final c = _criteria;
      final fetched = await t.searchDebts(DebtsCloudQuery(
        q: c.q,
        from: c.from,
        to: c.to,
        status: c.status,
        clinic: c.clinic,
        afterDate: afterDate,
        afterId: afterId,
        limit: pageSize + 1,
      ));
      if (gen != _gen) return; // ردٌّ قديمٌ ⇒ يُسقط
      hasMore = fetched.length > pageSize;
      final page = hasMore ? fetched.sublist(0, pageSize) : fetched;
      for (final r in page) {
        if (_seen.add(r.id)) rows.add(r);
      }
      error = false;
    } catch (_) {
      if (gen != _gen) return;
      error = true;
      hasMore = false;
    } finally {
      if (gen == _gen) {
        loading = false;
        searched = true;
      }
    }
  }
}
