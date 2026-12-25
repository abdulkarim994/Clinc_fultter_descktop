/// م355 — 🔴 **معرضُ الأشعة من جدول `xrays` لا من الإعدادات (المرحلتان أ وب)**
///
/// موافقةُ المالك (2026-09-04): «نفّذ المراحل أ وب الآن، وج بعد تحقّق الشرط».
///
/// ## القياسُ قبل التغيير (2296)
/// * الاسمُ يعيش في `config.xrayMeta` وحدَها — 0 من 514 صفِّ أشعةٍ على الخادم
///   فيه `name` ⇒ لا قارئَ يستطيع الاستغناءَ عن الإعدادات.
/// * فجوةٌ بين المصدرَين: 3 حساباتٍ فيها صورٌ في الإعدادات بلا صفّ (≤ 26).
/// * قسمُ الأشعة وحذفُ المريض وعدُّ الصور يقرؤون من الإعدادات.
///
/// ## ما يحرسه هذا الملف
/// §أ الجدولُ يكتمل: الاسمُ في الصف عند الالتقاط وإعادة التسمية وإعادة تخطيط
///    المفتاح بعد الرفع · الردمُ المحليُّ ينشئ الغائبَ ويسمّي الناقصَ ولا يبعث
///    محذوفاً وتكرارُه آمن · فهرسُ `file_key`.
/// §ب القرّاءُ على الجدول خلف مفتاح: **تكافؤُ المصدرَين** على عيّنةٍ تجمع
///    الهويةَ والإرثَ والعيادةَ الأخرى والسميَّ والمحذوفَ · بياناتُ الصورة من
///    الصف أوّلاً · حذفُ المريض يعطف على صفوفٍ غابت عن الإعدادات · المستكشفُ
///    يقرأ الاسمَ من الصف · حرّاسُ مصدر.
library;

import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart'
    show R2HeadResult, XrayRemote;
import 'package:dental_clinic_flutter/data/repositories/patients_repository.dart'
    show patientKeyFor;
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart' show syncFlags;
import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show setMetaValue;
import 'package:dental_clinic_flutter/data/db/local_db.dart' show LocalDb, Row;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart' show Repositories;
import 'package:dental_clinic_flutter/features/patients/profile_actions.dart'
    show deletePatientData;
import 'package:dental_clinic_flutter/features/xrays/xray_gallery_keys.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_pipeline.dart'
    show XrayPipeline, isXrayDeleted, markXrayDeleted, pendingDeletes;
import 'package:dental_clinic_flutter/features/xrays/xray_rows_backfill.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_tree_source.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'staff_test_session.dart' show staffAdminSession;
import 'perf/m222_counting_db.dart' show CountingDb;

class _GuardCountingDb extends CountingDb {
  _GuardCountingDb(LocalDb inner) : super(inner);
  int guardReads = 0;

  @override
  Row? queryFirst(String sql, [List<Object?> params = const []]) {
    if (params.length == 1 && const {
      'dental_deleted_xray_keys', 'dental_superseded_xray_keys',
    }.contains(params.single)) {
      guardReads++;
      expect(isInTransaction, isTrue,
          reason: 'read both deletion guards inside the same write transaction');
    }
    return super.queryFirst(sql, params);
  }
}

Uint8List _png() => Uint8List.fromList(
  img.encodePng(img.Image(width: 8, height: 8)..clear(img.ColorRgb8(90, 60, 30))),
);

String _live(String path) => File(path)
    .readAsLinesSync()
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

/// R2 مزوّر: الرفعُ يسكّ مفتاحاً جديداً (`srv/…`) كما يفعل العامل.
class _Remote implements XrayRemote {
  final store = <String, Uint8List>{};
  @override
  Future<String> upload(Uint8List bytes, String key,
      {String patientName = '', String fileName = '', String contentType = 'image/jpeg'}) async {
    final k = 'srv/$key';
    store[k] = bytes;
    return k;
  }

  @override
  Future<R2HeadResult> headObject(String key) async =>
      R2HeadResult(ok: store.containsKey(key), size: store[key]?.length);

  @override
  Future<Uint8List?> fetchBytes(String key, {bool thumb = false}) async => store[key];

  @override
  Future<void> delete(String key) async => store.remove(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m355_');
    // الوضعُ الإنتاجي: مفاتيحُ الهوية بالهاتف + عزلُ العيادة (قرارا المالك).
    syncFlags.phoneIdentity = true;
    syncFlags.clinicXrayIsolation = true;
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  List<Override> ov() => [
    staffAdminSession(),
    dbDirProvider.overrideWithValue(tmp.path),
  ];

  Future<ProviderContainer> boot() async {
    final c = ProviderContainer(overrides: ov());
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    return c;
  }

  group('م355/أ — الجدولُ يكتمل', () {
    test('🔴 addXray يكتب الاسمَ في الصف، وsetName يعدّله بختم _dirty ويحفظ بقيةَ الكتلة', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      final db = c.read(localDbProvider);
      repos.xrays.addXray('سالم', 'k1', clinic: 'ع1', phone: '0911', bytes: 10, name: 'IMG_1');
      expect(repos.xrays.getById('k1')!['name'], 'IMG_1', reason: '🔴 كان الاسمُ في الإعدادات وحدَها');
      db.execute('UPDATE xrays SET _dirty = 0 WHERE id = ?', ['k1']);
      repos.xrays.setName('k1', ' بانوراما ');
      final r = db.queryFirst('SELECT _dirty FROM xrays WHERE id = ?', ['k1']);
      expect(r!['_dirty'], 1, reason: 'إعادةُ التسمية تتزامن');
      final row = repos.xrays.getById('k1')!;
      expect(row['name'], 'بانوراما');
      expect(row['bytes'], 10, reason: 'الكتلةُ تُدمج لا تُستبدل');
      expect(xrayDisplayName('IMG_9.jpg'), 'IMG_9');
      expect(xrayDisplayName('بلا لاحقة'), 'بلا لاحقة');
    });

    test('🔴 الالتقاطُ (ingestAsync) يكتب اسمَ الملف بلا لاحقةٍ في الصف', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final store = c.read(xrayStoreProvider);
      final r = await store.ingestAsync('سالم', 'IMG_9.jpg', _png(), clinic: 'ع1', phone: '0911');
      expect(c.read(reposProvider).xrays.getById(r.key)!['name'], 'IMG_9');
    });

    test('applyXrayRename يصل الصفَّ — ولا يكتب الإعداداتَ بعد م355/ج', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      repos.xrays.addXray('سالم', 'k1', clinic: 'ع1', phone: '0911', name: 'IMG_1');
      var cfg = addXrayKeyToConfig({}, 'سالم', 'k1', 'IMG_1.jpg', clinic: 'ع1', phone: '0911');
      cfg = applyXrayRename(repos.xrays, cfg, 'k1', 'ذروية');
      expect(xrayMetaFor(cfg, 'k1')['name'], 'IMG_1', reason: 'الإعداداتُ لا تُمسّ (ج)');
      expect(repos.xrays.getById('k1')!['name'], 'ذروية');
    });

    test('🔴 الرفعُ يعيد تخطيطَ المفتاح وينقل الاسمَ إلى الصف الجديد', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      final store = c.read(xrayStoreProvider);
      final r = await store.ingestAsync('سالم', 'IMG_2.jpg', _png(), clinic: 'ع1', phone: '0911');
      expect(repos.xrays.getById(r.key)!['upload_status'], 'pending');
      final p = XrayPipeline(
        db: c.read(localDbProvider),
        repos: repos,
        store: store,
        remote: _Remote(),
        verifyChecksum: false,
        remapConfigKey: (_, _, _) {},
      );
      await p.drainUploads();
      expect(repos.xrays.getById(r.key), isNull, reason: 'الصفُّ المؤقتُ استُبدل');
      final nk = repos.xrays.getById('srv/${r.key}');
      expect(nk, isNotNull);
      expect(nk!['upload_status'], 'uploaded');
      expect(nk['name'], 'IMG_2', reason: '🔴 كان الاسمُ يضيع من الصف الجديد');
    });

    test('🔴 الردمُ: ينشئ الغائبَ ويسمّي الناقصَ ولا يبعث محذوفاً — وتكرارُه آمن', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      final db = c.read(localDbProvider);
      const kA = 'xray/u/سالم/1_a.jpg'; // صفٌّ بلا اسم
      const kB = 'xray/u/سالم/2_b.jpg'; // لا صفَّ
      const kC = 'xray/u/سالم/3_c.jpg'; // في حارس المحذوف
      const kD = 'xray/u/هند/4_d.jpg'; // صفٌّ بشاهدة
      const kE = 'xray/u/سالم/5_e.jpg';
      repos.xrays.addXray('سالم', kA, clinic: 'ع1', phone: '0911', bytes: 5);
      repos.xrays.addXray('هند', kD, clinic: 'ع1');
      repos.xrays.delete(kD);
      markXrayDeleted(db, kC);
      final px = <String, Object?>{'سالم|0911': [kA, kB, kC], 'هند': [kD]};
      final cfg = <String, Object?>{
        'patientXrays': px,
        'xrayMeta': {
          kA: {'name': 'أ', 'createdAt': 1_700_000_000_000, 'clinic': 'ع1'},
          kB: {'name': 'ب', 'createdAt': 1_700_000_100_000, 'clinic': 'ع2'},
          kC: {'name': 'ج', 'createdAt': 1_700_000_200_000, 'clinic': 'ع1'},
          kD: {'name': 'د', 'createdAt': 1_700_000_300_000, 'clinic': 'ع1'},
        },
      };
      final r1 = backfillXrayRows(db: db, repos: repos, cfg: cfg);
      expect((r1.created, r1.named, r1.skipped), (1, 1, 2));
      final b = repos.xrays.getById(kB)!;
      expect(b['name'], 'ب');
      expect(b['patient_name'], 'سالم');
      expect(b['patient_id'], patientKeyFor(name: 'سالم', phone: '0911'));
      expect(b['clinic_id'], 'ع2');
      expect(b['upload_status'], 'uploaded', reason: 'صورةٌ قديمةٌ بلا صفٍّ محليٍّ ليست في طابور رفع');
      expect('${b['created_at']}', startsWith('2023-11-14'), reason: 'التاريخُ من xrayMeta.createdAt');
      expect(db.queryFirst('SELECT _dirty FROM xrays WHERE id = ?', [kB])!['_dirty'], 1, reason: 'يتزامن');
      final a = repos.xrays.getById(kA)!;
      expect(a['name'], 'أ');
      expect(a['bytes'], 5, reason: 'الحجمُ القائمُ لم يُمسّ');
      expect(repos.xrays.getById(kC), isNull, reason: '🔴 المحذوفُ لا يُبعث');
      expect(repos.xrays.getById(kD), isNull, reason: 'الشاهدةُ لا تُنقض');
      final r2 = backfillXrayRows(db: db, repos: repos, cfg: cfg);
      expect((r2.created, r2.named), (0, 0), reason: 'التكرارُ لا يكتب شيئاً');
      // (بصمةُ الدخول من صفوف الإعدادات النائمة — تحرسها m355c.)
      expect(kE, isNotEmpty);
    });

    test('legacy backfill reads bounded deletion guards once, preserves tombstones and rechecks next run',
        () async {
      final c = await boot();
      addTearDown(c.dispose);
      final inner = c.read(localDbProvider);
      final db = _GuardCountingDb(inner);
      final repos = Repositories(db);
      final keys = List.generate(1200, (i) => 'synthetic/legacy-$i.jpg');
      setMetaValue(inner, 'dental_deleted_xray_keys',
          jsonEncode(keys.take(600).toList()));
      setMetaValue(inner, 'dental_superseded_xray_keys',
          jsonEncode(keys.skip(600).toList()));
      const live = 'synthetic/retained.jpg';
      const tombstone = 'synthetic/tombstone.jpg';
      const missing = 'synthetic/new.jpg';
      repos.xrays.addXray('Synthetic', live);
      repos.xrays.addXray('Synthetic', tombstone);
      repos.xrays.delete(tombstone);
      var kicks = 0;
      var kickInsideTransaction = false;
      db.setSyncKicker(() {
        kicks++;
        kickInsideTransaction = kickInsideTransaction || db.isInTransaction;
      });
      final cfg = <String, Object?>{
        'patientXrays': {'Synthetic': [...keys, live, tombstone, missing]},
        'xrayMeta': {live: {'name': 'Retained'}, missing: {'name': 'New'}},
      };
      final first = backfillXrayRows(db: db, repos: repos, cfg: cfg);
      expect(first, (created: 1, named: 1, skipped: 1201));
      expect(db.guardReads, 2,
          reason: '1203 keys must not re-read serialized guards per image');
      expect(kicks, 1, reason: 'defer the sync kick until the transaction commits');
      expect(kickInsideTransaction, isFalse);
      expect(repos.xrays.getById(live)?['name'], 'Retained');
      expect(repos.xrays.getById(missing)?['upload_status'], 'uploaded');
      expect(repos.xrays.getById(tombstone), isNull);
      expect(repos.xrays.getById(keys.first), isNull);
      expect(repos.xrays.getById(keys.last), isNull);

      // A later transaction must see a newly superseded key, not retain the
      // previous snapshot across invocations.
      const later = 'synthetic/later.jpg';
      setMetaValue(inner, 'dental_superseded_xray_keys',
          jsonEncode([...keys.skip(600), later]));
      db.guardReads = 0;
      final second = backfillXrayRows(db: db, repos: repos, cfg: {
        'patientXrays': {'Synthetic': [later]},
      });
      expect(second, (created: 0, named: 0, skipped: 1));
      expect(db.guardReads, 2);
      expect(repos.xrays.getById(later), isNull);
    });

    test('فهرسُ file_key موجود', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final idx = c.read(localDbProvider).query("PRAGMA index_list('xrays')");
      expect(idx.map((r) => '${r['name']}'), contains('idx_xrays_file_key'));
    });
  });

  group('م355/ب — القرّاءُ على الجدول خلف مفتاح', () {
    test('مفتاحُ xrayRowsSource بصيغة م288: غائبٌ ⇒ مُشغَّل، false طوارئ، غيرُ ذلك مطفأ', () {
      expect(xrayRowsSourceEnabled({}), isTrue);
      expect(xrayRowsSourceEnabled({'xrayRowsSource': true}), isTrue);
      expect(xrayRowsSourceEnabled({'xrayRowsSource': false}), isFalse);
      expect(xrayRowsSourceEnabled({'xrayRowsSource': 'yes'}), isFalse);
      expect(xrayRowsSourceEnabled({'xrayRowsSource': 1}), isFalse);
    });

    test('🔴 تكافؤُ المصدرَين: هويةٌ + إرثٌ بالاسم + عيادةٌ أخرى + سميٌّ + محذوفٌ + هويةٌ بلا هاتف',
        () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      final db = c.read(localDbProvider);
      const k1 = 'x/1', k2 = 'x/2', k3 = 'x/3', k4 = 'x/4', k5 = 'x/5', k6 = 'x/6';
      repos.xrays.addXray('سالم', k1, clinic: 'ع1', phone: '0911', name: '1'); // هوية · ع1
      repos.xrays.addXray('سالم', k2, patientId: 'سالم', name: '2'); // إرثٌ بالاسم · بلا عيادة
      repos.xrays.addXray('سالم', k3, clinic: 'ع2', phone: '0911', name: '3'); // هوية · ع2
      repos.xrays.addXray('سالم', k4, clinic: 'ع1', phone: '0922', name: '4'); // سميٌّ بهاتفٍ آخر
      repos.xrays.addXray('سالم', k5, clinic: 'ع1', phone: '0911', name: '5'); // محذوف
      markXrayDeleted(db, k5);
      repos.xrays.addXray('سالم', k6, clinic: 'ع1', name: '6'); // هويةٌ بلا هاتف (قبل تسجيله)
      final cfg = <String, Object?>{
        'patientXrays': {
          'سالم|0911': [k1, k3, k5],
          'سالم': [k2, k6],
          'سالم|0922': [k4],
        },
        'xrayMeta': {
          k1: {'clinic': 'ع1'},
          k2: {'clinic': ''},
          k3: {'clinic': 'ع2'},
          k4: {'clinic': 'ع1'},
          k5: {'clinic': 'ع1'},
          k6: {'clinic': 'ع1'},
        },
      };
      final legacyCfg = {...cfg, 'xrayRowsSource': false};
      for (final (clinic, want) in [('ع1', {k1, k2, k6}), ('', {k1, k2, k3, k6})]) {
        final rows = galleryXrayKeys(
            xrays: repos.xrays, db: db, cfg: cfg, patient: 'سالم', phone: '0911', clinic: clinic);
        final legacy = galleryXrayKeys(
            xrays: repos.xrays, db: db, cfg: legacyCfg, patient: 'سالم', phone: '0911', clinic: clinic);
        expect(rows.toSet(), want, reason: 'الجدولُ · عيادة «$clinic»');
        expect(legacy.toSet(), want, reason: 'الإعداداتُ · عيادة «$clinic»');
        expect(rows.length, rows.toSet().length, reason: 'بلا تكرار');
      }
      // السميُّ بهاتفه يرى صورتَه وحدَها + الإرثَ المشترك بالاسم (كما في الإعدادات).
      final other = galleryXrayKeys(
          xrays: repos.xrays, db: db, cfg: cfg, patient: 'سالم', phone: '0922', clinic: 'ع1');
      final otherLegacy = galleryXrayKeys(
          xrays: repos.xrays, db: db, cfg: legacyCfg, patient: 'سالم', phone: '0922', clinic: 'ع1');
      expect(other.toSet(), {k4, k2, k6});
      expect(otherLegacy.toSet(), other.toSet());
    });

    test('xrayMetaOf: الاسمُ من الصف أوّلاً، والتاريخُ من الإعدادات ما وُجد، والمفتاحُ مطفأً يعيد الإعدادات', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      repos.xrays.addXray('سالم', 'k1', clinic: 'ع1', phone: '0911', name: 'من الصف');
      repos.xrays.addXray('سالم', 'k2', clinic: 'ع1', phone: '0911'); // بلا اسم
      final cfg = <String, Object?>{
        'xrayMeta': {
          'k1': {'name': 'من الإعدادات', 'createdAt': 1_700_000_000_000, 'clinic': 'ع1'},
        },
      };
      expect(xrayMetaOf(repos.xrays, cfg, 'k1')['name'], 'من الصف');
      expect(xrayMetaOf(repos.xrays, cfg, 'k1')['createdAt'], 1_700_000_000_000);
      expect(xrayMetaOf(repos.xrays, cfg, 'k2')['name'], isNull, reason: 'لا اسمَ في أيِّ مصدر');
      expect(xrayMetaOf(repos.xrays, cfg, 'k2')['createdAt'], isA<int>(), reason: 'التاريخُ من الصف تراجعاً');
      expect(xrayMetaOf(repos.xrays, {...cfg, 'xrayRowsSource': false}, 'k1')['name'], 'من الإعدادات');
    });

    test('🔴 حذفُ المريض يعطف (حارسٌ + طابورُ R2) على صفٍّ غاب عن الإعدادات', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      final db = c.read(localDbProvider);
      const k7 = 'xray/u/هند/7_g.jpg';
      repos.xrays.addXray('هند', k7, clinic: 'ع1', name: '7');
      deletePatientData(repos, {}, name: 'هند', db: db, meter: c.read(storageMeterProvider));
      expect(repos.xrays.getById(k7), isNull, reason: 'الصفُّ بشاهدة');
      expect(isXrayDeleted(db, k7), isTrue, reason: '🔴 لم يكن يُختم إلا ما في سطل الإعدادات');
      expect(pendingDeletes(db), contains(k7), reason: 'كائنُ R2 يُحذف');
    });

    test('المستكشفُ يقرأ اسمَ الصورة من الصف أوّلاً', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      repos.xrays.addXray('سالم', 'x/9', clinic: 'ع1', phone: '0911', name: 'قديم');
      repos.xrays.setName('x/9', 'جديد');
      final src = XrayTreeSource(
        c.read(localDbProvider),
        nameOf: (_) => 'من الإعدادات',
        metaTsOf: (_) => 0,
        sizeOf: (_) => 0,
      );
      final pk = patientKeyFor(name: 'سالم', phone: '0911')!;
      expect(src.items('ع1', pk).items.single.name, 'جديد');
    });

    test('حرّاسُ مصدر: القسمُ وعدُّ الصور على galleryXrayKeys، والردمُ موصولٌ بالإقلاع', () {
      final section = _live('lib/features/xrays/xray_section.dart');
      expect(section, contains('galleryXrayKeys('));
      expect(section.contains('xrayKeysFor('), isFalse, reason: 'لا قراءةَ مباشرةً من الإعدادات في القسم');
      expect(section, contains('applyXrayRename('));
      expect(section.contains('renameXrayInConfig('), isFalse);
      // م423 — عدُّ صور الحذف في ملف المريض انتقل من galleryXrayKeys إلى
      // galleryRows مباشرةً (نفس مسار القسم، بلا فلتر عيادة) ليطابق ما يُحذف.
      expect(_live('lib/features/patients/patient_profile_screen.dart'), contains('galleryRows('));
      expect(_live('lib/app/providers.dart'), contains('runXrayBackfillIfNeeded('));
      expect(_live('lib/features/xrays/xray_pipeline.dart'), contains("'name': current['name']"));
    });
  });
}
