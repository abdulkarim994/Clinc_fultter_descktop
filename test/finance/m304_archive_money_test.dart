/// م304/ي-11 — **المرحلةُ ٨**: المالُ لا يتغيّر بقرشٍ عبر الأرشفةِ والاسترجاع.
///
/// ## لماذا هذا الملفُّ الآن تحديداً — والسببُ مقيسٌ على الخادم
///
/// المرحلةُ ٨ في الجدول «تشغيلُ المستودع البارد». وقبل تشغيلِ أيِّ شيء
/// فحصتُ الخادمَ الحيَّ فوجدتُ أنّ البندَ **لا يُنفَّذ بيدٍ أصلاً**:
///
/// | القياس على الخادم (2026-08-31) | القيمة |
/// |---|---|
/// | دفعاتُ أرشفةٍ جرت | **0** |
/// | أقدمُ صفٍّ على الخادم | **68 يوماً** |
/// | أرضيةُ العمر التي يفرضها الخادم | **90 يوماً** |
/// | أوّلُ يومٍ يصير فيه صفٌّ مؤهَّلاً | **2026-09-22** |
///
/// ⇒ المحرّكُ **موصولٌ وتلقائيٌّ** (`ArchiveScheduler` بعد كلِّ دورةٍ مكتملة،
/// مرّةً كلَّ ثلاثين يوماً)، ولم يعمل قطُّ **لأنه لا شيءَ مؤهَّلٌ بعد** — لا
/// لأنه معطَّل. فـ«تشغيلُه» يدوياً يعني **إجبارَه مبكِّراً** بلا مكسب:
/// قاعدةُ الخادم 60 م.ب.
///
/// 🔴 **لكنّ ذلك يقلب المهمّة لا يُلغيها**: بعد اثنين وعشرين يوماً سيعمل
/// **لأوّلِ مرّةٍ في تاريخه، بلا إشراف، على بياناتِ مرضى حقيقية**. فالعملُ
/// الصحيحُ اليوم هو سدُّ ما ينقص قبل ذلك اليوم لا استعجالُه.
///
/// ## والناقصُ الذي كشفه الجرد
///
/// للأرشفةِ **سبعون اختباراً** (م70 · م223 · م224 · م228 · م270 · م75)
/// تغطّي التحزيمَ والفشلَ المغلقَ وحارسَ المؤشر و«الجهازُ لا يفقد صفاً».
/// **ولا واحدٌ منها يفحص رقماً ماليّاً.**
///
/// وذاك فراغٌ ذو معنى: الأرشفةُ تحذف من **الخادم** وحدَه، فجهازُ الطبيب
/// الحاليُّ لا يتأثّر (وم223 يُثبته). **والخطرُ على الجهاز الثاني**: جهازٌ
/// جديدٌ أو مُعادُ التثبيت يبني صورتَه من (النافذةِ الساخنةِ على الخادم +
/// حزمِ الأرشيف). فلو نقصت الحزمُ صفّاً ماليّاً واحداً، ظهرت على ذلك الجهاز
/// **أرقامٌ أقلُّ من الحقيقة بلا خطأٍ ولا شاشةٍ فارغةٍ تُنبّه** — وهو بعينه
/// الصنفُ الذي تمنعه قاعدةُ المالك: «لا يتغيّر رقمٌ ماليٌّ بقرش».
///
/// ## فما يُثبته هذا الملف
///
///   ١) البصمةُ الماليةُ الشاملةُ **قبل** الأرشفة = **بعدها** على الجهاز
///      نفسِه (لا شيءَ يُحذف محلياً).
///   ٢) وجهازٌ **ثانٍ** يُبنى من «ما بقيَ على الخادم + حزمِ الأرشيف»
///      يُعطي **البصمةَ نفسَها حقلاً بحقل**.
///   ٣) **وشاهدٌ سالبٌ**: لو ضاعت حزمةٌ واحدةٌ من R2، **يجب** أن تختلف
///      البصمة — وإلا كان الاختبارُ الثاني لا يحرس شيئاً.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/data/cloud/r2_client.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/archive/cold_archive.dart';
import 'package:dental_clinic_flutter/data/sync/conflict.dart'
    show mergeRemoteRow;
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/fake_sync_server.dart';
import 'money_db_fixture.dart';
import 'money_fingerprint.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _uid = 'money-fixture-owner';

/// ساعةٌ مستقبليةٌ: تجعل صفوفَ المُنصِّب أقدمَ من النافذة بلا لمسِ صفّ.
DateTime _future() => DateTime(2027, 6, 1, 12);

/// طرفُ R2 مزيّفٌ في الذاكرة (نفسُ دلالةِ الحقيقيِّ — كما في م70/م223).
class _Remote implements XrayRemote {
  final store = <String, Uint8List>{};

  @override
  Future<String> upload(Uint8List bytes, String key,
      {String patientName = '',
      String fileName = '',
      String contentType = 'image/jpeg'}) async {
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

/// ناقلٌ يسجّل ما طُلب حذفُه من الخادم — وهو ما «يختفي» عن الجهاز الثاني.
class _Transport implements ArchiveTransport {
  final deleted = <({String entity, String id})>[];

  @override
  Future<int> archiveRows(List<Map<String, String>> items,
      {required int minAgeDays, int? callerTxid}) async {
    for (final it in items) {
      deleted.add((entity: '${it['entity']}', id: '${it['id']}'));
    }
    return items.length;
  }

  @override
  Future<void> reportSyncState(String deviceId, int cursorTxid) async {}
}

Map<String, int> _fp(Repositories repos, MoneyFixture fx) => moneyFingerprint(
      records: repos.records.getAll().cast<JMap>(),
      prosthetics: repos.prosthetics.getAll().cast<JMap>(),
      debts: repos.debts.getAll().cast<JMap>(),
      months: fx.months,
      clinics: fx.clinics,
      doctorPct: 50,
    );

void main() {
  group('م304 — المالُ عبر الأرشفةِ والاسترجاع', () {
    late MoneyFixture fx;
    late Directory tmp;
    late _Remote remote;
    late _Transport transport;
    late Map<String, int> truth;
    late int archived;

    setUpAll(() async {
      fx = buildMoneyFixture();
      tmp = Directory.systemTemp.createTempSync('m304_');
      remote = _Remote();
      transport = _Transport();

      truth = _fp(fx.repos, fx);

      final arch = ColdArchive(
        ctx: SyncContext(
            db: fx.db, repos: fx.repos, transport: FakeSyncServer()),
        remote: remote,
        transport: transport,
        now: _future,
      );
      final res = await arch.run(manual: true);
      archived = res.archived;
    });

    tearDownAll(() {
      fx.dispose();
      tmp.deleteSync(recursive: true);
    });

    test('٠ — الأرشفةُ جرت فعلاً (وإلا فكلُّ ما تحته أخضرُ عبثاً)', () {
      expect(archived, greaterThan(0),
          reason: '🔴 لم يُؤرشَف صفٌّ واحد ⇒ الاختباراتُ التاليةُ لا تُثبت '
              'شيئاً. راجعِ الساعةَ المحقونةَ أو نافذةَ العمر');
      expect(remote.store.length, greaterThan(0),
          reason: 'لا حزمةَ على R2 ⇒ لا شيءَ يُسترجَع');
      // ignore: avoid_print
      print('م304 — أُرشف $archived صفّاً في ${remote.store.length} '
          'مفتاحاً على R2 · وطُلب حذفُ ${transport.deleted.length} من الخادم');
    });

    test('١ — 🔴 جهازُ الطبيب: البصمةُ الماليةُ لم تتغيّر بقرش', () {
      // الأرشفةُ تحذف من الخادم لا من الجهاز — وهذا يُثبته بالمال لا بالعدّ.
      final after = _fp(fx.repos, fx);
      expect(after.length, greaterThan(100),
          reason: 'بصمةٌ بحقولٍ قليلةٍ لا تُثبت شيئاً');
      final diff = diffMoney(truth, after);
      // ignore: avoid_print
      print('م304/١ — حقولٌ قُورنت: ${truth.length}\n'
          '${formatMoneyDiff(diff)}');
      expect(diff, isEmpty,
          reason: '🔴 تغيّر رقمٌ ماليٌّ على جهاز الطبيب بعد الأرشفة');
    });

    test('٢ — 🔴 جهازٌ ثانٍ: النافذةُ الساخنةُ + حزمُ الأرشيف = نفسُ المال',
        () async {
      final second = _rebuildSecondDevice(fx, transport, remote);
      try {
        final r = await second.arch.restore();
        expect(r.ok, isTrue, reason: 'الاسترجاعُ فشل: ${r.reason}');
        expect(r.applied, greaterThan(0),
            reason: '🔴 لم يُرطَّب صفٌّ واحد ⇒ الحزمُ لم تُقرأ');

        final got = _fp(second.repos, fx);
        expect(got.length, truth.length,
            reason: '🔴 عددُ الحقول اختلف ⇒ مسارٌ ماليٌّ اختفى على الجهاز '
                'الثاني');
        final diff = diffMoney(truth, got);
        // ignore: avoid_print
        print('م304/٢ — رُطِّب ${r.applied} صفّاً من ${r.bundles} حزمة\n'
            '${formatMoneyDiff(diff)}');
        expect(diff, isEmpty,
            reason: '🔴 الجهازُ الثاني يرى مالاً مختلفاً — وهو **العطلُ '
                'الصامت** الذي يخشاه هذا البند');
      } finally {
        second.dispose();
      }
    });

    test('٣ — 🔴 الشاهدُ السالب: بضياعِ حزمةٍ واحدةٍ **يجب** أن يختلف المال',
        () async {
      // لو مرّ هذا أخضرَ لكان الاختبارُ الثاني يقيس لا شيء: يعني إمّا أنّ
      // الحزمَ لا تحمل صفوفاً ماليةً، أو أنّ البصمةَ لا تراها.
      final crippled = _Remote()..store.addAll(remote.store);
      final firstBundle = crippled.store.keys
          .firstWhere((k) => !k.contains('index'), orElse: () => '');
      expect(firstBundle, isNotEmpty, reason: 'لا حزمةَ لإتلافها');
      crippled.store.remove(firstBundle);

      final second = _rebuildSecondDevice(fx, transport, crippled);
      try {
        await second.arch.restore();
        final got = _fp(second.repos, fx);
        final diff = diffMoney(truth, got);
        // ignore: avoid_print
        print('م304/٣ — بحزمةٍ ناقصةٍ اختلف ${diff.length} حقلاً');
        expect(diff, isNotEmpty,
            reason: '🔴 ضاعت حزمةٌ ولم يتغيّر رقمٌ ⇒ الاختبارُ ٢ لا يحرس '
                'المسارَ الذي يدّعي حراستَه');
      } finally {
        second.dispose();
      }
    });
  });
}

/// جهازٌ ثانٍ: قاعدةٌ فارغةٌ تُملأ بما **بقيَ على الخادم** بعد الأرشفة،
/// ثم تُسترجَع الحزمُ فوقَها — وهو حرفياً ما يفعله جهازٌ جديدٌ عند الدخول.
({Repositories repos, ColdArchive arch, void Function() dispose})
    _rebuildSecondDevice(
        MoneyFixture fx, _Transport transport, _Remote remote) {
  final dir = Directory.systemTemp.createTempSync('m304_dev2_');
  final db2 = LocalDb.open(p.join(dir.path, 'dental_clinic_offline.db'));
  db2.setOwnerUid(_uid);
  final repos2 = Repositories(db2);

  final gone = {
    for (final d in transport.deleted) '${d.entity}|${d.id}',
  };
  final ctx2 =
      SyncContext(db: db2, repos: repos2, transport: FakeSyncServer());
  // 🔴 النافذةُ الساخنةُ تُكتب بمسارِ **السحب نفسِه** (`mergeRemoteRow`) لا
  // بإدخالٍ خام: الصفُّ المقروءُ من القاعدة **مدموجٌ** (حقولُ الكتلة مرفوعةٌ
  // إلى أعلى)، وإعادةُ إدخاله خاماً تُسقط عمودَ `data`. وبهذا يكون الجهازُ
  // الثاني مبنيّاً بالمسار الحقيقيِّ كلِّه: سحبٌ ثم استرجاع.
  for (final entity in const ['records', 'prosthetics', 'debts']) {
    final src = switch (entity) {
      'records' => fx.repos.records.getAll(),
      'prosthetics' => fx.repos.prosthetics.getAll(),
      _ => fx.repos.debts.getAll(),
    };
    for (final r in src) {
      if (gone.contains('$entity|${r['id']}')) continue;
      mergeRemoteRow(ctx2, entity, Map<String, Object?>.from(r));
    }
  }

  return (
    repos: repos2,
    arch: ColdArchive(
      ctx: ctx2,
      remote: remote,
      transport: transport,
      now: _future,
    ),
    dispose: () {
      db2.close();
      dir.deleteSync(recursive: true);
    },
  );
}
