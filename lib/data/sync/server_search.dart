/// م475/ه-2 — بحث المرضى الخادميّ المقسَّم: تصنيفُ الاستعلام + جلسةُ الصفحات.
///
/// ## التصنيف (يُطابق مسارَ البحث المحليّ)
///  * **هاتف**: أرقامٌ فقط بطولِ ≥ 7 بعد التطبيع (`normPhone`).
///  * **رقمُ ملف**: يُقبَل بصيغته المعتمدة (`normalizeFileCode`) أو بادئتها.
///  * **اسم**: ما عدا ذلك (طولُه ≥ 2).
///
/// ## الجلسة
/// تُحمّل صفحةً بعد صفحة (`afterId` keyset) وتدمجها محلياً بالمسار نفسه
/// (`mergePage` — مُحايدُ التكرار عبر HLC). تنتهي عند صفحةٍ أقصرَ من الحدّ.
/// **لا ترمي أبداً**: أيُّ عطلٍ = انتهاءٌ هادئٌ بما دُمج حتى الآن.
library;

import '../../core/file_code.dart' show normalizeFileCode;
import '../../core/utils/ar_normalize.dart' show normPhone;
import 'context.dart';
import 'pull.dart' show mergePageInBatches;
import 'transport.dart' show PagedPatientSearchTransport, PullRow;

enum ServerSearchKind { phone, file, name }

/// يصنّف الاستعلامَ إلى هاتفٍ أو رقمِ ملفٍّ أو اسم. `null` إن كان قصيراً جداً.
ServerSearchKind? classifyServerQuery(String raw) {
  final q = raw.trim();
  if (q.length < 2) return null;
  final digits = normPhone(q);
  if (digits.length >= 7 && RegExp(r'^[\d\s\-+().٠-٩۰-۹]+$').hasMatch(q)) {
    return ServerSearchKind.phone;
  }
  if (normalizeFileCode(q) != null) return ServerSearchKind.file;
  // بادئةُ رقمِ ملفٍّ (مثل «101» أو «101P») تُعامَل ملفاً لا اسماً.
  if (RegExp(r'^[A-Za-z]*\d+[A-Za-z]*$').hasMatch(q)) {
    return ServerSearchKind.file;
  }
  return ServerSearchKind.name;
}

String _kindName(ServerSearchKind k) => switch (k) {
      ServerSearchKind.phone => 'phone',
      ServerSearchKind.file => 'file',
      ServerSearchKind.name => 'name',
    };

/// صفحةُ نتائجٍ خادميّةٍ واحدة.
class ServerSearchPage {
  const ServerSearchPage({
    required this.rows,
    required this.hasMore,
    required this.lastId,
    required this.merged,
  });

  /// صفوفُ المرضى كما وصلت (تُعاد بناؤها بالمسار المحلي).
  final List<PullRow> rows;
  final bool hasMore;
  final String? lastId;

  /// عددُ ما دُمج فعلاً في القاعدة المحلية (للمُعلِن عن التغيير).
  final int merged;
}

/// يجلب صفحةً واحدةً من بحث الخادم. [afterId] = آخرُ معرّفٍ شوهد (null للأولى).
/// يعيد صفحةً فارغةً عند الغياب أو التعذّر — ولا يرمي أبداً.
Future<ServerSearchPage> fetchServerSearchPage(
  SyncContext ctx, {
  required String query,
  String? afterId,
  int limit = 25,
}) async {
  const empty = ServerSearchPage(rows: [], hasMore: false, lastId: null, merged: 0);
  try {
    if (ctx.isStaleEpoch || !ctx.replicationAdmitted || ctx.sparseReplication) {
      return empty;
    }
    final kind = classifyServerQuery(query);
    if (kind == null) return empty;
    if (!ctx.isOnline()) return empty;
    final t = ctx.transport;
    if (t is! PagedPatientSearchTransport) return empty;
    final rows = await (t as PagedPatientSearchTransport).searchPatientsPaged(
      kind: _kindName(kind),
      query: query.trim(),
      afterId: afterId,
      limit: limit,
    );
    if (rows.isEmpty) return empty;
    var merged = 0;
    try {
      merged = await mergePageInBatches(ctx, rows);
    } catch (_) {/* دُمج ما دُمج */}
    if (ctx.isStaleEpoch) return empty;
    return ServerSearchPage(
      rows: rows,
      hasMore: rows.length >= limit,
      lastId: rows.last.id,
      merged: merged,
    );
  } catch (_) {
    return empty;
  }
}
