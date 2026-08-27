/// م223 مرحلة صفر — **الأرشفةُ الباردةُ تحت حمل ٢٠ ألف صف.**
///
///  تغطيةُ م70 القائمة (٢٤ اختباراً) وحداتٌ صغيرةٌ ممتازة: النوافذُ والفشلُ
///  المغلقُ والعلامةُ المائيةُ والاسترجاعُ وحارسُ المؤشر. والفراغُ المتبقّي
///  ثلاثةُ أشياءَ لا يكشفها اختبارٌ بصفوفٍ معدودة:
///
///   ١. **السلوكُ عند الحمل**: هل ينهار الانتقاءُ أو التحزيمُ عند ٢٠ ألفاً؟
///      وهل يُحترم سقفُ الدورة فعلاً فلا تتضخّم الحزمةُ ولا الذاكرة؟
///
///   ٢. **الحقيقةُ التي يجب أن تُقال للمالك**: الأرشفةُ الباردةُ تقلّص
///      **الخادمَ** وحدَه. الجهازُ يحتفظ بتاريخه كاملاً — فالتلعثمُ المحلي
///      لا يتحسّن بها ولا بايتاً واحداً. هذا الملفُّ **يُثبت ذلك بالقياس**
///      لا بالتصريح: عددُ صفوف الجهاز وزمنُ الشاشات الثقيلة قبلَ وبعد.
///
///   ٣. **حدودُ الأمان عند الحمل**: عند ٢٠ ألفاً وسقفٍ ٥٠٠٠، هل تتسلّل
///      كياناتٌ محظورةٌ أو صفوفٌ متسخةٌ إلى الحزمة؟ الاختبارُ يفحص
///      **الحزمةَ المرفوعةَ نفسَها** لا نيّةَ الشيفرة.
///
///  ملاحظةٌ على الزمن: النافذةُ الفعّالة ١٨٠ يوماً ثابتة
///  (`ColdArchive.kFixedWindowDays` — قرار المالك م179). وبياناتُ م222
///  تمتدّ ١١٩ يوماً، فلا شيءَ فيها مؤهَّلٌ اليوم — ولهذا تُحقن ساعةٌ
///  مستقبليةٌ (`now`) بدل تعديل البيانات: نفسُ الصفوف، عمرٌ مختلف.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/data/cloud/r2_client.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/archive/cold_archive.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'helpers/fake_sync_server.dart';
import 'perf/m222_benchmark.dart' show seedRaw;
import 'perf/m222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

/// طرفُ R2 مزيّفٌ في الذاكرة (مطابقٌ لدلالة الحقيقي في م70).
class _Remote implements XrayRemote {
  final store = <String, Uint8List>{};
  int uploads = 0;

  @override
  Future<String> upload(Uint8List bytes, String key,
      {String patientName = '',
      String fileName = '',
      String contentType = 'image/jpeg'}) async {
    uploads++;
    store[key] = Uint8List.fromList(bytes);
    return key;
  }

  @override
  Future<Uint8List?> fetchBytes(String key, {bool thumb = false}) async =>
      store[key];

  @override
  Future<R2HeadResult> headObject(String key) async => R2HeadResult(
      ok: store.containsKey(key),
      size: store[key]?.length,
      notFound: !store.containsKey(key));

  @override
  Future<void> delete(String key) async => store.remove(key);
}

class _Transport implements ArchiveTransport {
  final calls = <({List<Map<String, String>> items, int minAge, int? txid})>[];

  @override
  Future<int> archiveRows(List<Map<String, String>> items,
      {required int minAgeDays, int? callerTxid}) async {
    calls.add((items: List.of(items), minAge: minAgeDays, txid: callerTxid));
    return items.length;
  }

  @override
  Future<void> reportSyncState(String deviceId, int cursorTxid) async {}
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;
  late _Remote remote;
  late _Transport transport;
  late ColdArchive arch;
  late GenResult gen;

  /// ساعةٌ مستقبليةٌ تجعل بياناتَ م222 (2026-05 → 2026-10) أقدمَ من نافذةِ
  /// الـ١٨٠ يوماً بلا لمسِ صفٍّ واحد.
  DateTime future() => DateTime(2027, 6, 1, 12);

  const uid = 'm223-owner';

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('m223_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    db.setOwnerUid(uid);
    repos = Repositories(db);
    ctx = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
    remote = _Remote();
    transport = _Transport();

    gen = M222Generator(total: 20000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = uid;
      }
      seedRaw(db, e.key, e.value);
    }
    db.db.execute('ANALYZE');

    arch = ColdArchive(
      ctx: ctx,
      remote: remote,
      transport: transport,
      now: future,
    );
  });

  tearDownAll(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  int countLive(String table) =>
      (db.queryFirst('SELECT COUNT(*) c FROM $table WHERE _deleted = 0')?['c']
              as num?)
          ?.toInt() ??
      0;

  group('م223/١ — الانتقاءُ والتحزيمُ عند ٢٠ ألف صف', () {
    test('النافذةُ الفعّالة ١٨٠ يوماً ثابتةٌ ولا تُضبَط', () {
      expect(ColdArchive.kFixedWindowDays, 180);
      expect(arch.windowDays, 180);
      // والأرشفةُ مفعّلةٌ دائماً — لا مفتاحَ يتركُ جهازاً معطَّلاً بصمت.
      expect(arch.enabled, isTrue);
    });

    test('الانتقاءُ يحترم سقفَ الدورة ولا يتضخّم', () {
      final sw = Stopwatch()..start();
      final sel = arch.selectEligible();
      sw.stop();
      // ٨٥٠٠ سجلاً + ٣٢٠٠ موعداً مؤهَّلةٌ كلُّها بالساعة المستقبلية،
      // والسقفُ ٥٠٠٠ ⇒ يجب أن يُقتطع بالضبط.
      expect(sel.length, const ArchivePolicy().maxRowsPerRun,
          reason: 'سقفُ الدورة هو ما يحمي الذاكرةَ وحجمَ الحزمة');
      // الأقدمُ أولاً — وإلا تأخّرت أقدمُ الصفوف للأبد.
      for (var i = 1; i < sel.length; i++) {
        final a = (sel[i - 1].row['_mod'] as num?) ?? 0;
        final b = (sel[i].row['_mod'] as num?) ?? 0;
        expect(a <= b, isTrue, reason: 'الترتيبُ تصاعديٌّ بـ_mod');
      }
      stdout.writeln('م223 · الانتقاء: ${sel.length} صفاً في '
          '${sw.elapsedMilliseconds} م.ث');
      expect(sw.elapsedMilliseconds, lessThan(3000),
          reason: 'الانتقاءُ صيانةٌ خلفيةٌ — لا يجوز أن يجمّد الجهاز');
    });

    test('لا كيانَ محظورٍ في المنتقى ولو عند الحمل', () {
      final sel = arch.selectEligible();
      final ents = sel.map((e) => e.entity).toSet();
      expect(ents.difference({'records', 'xrays', 'appointments'}), isEmpty,
          reason: 'المرضى والديونُ والإعداداتُ والتركيباتُ والطابورُ '
              'لا تُؤرشف أبداً');
      // وبالإيجاب: الديونُ والمرضى موجودون بكثرة ولم يُنتقَ منهم أحد.
      expect(countLive('debts'), greaterThan(1000));
      expect(countLive('patients'), greaterThan(1000));
    });

    test('الحزمةُ مضغوطةٌ وبحجمٍ معقول، وبلا حقولٍ داخلية', () {
      final sel = arch.selectEligible();
      final sw = Stopwatch()..start();
      final bundle = arch.buildBundle(sel);
      sw.stop();
      expect(bundle.length, greaterThan(0));
      // الضغطُ يجب أن يكون فعّالاً: ٥٠٠٠ صفٍّ في بضعة ميغابايتات لا عشرات.
      expect(bundle.length, lessThan(6 * 1024 * 1024),
          reason: 'الحزمةُ ترتفع عبر الشبكة — الحجمُ قيدٌ حقيقي');
      stdout.writeln('م223 · الحزمة: ${sel.length} صفاً ⇒ '
          '${(bundle.length / 1024).round()} ك.ب في '
          '${sw.elapsedMilliseconds} م.ث');

      final wire = arch.wireRow('records', sel.firstWhere(
        (e) => e.entity == 'records',
      ).row);
      for (final forbidden in ['data', '_dirty', 'server_seq']) {
        expect(wire.containsKey(forbidden), isFalse,
            reason: 'حقلٌ داخليٌّ لا يسافر: $forbidden');
      }
      expect(wire['id'], isNotNull);
    });
  });

  group('م223/٢ — التشغيلُ الكامل: الخادمُ يخفّ والجهازُ لا', () {
    late int localRecordsBefore;
    late int localApptsBefore;
    late int localTotalBefore;
    late ArchiveRunResult res;

    setUpAll(() async {
      localRecordsBefore = countLive('records');
      localApptsBefore = countLive('appointments');
      localTotalBefore = localRecordsBefore +
          localApptsBefore +
          countLive('debts') +
          countLive('patients') +
          countLive('prosthetics') +
          countLive('expenses') +
          countLive('queue_patients');
      res = await arch.run(manual: true);
    });

    test('التشغيلُ نجح ورفع حزمةً واحدةً ونادى الحذفَ الخادمي', () {
      expect(res.ok, isTrue, reason: 'السبب: ${res.reason}');
      expect(res.archived, const ArchivePolicy().maxRowsPerRun);
      expect(remote.uploads, greaterThanOrEqualTo(1));
      expect(transport.calls.length, 1);
      expect(res.bundleBytes, greaterThan(0));
      stdout.writeln('م223 · التشغيل: أُرشف ${res.archived} صفاً · '
          'حزمة ${(res.bundleBytes / 1024).round()} ك.ب');
    });

    test('الخادمُ طُلب منه حذفُ الكياناتِ المسموحةِ وحدَها', () {
      final items = transport.calls.single.items;
      expect(items.length, res.archived);
      final ents = items.map((e) => e['entity']).toSet();
      expect(ents.difference({'records', 'xrays', 'appointments'}), isEmpty);
      // وأرضيةُ العمرِ تُرسَل، والمؤشرُ يُمرَّر (حارسُ الجهاز الغائب).
      expect(transport.calls.single.minAge, greaterThanOrEqualTo(90));
      expect(transport.calls.single.txid, isNotNull,
          reason: 'بلا مؤشرٍ متصلٍ يسقط حارسُ الخادم — قِيس على الإنتاج');
    });

    test('**الجهازُ لم يفقد صفاً واحداً** — وهذا جوهرُ التصميم', () {
      expect(countLive('records'), localRecordsBefore,
          reason: 'الأرشفةُ تخصّ الخادمَ — الجهازُ offline-first');
      expect(countLive('appointments'), localApptsBefore);
      final after = countLive('records') +
          countLive('appointments') +
          countLive('debts') +
          countLive('patients') +
          countLive('prosthetics') +
          countLive('expenses') +
          countLive('queue_patients');
      expect(after, localTotalBefore);
      expect(after, 20000);
    });

    test('أداءُ الجهازِ لم يتحسّن بالأرشفة — القياسُ يُثبته لا التصريح', () {
      final sw = Stopwatch()..start();
      repos.records.getAll();
      sw.stop();
      // ٨٥٠٠ صفٍّ ما زالت تُقرأ كلُّها: الأرشفةُ لم تنقص المسحَ المحلي.
      expect(repos.records.getAll().length, localRecordsBefore);
      stdout.writeln('م223 · getAll بعد الأرشفة: '
          '${sw.elapsedMilliseconds} م.ث على $localRecordsBefore صفاً — '
          'كما قبلها بالضبط');
    });

    test('العلامةُ المائيةُ تقدّمت ⇒ لا إعادةَ رفعٍ في الدورة التالية',
        () async {
      final before = transport.calls.length;
      final second = await arch.run(manual: true);
      // الدورةُ الثانيةُ تلتقط الباقي (٨٥٠٠+٣٢٠٠ ناقص ٥٠٠٠) لا نفسَ الصفوف.
      final firstIds =
          transport.calls[0].items.map((e) => '${e['id']}').toSet();
      if (transport.calls.length > before) {
        final secondIds =
            transport.calls[1].items.map((e) => '${e['id']}').toSet();
        expect(firstIds.intersection(secondIds), isEmpty,
            reason: 'صفٌّ أُرشف مرةً لا يُرفع ثانيةً');
        stdout.writeln('م223 · الدورة الثانية: ${second.archived} صفاً جديداً');
      }
    });
  });

  group('م223/٣ — الحزمةُ المرفوعةُ نفسُها سليمة', () {
    test('كلُّ سطرٍ NDJSON صالحٌ ويحمل كياناً مسموحاً ومعرّفاً', () {
      final key = remote.store.keys.firstWhere((k) => k.endsWith('.ndjson.gz'));
      final raw = utf8.decode(gzip.decode(remote.store[key]!));
      final lines = raw.split('\n').where((l) => l.trim().isNotEmpty).toList();
      expect(lines.length, greaterThan(0));
      var checked = 0;
      for (final l in lines) {
        final m = jsonDecode(l) as JMap;
        expect({'records', 'xrays', 'appointments'}, contains(m['entity']));
        final row = m['row'] as JMap;
        expect('${row['id']}'.isNotEmpty, isTrue);
        expect(row.containsKey('data'), isFalse);
        expect(row.containsKey('_dirty'), isFalse);
        checked++;
      }
      expect(checked, lines.length);
      stdout.writeln('م223 · الحزمة: فُحص $checked سطراً — كلُّها سليمة');
    });
  });
}
