/// ناقل Supabase الحقيقي فوق واجهة SyncTransport — النداءان الحرفيان:
///   POST /rest/v1/rpc/apply_changes  { ops: [...] }
///   POST /rest/v1/rpc/pull_changes   { p_lower, p_page_txid, p_page_seq,
///                                      p_upto, p_limit }
/// بترويسات apikey + Authorization: Bearer (رمز الوصول). عند 401 يُجبَر تحديث
/// الجلسة مرة واحدة ثم يعاد النداء (سلوك supabase-js). المحرك لا يتغير بحرف:
/// الخادم المزيف في الاختبارات أثبت العقد نفسه (0010/0011) وهذا يطابقه.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../sync/archive/cold_archive.dart' show ArchiveTransport;
import '../sync/audit_push.dart' show AuditTransport;
import '../sync/error_push.dart' show ErrorTransport;
import '../sync/retention.dart' show TombstonePurge;
import '../sync/transport.dart';

class TransportException implements Exception {
  TransportException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => 'TransportException($statusCode): $message';
}

class SupabaseTransport
    implements
        SyncTransport,
        ArchiveTransport,
        PatientArchiveSearch,
        TombstonePurge,
        AuditTransport,
        ErrorTransport,
        StorageTransport,
        LicenseTransport,
        NotificationsTransport,
        AccountProbeTransport,
        FileCodeSearchTransport,
        MonthFetchTransport,
        EntityRangeFetchTransport,
        TailFetchTransport,
        ColdPatientReadTransport,
        ActivePatientsTransport,
        PagedPatientSearchTransport,
        HotWindowTransport {
  SupabaseTransport({
    required this.baseUrl,
    required this.anonKey,
    required this.accessToken,
    this.onUnauthorized,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 30),
  }) : _http = httpClient ?? http.Client();

  final String baseUrl;
  final String anonKey;

  /// رمز الوصول الحالي (يُحدَّث استباقياً في خدمة المصادقة).
  final Future<String?> Function() accessToken;

  /// إجبار تحديث الجلسة عند 401 — يعيد الرمز الجديد أو null.
  final Future<String?> Function()? onUnauthorized;

  final http.Client _http;
  final Duration timeout;

  Future<Object?> _rpc(String fn, Map<String, Object?> params) async {
    Future<http.Response> call(String? token) => _http
        .post(
          Uri.parse('$baseUrl/rest/v1/rpc/$fn'),
          headers: {
            'apikey': anonKey,
            'Content-Type': 'application/json',
            if (token != null && token.isNotEmpty)
              'Authorization': 'Bearer $token',
          },
          body: jsonEncode(params),
        )
        .timeout(timeout);

    var res = await call(await accessToken());
    if (res.statusCode == 401 && onUnauthorized != null) {
      final fresh = await onUnauthorized!();
      if (fresh != null && fresh.isNotEmpty) res = await call(fresh);
    }
    // فك UTF-8 صريح من البايتات — حمولات عربية لا تعتمد على ترويسة charset.
    final body = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode >= 400) {
      String msg = body;
      try {
        final b = jsonDecode(body);
        if (b is Map) msg = '${b['message'] ?? b['error'] ?? body}';
      } catch (_) {}
      throw TransportException(msg, statusCode: res.statusCode);
    }
    return body.isEmpty ? null : jsonDecode(body);
  }

  /// م71 — الحذف الفعلي لشواهد القبور القديمة (RPC purge_expired القائم
  /// منذ زمن بلا مستدعٍ). يعيد {purged: n}.
  @override
  Future<int> purgeExpired({required int retainDays}) async {
    final data = await _rpc('purge_expired', {'p_retain_days': retainDays});
    if (data is Map) return (data['purged'] as num?)?.toInt() ?? 0;
    return 0;
  }

  /// م70 — نداء الأرشفة الباردة: يطلب حذف صفوف قديمة من النافذة الساخنة.
  /// الخادم يتحقق بنفسه من الملكية والكيانات وأرضية العمر (المهاجرة 0020)
  /// — القيم هنا مجرد طلب، والضمانة خادمية.
  @override
  Future<int> archiveRows(
    List<Map<String, String>> items, {
    required int minAgeDays,
    int? callerTxid,
  }) async {
    final data = await _rpc('archive_rows', {
      'p_items': items,
      'p_min_age_days': minAgeDays,
      // م133 — صيغة العنصر الواعي بالعدم (Dart 3.12) بطلب المحلل.
      'p_caller_txid': ?callerTxid,
    });
    return data is num ? data.toInt() : int.tryParse('$data') ?? 0;
  }

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    final data = await _rpc('apply_changes', {
      'ops': [for (final o in ops) o.toWire()],
    });
    final results = data is Map
        ? (data['results'] as List? ?? const [])
        : const [];
    return [
      for (final r in results.whereType<Map>())
        ApplyAck(
          opId: '${r['op_id']}',
          id: '${r['id']}',
          serverSeq: (r['server_seq'] as num?)?.toInt(),
          rejected: r['rejected'] == null ? null : '${r['rejected']}',
          // م215 — العلمان كانا يُرسَلان من `apply_changes` ويُطرحان هنا
          // طرحاً كاملاً: `applied` (أطُبّقت كتابتُنا أم غلبَتها ساعةُ
          // الخادم) و`skipped` (عمليةٌ رُئيت سابقاً في `applied_ops`).
          // كلاهما يعني «لم نكتب الآن»، فيُجمعان في علمٍ واحد يقرؤه الدفع.
          applied: r['applied'] == null && r['skipped'] == null
              ? null // خادمٌ أقدم لا يُرسل شيئاً ⇒ السلوكُ القديم
              : r['applied'] == true,
          appliedHlc: r['applied_hlc'] == null ? null : '${r['applied_hlc']}',
        ),
    ];
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    final data = await _rpc('pull_changes', {
      'p_lower': lower,
      'p_page_txid': pageTxid,
      'p_page_seq': pageSeq,
      'p_upto': upto,
      'p_limit': limit,
    });
    final map = data is Map ? data : const {};
    final rows = (map['rows'] as List? ?? const []).whereType<Map>();
    return PullPage(
      rows: [
        for (final r in rows)
          PullRow(
            entity: '${r['entity']}',
            id: '${r['id']}',
            payload: r['payload'] is Map
                ? Map<String, Object?>.from(r['payload'] as Map)
                : const {},
            clinicId: r['clinic_id'],
            hlc: r['_hlc'] as String?,
            deleted:
                r['_deleted'] == true ||
                r['_deleted'] == 1 ||
                r['_deleted'] == 't',
            origin: r['_origin'] as String?,
            serverSeq: (r['server_seq'] as num?)?.toInt() ?? 0,
            txid: (r['txid'] as num?)?.toInt() ?? 0,
          ),
      ],
      safe: (map['safe'] as num?)?.toInt() ?? 0,
      // م65 — أفق الضغط: يحسبه الخادم كأدنى مؤشر مطبَّق بين أجهزة الحساب.
      // غيابه (خادم أقدم) يُبقيه null ⇒ يظل الضغط معطّلاً — فشل آمن مقصود.
      horizon: (map['horizon'] as num?)?.toInt(),
      // م73 — أفق الأرشيف: أعلى txid حُذف بالأرشفة الباردة. غيابه (خادم
      // قبل المهاجرة 0022) يُبقيه null ⇒ لا كشف فجوة، والسلوك كما كان.
      archiveHorizon: (map['archive_horizon'] as num?)?.toInt(),
    );
  }

  /// م472/P0/P2 — جلبُ شهرٍ للجلب عند الطلب بعد إخلاءٍ محليّ.
  /// تُدمَج النتيجةُ محلياً بالمسار نفسه. فارغةٌ عند أيِّ فشل (لا استثناءَ يصعد).
  @override
  Future<List<PullRow>> fetchEntityMonth(
    String entity,
    String month, {
    int limit = 5000,
  }) async {
    try {
      final data = await _rpc('fetch_entity_month', {
        'p_entity': entity,
        'p_month': month,
        'p_limit': limit,
      });
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// م493 — جلبُ نطاقٍ تاريخيّ (`fetch_entity_range`): كيانٌ ومدى
  /// `[from..to]` بترقيم keyset على `(date, id)`. تُدمَج النتيجةُ محلياً
  /// بالمسار نفسه. فارغةٌ عند أيِّ فشل (لا استثناءَ يصعد).
  @override
  Future<List<PullRow>> fetchEntityRange(
    String entity, {
    required String from,
    required String to,
    String? afterDate,
    String? afterId,
    int limit = 1000,
  }) async {
    try {
      final data = await _rpc('fetch_entity_range', {
        'p_entity': entity,
        'p_from': from,
        'p_to': to,
        'p_after_date': afterDate,
        'p_after_id': afterId,
        'p_limit': limit,
      });
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// م474 — محلّلُ صفوفِ `SETOF sync_rows` المشترك (الذيلُ والقراءةُ
  /// الباردةُ والشهرُ — نفسُ الشكلِ سلكياً). مُستخرَجٌ من `fetchEntityMonth`
  /// حرفياً بلا تغييرِ سلوك: كلُّ التطبيعِ والقيمِ الافتراضيةِ كما كانت.
  static List<PullRow> _toPullRows(Object? data) {
    final found = (data as List? ?? const []).whereType<Map>();
    return [
      for (final r in found)
        PullRow(
          entity: '${r['entity']}',
          id: '${r['id']}',
          payload: r['payload'] is Map
              ? Map<String, Object?>.from(r['payload'] as Map)
              : const {},
          clinicId: r['clinic_id'],
          hlc: r['_hlc'] as String?,
          deleted:
              r['_deleted'] == true || r['_deleted'] == 1 || r['_deleted'] == 't',
          origin: r['_origin'] as String?,
          serverSeq: (r['server_seq'] as num?)?.toInt() ?? 0,
          txid: (r['txid'] as num?)?.toInt() ?? 0,
        ),
    ];
  }

  /// م474 — ذيلُ السحب (`pull_tail`): أحدثُ الصفوفِ حسب الإدخال. فارغٌ
  /// عند أيِّ فشل (خادمٌ أقدمُ بلا الدالّةِ أو أوفلاين) — لا استثناءَ يصعد.
  @override
  Future<List<PullRow>> pullTail({int count = 1500}) async {
    try {
      final data = await _rpc('pull_tail', {'p_count': count});
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// م475/ه-2 — بحثٌ خادميٌّ مقسَّمٌ بالاسم/الهاتف/رقم الملف (هجرة 0102).
  @override
  Future<List<PullRow>> searchPatientsPaged({
    required String kind,
    required String query,
    String? afterId,
    int limit = 25,
  }) async {
    try {
      final data = await _rpc('search_patients_paged', {
        'p_q': query,
        'p_kind': kind,
        'p_after_id': afterId,
        'p_limit': limit,
      });
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// م475 — المرضى النشطون بصفحة (`list_active_patients`). فارغةٌ عند أيِّ فشل.
  @override
  Future<List<PullRow>> listActivePatients({
    int months = 6,
    String? afterId,
    int limit = 200,
  }) async {
    try {
      final data = await _rpc('list_active_patients', {
        'p_months': months,
        'p_after_id': afterId,
        'p_limit': limit,
      });
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// م481 — النافذةُ الساخنةُ (`pull_hot_window`). فارغةٌ عند الغيابِ أو
  /// التعذُّر — لا استثناءَ يصعد.
  @override
  Future<List<PullRow>> pullHotWindow({
    int months = 6,
    String? afterEntity,
    String? afterId,
    int limit = 500,
  }) async {
    try {
      final data = await _rpc('pull_hot_window', {
        'p_months': months,
        'p_after_entity': afterEntity,
        'p_after_id': afterId,
        'p_limit': limit,
      });
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// م481 — العلامةُ المائيةُ (`hot_window_watermark`). صفرٌ عند التعذُّر.
  @override
  Future<int> hotWindowWatermark() async {
    try {
      final data = await _rpc('hot_window_watermark', {});
      if (data is int) return data;
      if (data is List && data.isNotEmpty && data.first is int) {
        return data.first as int;
      }
      return 0;
    } catch (_) {
      return 0;
    }
  }

  /// م474 — بحثٌ اسميٌّ بارد (`search_patients_by_name`). فارغٌ عند
  /// الغيابِ أو التعذُّر — لا استثناءَ يصعد.
  @override
  Future<List<PullRow>> searchPatientsByName(String query) async {
    try {
      final data =
          await _rpc('search_patients_by_name', {'p_q': query});
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// م474 — ملفُّ مريضٍ كاملٌ (`fetch_patient_history`). فارغٌ عند
  /// الغيابِ أو التعذُّر — لا استثناءَ يصعد.
  @override
  Future<List<PullRow>> fetchPatientHistory(
      {String? key, String? name}) async {
    try {
      final data = await _rpc('fetch_patient_history', {
        'p_key': key ?? '',
        'p_name': name ?? '',
      });
      return _toPullRows(data);
    } catch (_) {
      return const [];
    }
  }

  /// م490 — البحثُ في أرشيفِ المرضى (`search_patients_paged`).
  /// يدعم: هاتف (`phone`)، رقم ملف (`file`)، اسم (`name`).
  /// البحثُ يشمل كلَّ العياداتِ. فارغةٌ عند الغيابِ أو التعذُّر.
  @override
  Future<List<Map<String, Object?>>> searchPatientsArchive(
    String query, {
    String? kind,
  }) async {
    try {
      // كشفُ النوعِ تلقائياً إن لم يُمرَّر.
      final k = kind ?? _detectArchiveKind(query);
      final data = await _rpc('search_patients_paged', {
        'p_q': query,
        'p_kind': k,
        'p_limit': 25,
      });
      if (data is List) {
        return data
            .whereType<Map>()
            .map((m) => Map<String, Object?>.from(m))
            .toList();
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// م490 — كشفُ نوعِ البحثِ الأرشيفيِّ من النصِّ.
  static String _detectArchiveKind(String query) {
    final q = query.trim();
    // هاتفٌ: يبدأ بصفرٍ أو + أو أرقامٌ طويلةٌ.
    if (q.startsWith('0') || q.startsWith('+')) return 'phone';
    final digits = q.replaceAll(RegExp(r'\D'), '');
    if (digits.length >= 7 && digits.length == q.replaceAll(RegExp(r'\s'), '').length) {
      return 'phone';
    }
    // رقمُ ملفٍّ: أحرفٌ لاتينيةٌ/أرقامٌ (نمطُ رقمِ الملفِّ).
    if (RegExp(r'^[A-Za-z0-9\-_]{2,}$').hasMatch(q)) return 'file';
    // الافتراضيُّ: اسمٌ.
    return 'name';
  }

  /// م73 — تبليغ حالة الجهاز (مرة يومياً): يخبر الخادم بمؤشر هذا الجهاز
  /// كي لا تحذف الأرشفة صفوفاً لم تصله بعد. أفضل جهد — فشله لا يعطّل شيئاً
  /// (الخادم عندئذٍ يرى الجهاز «قديم المؤشر» فيصبح أكثر تحفظاً لا أقل).
  @override
  Future<void> reportSyncState(String deviceId, int cursorTxid) async {
    await _rpc('report_sync_state', {
      'p_device_id': deviceId,
      'p_cursor_txid': cursorTxid,
    });
  }

  /// م79 — دفع قيود سجلّ التدقيق. أفضل جهد: فشله لا يعطّل مزامنة، والقيود
  /// تبقى محلياً بعلامة `pushed = 0` وتُعاد في الدورة التالية.
  @override
  Future<int> pushAudit(List<Map<String, Object?>> events) async {
    final data = await _rpc('push_audit', {'p_events': events});
    return (data is num) ? data.toInt() : 0;
  }

  /// م331 — دفعُ أخطاء العميل. أفضلُ جهدٍ كنظيره: فشلُه لا يعطّل مزامنةً،
  /// والعلامةُ لا تتقدّم إلا بعد النجاح فتُعاد المحاولةُ في الدورة التالية.
  @override
  Future<int> pushClientErrors(List<Map<String, Object?>> rows) async {
    final data = await _rpc('push_client_errors', {'p_rows': rows});
    return (data is num) ? data.toInt() : 0;
  }

  // ── م134 — حصة التخزين (المرحلة ٣) ────────────────────────────────────────
  //  قناتان مع النظام المعتمد على الخادم: قراءة الحصة، وتبليغ القياس. كلاهما
  //  محصورٌ بـauth.uid() داخل الدالة، فلا يقرأ جهازٌ حصة غيره ولا يبلّغ عنه.

  /// م199 — سؤالُ الخادم: هل هذا الحساب مهيَّأ؟ (قبل إظهار معالج الإعداد.)
  /// قراءةٌ واحدة رخيصة — لا تنتظر سحباً كاملاً كي تحكم.
  @override
  Future<Map<String, Object?>> accountConfigProbe() async {
    final data = await _rpc('account_config_probe', const {});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  /// حصة المستخدم واستهلاكه المبلَّغ: {used_bytes, file_count, quota_bytes}.
  @override
  Future<Map<String, Object?>> getMyStorage({String? deviceId}) async {
    // م198 — نمرّر معرّف الجهاز فيعيد الخادم مساهمتَنا مفصولةً عن المجموع.
    final data = await _rpc('get_my_storage', {'p_device_id': deviceId});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  // ── م135 — الترخيص (المرحلة ٥) ────────────────────────────────────────────

  @override
  Future<Map<String, Object?>> verifyLicense(
    Map<String, Object?> device,
  ) async {
    final data = await _rpc('verify_license', {'p_device': device});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  @override
  Future<Map<String, Object?>> activateCode(
    String code,
    Map<String, Object?> device,
  ) async {
    final data = await _rpc('activate_code', {
      'p_code': code,
      'p_device': device,
    });
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  @override
  Future<Map<String, Object?>> setActiveClinics(List<String> clinics) async {
    // م192/ب — اختيار العيادات النشطة (الخادم يتحقق من الحد ويدقّق).
    final data = await _rpc('set_active_clinics', {'p_clinics': clinics});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  @override
  Future<bool> releaseDevice(String deviceId) async {
    // م192/أ — تحرير مقعد الجهاز عند الخروج. أفضل جهد عند المنادي.
    final data = await _rpc('release_my_device', {'p_device_id': deviceId});
    return data == true;
  }

  @override
  Future<Map<String, Object?>> getMySubscription() async {
    final data = await _rpc('get_my_subscription', const {});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  @override
  Future<List<Map<String, Object?>>> listPublicPlans() async {
    final data = await _rpc('list_public_plans', const {});
    if (data is List) {
      return [
        for (final e in data)
          if (e is Map) e.cast<String, Object?>(),
      ];
    }
    return const [];
  }

  /// تبليغ قياس الجهاز (self). يعيد الحالة المحدَّثة نفسها.
  @override
  Future<Map<String, Object?>> reportMyStorage(
    int usedBytes,
    int fileCount, {
    String? deviceId,
  }) async {
    final data = await _rpc('report_my_storage', {
      'p_used_bytes': usedBytes,
      'p_file_count': fileCount,
      // م198 — بلا هذا كانت كل الأجهزة تتقاسم صفَّ `legacy` الواحد.
      'p_device_id': deviceId,
    });
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  // ── المرحلة هـ — الإشعارات داخل التطبيق ───────────────────────────────────

  /// إشعارات المستخدم غير المقروءة (الأقدم أولاً). تفكيكٌ دفاعيّ: كلّ عنصرٍ
  /// خريطةٌ أو يُتخطّى.
  @override
  Future<List<Map<String, Object?>>> getMyNotifications() async {
    final data = await _rpc('get_my_notifications', const {});
    if (data is List) {
      return [
        for (final e in data)
          if (e is Map) e.cast<String, Object?>(),
      ];
    }
    return const [];
  }

  @override
  Future<void> markNotificationRead(String id) async {
    await _rpc('mark_notification_read', {'p_id': id});
  }

  @override
  Future<Map<String, Object?>> getAppUpdate() async {
    final data = await _rpc('get_app_update', const {});
    return data is Map ? data.cast<String, Object?>() : const {};
  }

  /// م384 — `search_patients_by_file_code(p_code)` (هجرة 0097).
  ///
  /// 🔴 **لا تلتقط الاستثناءَ هنا**: تعذُّرُ الشبكة يجب أن يصل المستدعيَ كي
  /// يقول للمستخدم «لم أستطع السؤال» بدل «لا يوجد». والقاعدةُ المقيسةُ في
  /// هذا المشروع أنّ `catch` صامتاً في طبقة النقل يُحوّل الفشلَ إلى نتيجةٍ
  /// فارغةٍ تبدو جواباً — وهو بعينه ما نبّه إليه المالك.
  ///
  /// وتعيد `SETOF sync_rows` ⇒ لكلِّ عنصرٍ `payload` هي حمولةُ صفِّ المريض،
  /// وهي ما يعنينا (`name` و`file_code`). ويُترك التسويةُ إلى الطبقة الأعلى.
  @override
  Future<List<Map<String, Object?>>> searchPatientsByFileCode(
      String code) async {
    final data = await _rpc('search_patients_by_file_code', {'p_code': code});
    if (data is List) {
      return [
        for (final e in data)
          if (e is Map) e.cast<String, Object?>(),
      ];
    }
    return const [];
  }
}
