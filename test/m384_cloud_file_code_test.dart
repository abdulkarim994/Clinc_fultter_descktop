/// ============================================================================
///  اختبارات م384 — البحثُ السحابيُّ برقمِ الملفّ (هجرة 0097)
/// ============================================================================
///
///  مطلبُ المالك حرفياً: «البحثُ محليٌّ أوّلاً ثمّ سحابيٌّ عند عدم العثور
///  محلياً ... **وتعذُّرُ الاتصال لا يعني أنّ الملفَّ غيرُ موجود**».
///
///  ⇒ الحارسُ المركزيُّ هنا هو **التمييزُ بين ثلاثِ نتائجَ لا نتيجتين**:
///   ① `none`        — سُئل الخادمُ **وأجاب** أنّه لا يعرفه.
///   ② `onServer`    — موجودٌ هناك ولم يصل هذا الجهاز.
///   ③ `unreachable` — **لم نستطع السؤال**، فلا نعلم.
///
///  وخلطُ ③ بـ① هو العطبُ بعينه: «لا يوجد» عن ملفٍّ موجودٍ يدفع الموظّفةَ
///  إلى إنشاء ملفٍّ ثانٍ لمريضٍ واحدٍ، فيُوزَّع حسابُه بين ملفّين.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show FileCodeSearchTransport;
import 'package:dental_clinic_flutter/features/patients/file_code_lookup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

/// نقلٌ مزيَّفٌ يعيد ما يُلقَّن — أو **يرمي** لمحاكاة انقطاعِ الشبكة.
class _FakeCloud implements FileCodeSearchTransport {
  _FakeCloud({this.rows = const [], this.throws = false});

  final List<Map<String, Object?>> rows;
  final bool throws;
  int calls = 0;
  String? lastCode;

  @override
  Future<List<Map<String, Object?>>> searchPatientsByFileCode(
      String code) async {
    calls++;
    lastCode = code;
    if (throws) throw const SocketException('no network');
    return rows;
  }
}

/// صفٌّ بشكل `SETOF sync_rows` — الحمولةُ في `payload` كما يعيدها الخادم.
Map<String, Object?> serverRow(String name, String code) => {
      'entity': 'patients',
      'id': name,
      'payload': {'name': name, 'file_code': code},
      '_deleted': false,
    };

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m384c_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    syncFlags.resetForTest();
    db.execute(
      "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
      "VALUES ('license.cache', ?, datetime('now'))",
      [
        jsonEncode({
          'enforce': true,
          'status': 'active',
          'expires_at':
              DateTime.now().add(const Duration(days: 30)).toIso8601String(),
          'features': const <String, Object?>{},
        })
      ],
    );
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م384/ح — محليٌّ أوّلاً: الخادمُ لا يُسأل بلا داعٍ', () {
    test('🔴 مطابقٌ محلياً ⇒ **صفرُ نداءاتٍ** للخادم', () {
      // سؤالُ الخادم عند كلِّ مسحةٍ ناجحةٍ يُبطئ العملَ اليوميَّ بلا فائدة،
      // والمريضُ واقفٌ ينتظر.
      repos.patients
          .upsertLocal({'id': 'سالم', 'name': 'سالم', 'file_code': '102AB'});
      final cloud = _FakeCloud(rows: [serverRow('غريب', '102AB')]);

      return lookupFileCodeFull(repos.patients, '102AB', transport: cloud)
          .then((r) {
        expect(r.kind, FileCodeLookupKind.one);
        expect(r.soleName, 'سالم');
        expect(cloud.calls, 0, reason: '🔴 سُئل الخادمُ ولا داعي');
      });
    });

    test('ما ليس رقماً ⇒ صفرُ نداءات', () async {
      final cloud = _FakeCloud();
      final r = await lookupFileCodeFull(repos.patients, 'سالم',
          transport: cloud);
      expect(r.kind, FileCodeLookupKind.notACode);
      expect(cloud.calls, 0);
    });

    test('تعارضٌ محليٌّ ⇒ صفرُ نداءات (التعارضُ يُحسم عند المستخدم)', () async {
      repos.patients
          .upsertLocal({'id': 'أ', 'name': 'أ', 'file_code': '105AB'});
      repos.patients
          .upsertLocal({'id': 'ب', 'name': 'ب', 'file_code': '105AB'});
      final cloud = _FakeCloud();

      final r = await lookupFileCodeFull(repos.patients, '105AB',
          transport: cloud);

      expect(r.kind, FileCodeLookupKind.many);
      expect(cloud.calls, 0);
    });

    test('🔴 لا مطابقَ محلياً ⇒ **يُسأل الخادمُ** بالرقم المطبَّع', () {
      // مطلبُ المالك: «لا تكتفِ بالبحث المحليِّ وتعتبره إكمالاً للمطلب».
      final cloud = _FakeCloud();
      // يُكتب بأحرفٍ صغيرةٍ وشرطةٍ وأرقامٍ عربيةٍ — ويُرسل مطبَّعاً.
      return lookupFileCodeFull(repos.patients, '١٠٢-ab', transport: cloud)
          .then((_) {
        expect(cloud.calls, 1, reason: '🔴 لم يُسأل الخادمُ إطلاقاً');
        expect(cloud.lastCode, '102AB',
            reason: 'أُرسل الرقمُ خامّاً لا مطبَّعاً ⇒ لا يطابق شيئاً');
      });
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م384/ط — 🔴 ثلاثُ نتائجَ لا نتيجتان', () {
    test('🔴 موجودٌ على الخادم ⇒ onServer لا none، ويُسمّي المريض', () async {
      final cloud = _FakeCloud(rows: [serverRow('هدى', '107CD')]);

      final r = await lookupFileCodeFull(repos.patients, '107CD',
          transport: cloud);

      expect(r.kind, FileCodeLookupKind.onServer,
          reason: '🔴 قيلَ «لا يوجد» عن ملفٍّ موجودٍ في الحساب');
      expect(r.serverNames, ['هدى']);
      // 🔴 ولا يُفتح: الصفُّ ليس على الجهاز، ففتحُه يعرض شاشةً فارغة.
      expect(r.soleName, isNull);
      expect(r.rows, isEmpty);
    });

    test('🔴 انقطاعُ الشبكة ⇒ unreachable لا none', () async {
      // **هذا الاختبارُ هو نصُّ تنبيهِ المالك حرفياً.**
      final cloud = _FakeCloud(throws: true);

      final r = await lookupFileCodeFull(repos.patients, '108KL',
          transport: cloud);

      expect(r.kind, FileCodeLookupKind.unreachable,
          reason: '🔴 تعذُّرُ الاتصال عُومل كدليلِ عدمِ وجود');
      expect(r.code, '108KL', reason: 'الرقمُ يبقى ليُعاد سؤالُه');
    });

    test('🔴 سُئل الخادمُ وأجاب بالفراغ ⇒ none حقيقيّة', () async {
      // وهذه الحالةُ الوحيدةُ التي يجوز فيها «لا يوجد» جزماً.
      final cloud = _FakeCloud(rows: const []);

      final r = await lookupFileCodeFull(repos.patients, '109MN',
          transport: cloud);

      expect(r.kind, FileCodeLookupKind.none);
      expect(cloud.calls, 1, reason: 'الجزمُ بلا سؤالٍ لا يجوز');
    });

    test('نقلٌ لا يدعم الدالّةَ (خادمٌ أقدم/وضعٌ محليّ) ⇒ محليٌّ بحتٌ آمن', () async {
      final r = await lookupFileCodeFull(repos.patients, '110PS',
          transport: Object());
      expect(r.kind, FileCodeLookupKind.none);
    });

    test('🔴 والأحرفُ الملتبسةُ مرفوضةٌ — لا تُسأل السحابةُ عنها', () async {
      // كتبتُ `110PQ` في أوّل صياغةٍ لهذا الاختبار فسقط: `Q` **محذوفٌ من
      // الأبجدية عمداً** لالتباسه بـ`0` على لاصقةٍ تُقرأ بالعين، ومعه `I`
      // و`O`. فزلّتي أثبتت أنّ الحارسَ يعمل، وصارت حارساً: رقمٌ فيه حرفٌ
      // ملتبسٌ **ليس رقمَ ملفٍّ** فلا يُستهلك نداءٌ شبكيٌّ له، ولا يُقال
      // للمستخدم «لا يوجد» عن شيءٍ لم يكن رقماً أصلاً.
      //
      // 🔴 وكشف الاختبارُ نفسُه تناقضاً في توثيق م383: كان يقول إنّ `E`
      //  محذوفةٌ أيضاً — والثابتُ يحويها (٢٣ حرفاً = ٢٦ ناقصَ ثلاثة). فصُحّح
      //  **التعليقُ** لأنّ الكودَ هو الصحيح، ولم يُغيَّر الثابتُ: تغييرُ
      //  الأبجدية يُبطل أرقاماً قد تكون مطبوعةً سلفاً.
      for (final bad in const ['110PQ', '110IO', '112QQ', '113OO']) {
        final cloud = _FakeCloud();
        final r =
            await lookupFileCodeFull(repos.patients, bad, transport: cloud);
        expect(r.kind, FileCodeLookupKind.notACode,
            reason: '«$bad» يحوي حرفاً ملتبساً فلا يُعامَل رقمَ ملفّ');
        expect(cloud.calls, 0, reason: 'استُهلك نداءٌ شبكيٌّ لِما ليس رقماً');
      }
      // و`E` مقبولةٌ فعلاً — تثبيتُ الواقع المقيس لا التعليق.
      final cloud = _FakeCloud();
      final ok = await lookupFileCodeFull(repos.patients, '111EE',
          transport: cloud);
      expect(ok.kind, FileCodeLookupKind.none,
          reason: 'E داخلةٌ في الأبجدية ⇒ رقمٌ صحيحُ الصيغة');
      expect(cloud.calls, 1);
    });

    test('null ⇒ لا انفجارَ ولا نداء', () async {
      final r = await lookupFileCodeFull(repos.patients, '111RS',
          transport: null);
      expect(r.kind, FileCodeLookupKind.none);
    });

    test('صفوفٌ خادميّةٌ بلا اسمٍ في الحمولة ⇒ لا onServer كاذبة', () async {
      // حمولةٌ مشوَّهةٌ لا تُنتج «موجودٌ على الخادم» بلا اسمٍ يُقال للمستخدم.
      final cloud = _FakeCloud(rows: [
        {'entity': 'patients', 'id': 'x', 'payload': {'file_code': '112TU'}}
      ]);

      final r = await lookupFileCodeFull(repos.patients, '112TU',
          transport: cloud);

      expect(r.kind, FileCodeLookupKind.none);
    });

    test('أكثرُ من صفٍّ على الخادم ⇒ الأسماءُ كلُّها بلا تكرار', () async {
      final cloud = _FakeCloud(rows: [
        serverRow('نور', '113VW'),
        serverRow('نور', '113VW'), // مكرَّرٌ (جهازان رفعا الصفَّ نفسَه)
        serverRow('ليان', '113VW'),
      ]);

      final r = await lookupFileCodeFull(repos.patients, '113VW',
          transport: cloud);

      expect(r.kind, FileCodeLookupKind.onServer);
      expect(r.serverNames, ['نور', 'ليان']);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م384/ي — الرسائلُ تعطي مخرجاً مختلفاً لكلِّ حالة', () {
    test('🔴 «موجودٌ على الخادم» يمنع الإنشاءَ صريحاً', () {
      final m = fileCodeLookupMessage(const FileCodeLookupResult(
          FileCodeLookupKind.onServer,
          code: '107CD',
          serverNames: ['هدى']));
      expect(m, contains('هدى'), reason: 'يسمّي المريضَ فيطمئنّ المستخدم');
      expect(m, contains('المزامنة'), reason: 'المخرجُ فعلٌ حقيقيّ');
      expect(m, contains('لا تنشئ'),
          reason: '🔴 بلا هذا النهيِ يُنشأ ملفٌّ ثانٍ لمريضٍ له ملفّ');
    });

    test('🔴 «تعذّر السؤال» ينفي الجزمَ صريحاً', () {
      final m = fileCodeLookupMessage(const FileCodeLookupResult(
          FileCodeLookupKind.unreachable,
          code: '108KL'));
      expect(m, contains('لا يعني أن الملف غير موجود'),
          reason: '🔴 نصُّ تنبيهِ المالك — يُقال للمستخدم لا يُفترض فهمُه');
      expect(m, contains('الاتصال'));
    });

    test('و«لا يوجد» صارت تشمل السحابةَ لا الجهازَ وحدَه', () {
      final m = fileCodeLookupMessage(
          const FileCodeLookupResult(FileCodeLookupKind.none, code: '109MN'));
      expect(m, contains('السحابة'),
          reason: 'الجزمُ يجب أن يذكر أنّ الحسابَ كلَّه سُئل');
    });

    test('ولا حالةَ تعيد نصّاً فارغاً', () {
      for (final k in FileCodeLookupKind.values) {
        final m = fileCodeLookupMessage(
            FileCodeLookupResult(k, code: '100AA', serverNames: const ['س']));
        expect(m.trim(), isNotEmpty, reason: 'الحالة $k بلا رسالة');
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م384/ك — حارسُ مصدرٍ: المسارُ **مربوطٌ** لا خطّافاً معلَّقاً', () {
    // 🔴 الدرسُ المدفوعُ ثمنُه في هذه الجولة: كان في المستودع مسلكُ «محليٌّ
    //  ثمّ سحابيّ» للهاتف — **وقِيس أنّه ميّتٌ**: `coldPhoneSearch` لا يُسنَد
    //  في `lib` كلِّه، و`isOnline` افتراضُها `false`. فبوّابتان مستقلّتان
    //  تضمنان ألّا يعمل، والكودُ يبدو موجوداً. وهذه الحرّاسُ تمنع تكرارَه.

    test('🔴 المستقبِلُ ينادي البحثَ الكاملَ (لا المحليَّ وحدَه)', () {
      final src = liveCode('lib/features/patients/file_code_scan.dart');
      expect(src, contains('lookupFileCodeFull'),
          reason: '🔴 بلا هذا النداء يبقى البحثُ محلياً — وهو ما رفضه المالك');
    });

    test('🔴 والنقلُ يُقرأ من المزوّد فعلاً (لا يُمرَّر null دائماً)', () {
      final src = liveCode('lib/features/patients/file_code_scan.dart');
      expect(src, contains('ref.read(transportProvider)'),
          reason: '🔴 خطّافٌ لا يُسنَد = مسارٌ ميّتٌ يبدو موجوداً');
    });

    test('🔴 والنقلُ الحقيقيُّ يُنفّذ الواجهةَ', () {
      final src = liveCode('lib/data/cloud/supabase_transport.dart');
      expect(src, contains('FileCodeSearchTransport'),
          reason: 'SupabaseTransport لا يُنفّذ الواجهةَ ⇒ `is` يفشل دائماً');
      expect(src, contains("_rpc('search_patients_by_file_code'"),
          reason: 'لا نداءَ للدالّة الخادميّة');
    });

    test('🔴 والحالتان السحابيّتان معروضتان في الواجهة', () {
      final src = liveCode('lib/features/patients/file_code_scan.dart');
      expect(src, contains('file-code-on-server'));
      expect(src, contains('file-code-unreachable'));
    });

    test('🔴 ولا زرَّ إنشاءٍ في الحالتين السحابيّتين', () {
      // موجودٌ على الخادم ⇒ الإنشاءُ يصنع ملفاً ثانياً. ولم نستطع السؤال ⇒
      // الإنشاءُ على جهلٍ مقامرة. فالحوارُ إخبارٌ بزرِّ إغلاقٍ وحدَه.
      final src = liveCode('lib/features/patients/file_code_scan.dart');
      final i = src.indexOf('void _showFileCodeInfo');
      expect(i, isNot(-1));
      final body = src.substring(i, src.length);
      final end = body.indexOf('\n}');
      final fn = body.substring(0, end == -1 ? body.length : end);
      expect(fn, isNot(contains('file-code-create')),
          reason: '🔴 زرُّ إنشاءٍ هنا يخلق الملفَّ المكرَّرَ الذي نتجنّبه');
    });

    test('الهجرةُ والشاهدُ موجودان في المستودع', () {
      expect(
          File('supabase/migrations/0097_search_patients_by_file_code.sql')
              .existsSync(),
          isTrue);
      final w = File('supabase/witnesses/witness_0097_file_code_search.sql');
      expect(w.existsSync(), isTrue);
      // الشاهدُ ينتهي دائماً باستثناءٍ ⇒ لا صفَّ يبقى في الإنتاج.
      expect(w.readAsStringSync(), contains("raise exception 'WITNESS_OK'"));
    });

    test('🔴 والدالّةُ الخادميّةُ INVOKER لا DEFINER في ملفِّ الهجرة', () {
      // DEFINER كانت ستصير قناةَ قراءةٍ تتخطّى RLS.
      final m = File('supabase/migrations/0097_search_patients_by_file_code.sql')
          .readAsStringSync();
      expect(m, isNot(contains('security definer')));
      expect(m, contains('auth.uid()'),
          reason: 'بلا فلترِ المستخدمِ تُقرأ ملفّاتُ حساباتٍ أخرى');
      expect(m, contains('revoke all'), reason: 'منحٌ أوسعُ من اللازم');
    });
  });
}
