/// T2 — قبل إنشاء مريضٍ ضمنياً (أول زيارةٍ باسمٍ جديد) يُسأل الخادمُ إن كان
/// الاسمُ لمريضٍ قائمٍ لم يُنزَّل محلياً (سجلُّ المرضى صار جزئياً: 0130).
///
/// لولا ذلك: اسمٌ قديمٌ غيرُ محلّيٍّ ⇒ ملفٌّ ثانٍ (أو كتابةٌ فوق صفّه بمفتاح الاسم)
/// ورقمُ ملفٍّ مكرّر. أفضلُ جهد: بلا شبكة/علمٍ مطفأ/خطأ ⇒ يُكمل المسارُ المحليُّ كما كان.
library;

import 'dart:async' show TimeoutException;

import '../../core/utils/ar_normalize.dart' show arNorm, arNormSql;
import '../../data/db/local_db.dart' show LocalDb, Row;
import '../../data/repositories/repositories.dart' show Repositories;

/// يعيد عددَ الصفوف التي رجعت من الخادم (0 = لا حاجة/لا نتيجة). لا يرمي.
Future<int> consultServerForNewPatient(
  Repositories repos, {
  required String name,
  required Future<List<Row>> Function(String query) searchServer,
  Duration timeout = const Duration(seconds: 6),
}) async {
  try {
    final n = name.trim();
    if (n.length < 2) return 0;
    final owner = repos.db.getOwnerUid();
    final local = repos.db.query(
      'SELECT 1 FROM patients WHERE _deleted = 0 AND ${arNormSql('name')} = ?'
      '${owner == null ? '' : ' AND ${LocalDb.ownerPredicate()}'} LIMIT 1',
      [arNorm(n), ?owner],
    );
    if (local.isNotEmpty) return 0; // موجودٌ محلياً — حارسُ الهويّة يعمل عليه.
    final found = await searchServer(n).timeout(timeout);
    return found.length;
  } on TimeoutException {
    return 0;
  } catch (_) {
    return 0;
  }
}

/// هل الاسمُ (مطبَّعاً) موجودٌ في سجلّ المرضى المحليّ؟ متزامن — يُستعمل قبل
/// أيِّ انتظار كي لا يُضاف فاصلٌ غيرُ متزامنٍ لحفظٍ لا يحتاج الخادم.
bool localPatientNameExists(Repositories repos, String name) {
  try {
    final n = name.trim();
    if (n.length < 2) return true;
    final owner = repos.db.getOwnerUid();
    return repos.db.query(
      'SELECT 1 FROM patients WHERE _deleted = 0 AND ${arNormSql('name')} = ?'
      '${owner == null ? '' : ' AND ${LocalDb.ownerPredicate()}'} LIMIT 1',
      [arNorm(n), ?owner],
    ).isNotEmpty;
  } catch (_) {
    return true; // شك ⇒ لا انتظار (الحارسُ المحليُّ يعمل كما كان)
  }
}
