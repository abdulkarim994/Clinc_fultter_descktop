/// اختبارات م378 — تكرارُ رفع الصور: التزامنُ وضياعُ الاستجابة.
///
///  ## بلاغُ المالك حرفياً
///
///  «تكرارُ رفع الصور — صارت وقت خرجت وهو عم يرفعهم من الهاتف، خرجت فوراً +
///  كان النت ضعيف، لقيتهم معلقين... رجعت ضغطت إعادة محاولة رفع».
///
///  ## الجذرُ المقيس — سطران متقابلان
///
///   ١) `dental-xray-worker.js` كان يسكّ المفتاحَ بـ`Date.now()` في **كلِّ**
///      طلبِ رفع ⇒ رفعتان لنفس البايتات **كائنان مختلفان قطعاً**، ولا
///      تصادمَ ممكن يمنع التكرار.
///   ٢) `xray_pipeline` كان يكتب «الحجز» **بعد** `await remote.upload` —
///      والتعليقُ يسمّيه «الحجز الفوري» وهو ليس فوريّاً. فمدّةُ الرفع كلُّها
///      (حتى 363 ثانية: مهلةُ 120 × ثلاثِ محاولات) نافذةٌ لا يوجد فيها في
///      القاعدة **أيُّ أثرٍ لأنّ محاولةً بدأت**.
///
///  ولم يكن المالكُ محتاجاً أن يضغط «إعادة المحاولة» لينتج التكرار: ثلاثةُ
///  مُنادين يعملون على الصفِّ نفسِه واثنان يتجاوزان حارسَ الطابور، ومؤقّتُ
///  الثلاثين ثانيةَ يفيق **إحدى عشرةَ مرّةً** خلال رحلةٍ واحدة.
///
///  ## ما تحرسه هذه الملفّة
///   أ) **التزامن**: رحلتان متزامنتان على صفٍّ واحدٍ ⇒ رفعةٌ واحدةٌ وصفٌّ واحد.
///   ب) **ضياعُ الاستجابة**: رحلةٌ خزّنت ثمّ رمت ⇒ التالية **تتبنّى** ولا ترفع.
///   ج) **حتميّةُ مفتاح العامل**: لا `Date.now()` في مسار الرفع.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/data/cloud/r2_client.dart'
    show R2HeadResult, XrayRemote;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_pipeline.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:image/image.dart' as img;

/// طرفٌ بعيدٌ مزيّفٌ يمثّل **الخادمَ القديم**: مفتاحٌ جديدٌ لكلِّ طلب.
/// (فلو بقي الحارسُ ناقصاً ظهر التكرارُ في العدّ حتماً.)
class _FakeRemote implements XrayRemote {
  _FakeRemote({this.hold, this.throwAfterStore = false});

  /// يُعلَّق الرفعُ عليه لمحاكاة رحلةٍ طويلةٍ (شبكةٌ ضعيفة).
  final Future<void>? hold;

  /// يخزّن الكائنَ ثمّ يرمي — **استجابةٌ ضائعةٌ والبايتاتُ وصلت**.
  final bool throwAfterStore;

  int uploads = 0;
  Uint8List? lastUploadedBytes;
  int n = 0;

  /// «سطلُ» التخزين: مفتاحٌ ← اسمُ الملفِّ الحتميّ.
  final Map<String, String> bucket = {};

  @override
  Future<String> upload(Uint8List bytes, String key,
      {String patientName = '',
      String fileName = '',
      String contentType = 'image/jpeg'}) async {
    uploads++;
    lastUploadedBytes = Uint8List.fromList(bytes);
    if (hold != null) await hold;
    final k = 'srv/${++n}_$fileName'; // مفتاحٌ جديدٌ كلَّ مرّة (السلوكُ القديم)
    bucket[k] = fileName;
    if (throwAfterStore) throw Exception('response lost');
    return k;
  }

  @override
  Future<R2HeadResult> headObject(String key) async =>
      const R2HeadResult(ok: true);

  @override
  Future<Uint8List?> fetchBytes(String key, {bool thumb = false}) async => null;

  @override
  Future<void> delete(String key) async {}
}

void main() {
  late LocalDb db;
  late Repositories repos;
  late XrayStore store;
  late Directory tmp;

  setUp(() {
    db = LocalDb.open(':memory:');
    repos = Repositories(db);
    tmp = Directory.systemTemp.createTempSync('m378_');
    store = XrayStore(repos: repos, baseDir: tmp.path, uid: 'u1');
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  /// يزرع صفَّ أشعّةٍ معلَّقاً ببايتاتٍ محليّة، ويعيد معرّفَه.
  String seedPending() {
    const id = 'xray/u1/pat/1700000000000_a.jpg';
    final bytes = Uint8List.fromList(List<int>.filled(64, 7));
    store.writeFileBytes(id, bytes);
    repos.xrays.upsertLocal({
      'id': id,
      'patient_name': 'مريض',
      'file_key': id,
      'upload_status': 'pending',
    });
    return id;
  }

  int uploadedRows() => (repos.xrays.getAll() as List)
      .where((r) => '${(r as Map)['upload_status']}' == 'uploaded')
      .length;

  test('new sync and async ingestion persist the full-file checksum', () async {
    final image = Uint8List.fromList(img.encodePng(img.Image(width: 4, height: 4)));
    final direct = store.ingest('Synthetic', 'direct.png', image);
    final background = await store.ingestAsync('Synthetic', 'async.png', image);
    for (final result in [direct, background]) {
      final stored = store.fileBytes(result.key)!;
      final row = repos.xrays.getById(result.key)!;
      expect(row['upload_status'], 'pending');
      expect(row['bytes'], stored.length);
      expect(row['checksum'], sha256.convert(stored).toString());
    }
  });

  test('restart: preview-only or damaged full X-ray stays pending; exact full file uploads once',
      () async {
    // Use an actual file-backed database and reconstruct both storage and
    // the pipeline, rather than retaining their in-memory state on restart.
    store.close();
    db.close();
    final dbPath = '${tmp.path}/restart.db';
    db = LocalDb.open(dbPath);
    repos = Repositories(db);
    store = XrayStore(repos: repos, baseDir: tmp.path, uid: 'u1');
    const id = 'xray/u1/pat/preview-restart.jpg';
    final full = Uint8List.fromList(List<int>.filled(64, 7));
    final preview = Uint8List.fromList(List<int>.filled(8, 1));
    final expectedChecksum = sha256.convert(full).toString();
    repos.xrays.addXray('Synthetic', id,
        bytes: full.length, checksum: expectedChecksum);
    store.writeFileBytes(id, full);
    store.writeThumbBytes(id, preview);
    store.deleteFile(id); // simulate missing original; the preview survived
    store.close();
    db.close();
    db = LocalDb.open(dbPath);
    repos = Repositories(db);
    store = XrayStore(repos: repos, baseDir: tmp.path, uid: 'u1');

    final remote = _FakeRemote();
    final pipe = XrayPipeline(db: db, repos: repos, store: store,
        remote: remote, verifyChecksum: false);
    Future<void> stillPending() async {
      final result = await pipe.drainUploads();
      expect(result, (uploaded: 0, kept: 1));
      expect(remote.uploads, 0);
      final row = repos.xrays.getById(id)!;
      expect(row['upload_status'], 'pending');
      expect(row['checksum'], expectedChecksum);
      expect(row['bytes'], full.length);
      expect(store.thumbnailBytes(id), orderedEquals(preview));
      expect(isXrayDeleted(db, id), isFalse);
    }
    await stillPending();
    store.writeFileBytes(id, Uint8List.fromList([1, 2, 3]));
    await stillPending(); // known length mismatch
    store.writeFileBytes(id, Uint8List.fromList(List<int>.filled(64, 9)));
    await stillPending(); // same length, different SHA-256

    store.writeFileBytes(id, full);
    expect(await pipe.drainUploads(), (uploaded: 1, kept: 0));
    expect(remote.uploads, 1);
    expect(remote.lastUploadedBytes, orderedEquals(full));
    expect(uploadedRows(), 1);
    expect(await pipe.drainUploads(), (uploaded: 0, kept: 0));
    expect(remote.uploads, 1);
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م378/أ — 🔴 التزامن: رحلتان على صفٍّ واحدٍ ⇒ رفعةٌ واحدة', () {
    test('🔴 نداءان بلا await ⇒ `uploads == 1` وصفٌّ واحد', () async {
      // 🔴 هذه هي الفجوةُ حرفياً: لا اختبارَ قائمٌ يُنشئ رفعتَين متزامنتَين.
      //   والحارسُ القديم يسكن الطابورَ، ومسارا الإدخالِ وزرِّ الإعادة
      //   يتجاوزانه ⇒ رفعتان فعليّتان.
      final gate = Completer<void>();
      final remote = _FakeRemote(hold: gate.future);
      final pipe = XrayPipeline(
        db: db,
        repos: repos,
        store: store,
        remote: remote,
        verifyChecksum: false,
      );
      final id = seedPending();
      final row = repos.xrays.getById(id)!;

      // رحلتان تبدآن **قبل** أن تنتهي الأولى — بلا `await` بينهما.
      final f1 = pipe.reconcileOne(row);
      final f2 = pipe.reconcileOne(row);
      gate.complete();
      await Future.wait([f1, f2]);

      expect(remote.uploads, 1,
          reason: '🔴 رفعتان لنفس الصفِّ = بلاطتان في المعرض، وهو البلاغ');
      expect(uploadedRows(), 1, reason: 'وصفٌّ واحدٌ لا صفّان');
    });

    test('رحلةٌ واحدةٌ تعمل كما كانت (شاهدُ قبول)', () async {
      final remote = _FakeRemote();
      final pipe = XrayPipeline(
        db: db,
        repos: repos,
        store: store,
        remote: remote,
        verifyChecksum: false,
      );
      final id = seedPending();
      final done = await pipe.reconcileOne(repos.xrays.getById(id)!);
      expect(done, isTrue);
      expect(remote.uploads, 1, reason: 'لا نمنع الرفعَ — نمنع تكرارَه');
      expect(uploadedRows(), 1);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م378/ب — 🔴 ضياعُ الاستجابة: المحاولةُ الثانيةُ تتبنّى ولا ترفع', () {
    test('🔴 خزّنت ثمّ رمت ⇒ الثانيةُ **لا ترفع** وتتبنّى الكائن', () async {
      // سيناريو المالك بعينه: البايتاتُ وصلت الخادمَ، والعمليةُ قُتلت (أو
      // انقطعت الشبكةُ) قبل أن يُسجَّل النجاحُ محلياً.
      final lost = _FakeRemote(throwAfterStore: true);
      final id = seedPending();
      final pipe1 = XrayPipeline(
        db: db,
        repos: repos,
        store: store,
        remote: lost,
        verifyChecksum: false,
      );
      await expectLater(
          pipe1.reconcileOne(repos.xrays.getById(id)!), throwsException);
      expect(lost.uploads, 1);
      expect(lost.bucket, hasLength(1),
          reason: 'الكائنُ **موجودٌ** على الخادم رغم فشل الاستجابة');

      // المحاولةُ الثانية: أنبوبٌ جديد (كأنّ التطبيقَ أُعيد تشغيلُه)،
      // والبحثُ متاحٌ فيبحث عن الكائن السابق.
      final again = _FakeRemote();
      final pipe2 = XrayPipeline(
        db: db,
        repos: repos,
        store: store,
        remote: again,
        verifyChecksum: false,
        findUploaded: (patient, fileName) async {
          for (final e in lost.bucket.entries) {
            if (e.value == fileName) return e.key;
          }
          return null;
        },
      );
      final done = await pipe2.reconcileOne(repos.xrays.getById(id)!);
      expect(done, isTrue);
      expect(again.uploads, 0,
          reason: '🔴 جوهرُ م378: تُتبنّى الرحلةُ السابقةُ ولا يُنشأ كائنٌ ثانٍ');
      expect(uploadedRows(), 1);
    });

    test('لا كائنَ سابقاً ⇒ يرفع طبيعياً (لا نُعلّق صورةً بلا داعٍ)', () async {
      final remote = _FakeRemote();
      final id = seedPending();
      final pipe = XrayPipeline(
        db: db,
        repos: repos,
        store: store,
        remote: remote,
        verifyChecksum: false,
        findUploaded: (p, f) async => null, // القائمةُ فارغة
      );
      await pipe.reconcileOne(repos.xrays.getById(id)!);
      expect(remote.uploads, 1,
          reason: 'التبنّي **يفشل مفتوحاً**: لا نمنع رفعاً بسبب عطلِ بحث');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م378/ج — حارسُ مصدرٍ: الحتميّةُ والنيّةُ والقفل في مواضعها', () {
    String live(String path) => File(path)
        .readAsLinesSync()
        .where((l) {
          final t = l.trimLeft();
          return !t.startsWith('//') && !t.startsWith('///') && !t.startsWith('*');
        })
        .join('\n');

    test('🔴 العاملُ لا يسكّ المفتاحَ بـ`Date.now()` في مسار الرفع', () {
      final src = live('supabase/worker/dental-xray-worker.js')
          .replaceAll('\r\n', '\n');
      // م10-هـ + التخزين المفرَّق: relKey من `${patientName}/${fileName}` وkey من `${tenantId}/(thumb|full)/${relKey}`.
      final relLineIdx = src.indexOf(r'relKey = `${patientName}/${fileName}`');
      expect(relLineIdx, isNot(-1), reason: 'سطرُ اشتقاق relKey الحتمي');
      final relLine = src.substring(relLineIdx, src.indexOf('\n', relLineIdx));
      expect(relLine.contains('Date.now()'), isFalse);
      expect(relLine, contains(r'${fileName}'),
          reason: 'والتفرّدُ يبقى: `fileName` يحمل طابعَ العميل الثابت');

      var i = src.indexOf('const key = isThumbVariant');
      if (i == -1) i = src.indexOf(r'const key = `${tenantId}');
      if (i == -1) i = src.indexOf(r'const key = `${userId}');
      expect(i, isNot(-1), reason: 'سطرُ سكِّ المفتاح');
      final stmtEnd = src.indexOf(';', i);
      final stmt = src.substring(i, stmtEnd > i ? stmtEnd : src.indexOf('\n', i));
      expect(stmt.contains('Date.now()'), isFalse,
          reason: '🔴 بطابعٍ زمنيٍّ لكلِّ طلبٍ يستحيل منعُ التكرار بنيويّاً: '
              'رفعتان لنفس البايتات كائنان مختلفان دائماً.');
      expect(
          stmt.contains(r'${relKey}') || stmt.contains(r'${fileName}'), isTrue);
    });

    test('🔴 النيّةُ تُكتب **قبل** `await remote.upload` لا بعده', () {
      final src = live('lib/features/xrays/xray_pipeline.dart');
      final iIntent = src.indexOf(r"setMetaValue(db, '$_intentPrefix$id', '$");
      final iUpload = src.indexOf('await remote.upload(');
      expect(iIntent, isNot(-1), reason: 'سجلُّ النيّة');
      expect(iUpload, isNot(-1));
      expect(iIntent, lessThan(iUpload),
          reason: '🔴 الترتيبُ **هو** الإصلاح: علامةٌ بعد `await` لا تحرس '
              'شيئاً في النافذة التي تسبقها (حتى 363 ثانية).');
    });

    test('🔴 وقفلُ التزامن في الأنبوب لا في الطابور', () {
      final src = live('lib/features/xrays/xray_pipeline.dart');
      expect(src, contains('_inFlight.add(id)'),
          reason: '🔴 حارسُ الطابور لا يرى مساري الإدخال وزرِّ الإعادة');
      expect(src, contains('_inFlight.remove(id)'),
          reason: 'وبلا `finally` يبقى الصفُّ مقفولاً إلى الأبد بعد أيِّ خطأ');
    });
  });
}
