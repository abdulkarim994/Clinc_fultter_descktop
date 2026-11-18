/// م217 (بقيةُ Phase 2 من تدقيق م214) — الصورُ لا تُجمّد الواجهة.
///
///  بندان مقيسان في التدقيق:
///
///   • **P2-3 — معالجةُ الصور على خيط الواجهة.** `xray_store.ingest` كان
///     يفكّ ترميزَ الصورة ويصغّرها ويعيد ترميزها **على الخيط الرئيسي**،
///     و«صفرُ عزلاتٍ في المشروع كلِّه» (نصُّ التدقيق). صورةُ أشعةٍ بـ12
///     ميغابايت ⇒ تجميدُ التطبيق ثوانيَ. العلاج: [compressXray] دالةٌ
///     خالصةٌ عليا المستوى تُنفَّذ عبر `compute` في [ingestAsync]، والكتابةُ
///     (خزنة + صف) تبقى على الخيط الرئيسي لأن القاعدةَ ليست آمنةً للخيوط.
///
///   • **P2-4 — مصغّراتٌ تُقرأ من خزنةٍ مشفَّرة لكل بلاطةٍ في كل بناء.**
///     المعرضُ `Wrap` بلا تدوير، فأربعون صورةً = أربعون فكَّ تشفيرٍ في كل
///     إطار. العلاج: مخبأٌ في الذاكرة للمصغّرات القادمة **من الخزنة**
///     وحدها، يُبطله الحذفُ وتُحدّثه الكتابة؛ والمسارُ الاحتياطي (صفُّ
///     قاعدةٍ قد يتحدث بدمجٍ خلفي) لا يُخبَّأ إطلاقاً.
///
///  والحُرّاسُ القائمة لم تُمَس: عيادةُ القراءة-فقط تُصدّ **قبل** أي أثرٍ
///  جانبي في المسارين، وسقفُ حجم الملف كذلك.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/license/clinic_access.dart'
    show ClinicReadonlyException, clinicAccessOf;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

/// صورةٌ حقيقيةٌ صغيرة (لا بايتاتٌ عشوائية — يجب أن يفكّها المُرمِّز).
Uint8List makeImage({int w = 900, int h = 600}) {
  final im = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      im.setPixelRgb(x, y, x % 256, y % 256, (x + y) % 256);
    }
  }
  return Uint8List.fromList(img.encodeJpg(im, quality: 95));
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late XrayStore store;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m217_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    db.setOwnerUid('u1');
    repos = Repositories(db);
    store = XrayStore(repos: repos, baseDir: tmp.path, uid: 'u1');
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  group('م217/١ — compressXray دالةٌ خالصةٌ صالحةٌ للعزلة', () {
    test('تُنتج نسخةً كاملةً ومصغّرةً ورابطاً، والمصغّرةُ ≈300px', () {
      final out = compressXray(makeImage(w: 1200, h: 800));
      expect(out.full, isNotEmpty);
      expect(out.thumb, isNotEmpty);
      expect(out.thumbDataUrl.startsWith('data:image/jpeg;base64,'), isTrue);
      final th = img.decodeImage(out.thumb)!;
      expect(th.width, kXrayThumbMaxDim, reason: 'سقفُ المصغّرة للأجهزة منخفضة الذاكرة');
      // والنسخةُ الكاملة لا تتجاوز سقفَ العرض لحجمها.
      expect(img.decodeImage(out.full)!.width, lessThanOrEqualTo(2000));
    });

    test('صورةٌ أصغرُ من حدِّ التصغير لا تُكبَّر', () {
      final out = compressXray(makeImage(w: 200, h: 150));
      expect(img.decodeImage(out.thumb)!.width, 200,
          reason: 'لا تكبيرَ — كما كان');
    });

    test('بايتاتٌ ليست صورةً ترمي رسالةً مفهومة', () {
      expect(() => compressXray(Uint8List.fromList([1, 2, 3, 4])),
          throwsA(isA<Exception>()));
    });

    test('الضغطُ لا يُكبّر الملف: يرتدّ إلى الأصل إن لم يُفِد', () {
      // صورةٌ صغيرةٌ مضغوطةٌ سلفاً: الأصلُ يبقى إن كان الناتجُ أكبر.
      final src = makeImage(w: 120, h: 90);
      final out = compressXray(src);
      expect(out.full.length, lessThanOrEqualTo(src.length));
    });
  });

  group('م217/٢ — ingestAsync: نفسُ النتيجة ونفسُ الحُرّاس', () {
    test('يكتب الخزنةَ والصفَّ ويعيد حجمَ ما كُتب فعلاً', () async {
      final r = await store.ingestAsync('سلمى', 'x.jpg', makeImage());
      expect(r.key, contains('xray/u1/سلمى/'));
      expect(r.storedBytes, greaterThan(0));
      expect(store.thumbnailBytes(r.key), isNotNull,
          reason: 'المصغّرةُ محفوظةٌ ملفاً محلياً (م65)');
      expect(store.fileBytes(r.key), isNotNull);
      expect(repos.xrays.getAll().length, 1);
      // الحجمُ المُعاد هو حجمُ الملف المكتوب لا حجمُ الأصل (م191/أ).
      expect(r.storedBytes, store.fileBytes(r.key)!.length);
    });

    test('المتزامنُ وغيرُ المتزامن يعطيان النتيجةَ نفسَها', () async {
      final bytes = makeImage();
      final a = store.ingest('أحمد', 'a.jpg', bytes);
      final b = await store.ingestAsync('أحمد', 'b.jpg', bytes);
      expect(b.storedBytes, a.storedBytes,
          reason: 'نفسُ خطِّ الضغط حرفياً — لا انحرافَ بين المسارين');
      expect(store.thumbnailBytes(b.key)!.length,
          store.thumbnailBytes(a.key)!.length);
    });

    test('حارسُ عيادة القراءة-فقط يصدّ قبل أي أثرٍ جانبي', () async {
      // تخفيضٌ يجعل «ب» محميّة (نمطُ م192: الزائدُ قراءةً فقط).
      db.execute(
        "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
        "VALUES ('license.cache', ?, datetime('now'))",
        [
          '{"enforce":true,"status":"active","features":'
              '{"max_clinics":1,"active_clinics":["أ"]}}'
        ],
      );
      db.execute(
        "INSERT OR REPLACE INTO settings(id, value, _deleted, _dirty) "
        "VALUES ('app.config', ?, 0, 0)",
        ['{"clinics":["أ","ب"]}'],
      );
      expect(clinicAccessOf(db).readonlyClinics, contains('ب'));

      await expectLater(
        store.ingestAsync('مريض', 'x.jpg', makeImage(), clinic: 'ب'),
        throwsA(isA<ClinicReadonlyException>()),
      );
      expect(repos.xrays.getAll(), isEmpty, reason: 'لا صفَّ ولا ملف');
    });

    test('سقفُ حجم الملف يُفحص قبل تشغيل العزلة', () async {
      final huge = Uint8List(1 + (maxXrayFileSizeMb * 1024 * 1024).toInt());
      await expectLater(
          store.ingestAsync('مريض', 'big.jpg', huge), throwsException);
      expect(repos.xrays.getAll(), isEmpty);
    });
  });

  group('م217/٣ — مخبأُ المصغّرات', () {
    test('القراءةُ الثانية تأتي من المخبأ بلا لمسِ الخزنة', () async {
      // مفتاحٌ بلا صفِّ قاعدةٍ عمداً: فنعزل مسارَ الخزنة عن المسار
      // الاحتياطي (صفُّ القاعدة) ونقيس المخبأَ وحده.
      const key = 'xray/u1/سلمى/cache-probe.jpg';
      final thumb = compressXray(makeImage()).thumb;
      store.writeThumbBytes(key, thumb);
      expect(store.thumbnailBytes(key), isNotNull);

      // نحذف ملفَ المصغّرة من الخزنة **مباشرةً** (تحت المخبأ): لو كانت
      // القراءةُ تلمس الخزنةَ في كل مرة لعادت null.
      store.deleteThumbFile(key);
      expect(store.thumbnailBytes(key), isNotNull,
          reason: 'مخبأٌ حقيقي — هذا هو المكسب (لا فكَّ تشفيرٍ لكل بلاطة)');

      // والإبطالُ اليدوي يعيدنا إلى الخزنة (وقد صارت فارغة، ولا صفَّ).
      store.clearThumbCache();
      expect(store.thumbnailBytes(key), isNull);
    });

    test('المسارُ الاحتياطي (صفُّ القاعدة) لا يُخبَّأ فلا يبيت', () async {
      final r = await store.ingestAsync('سلمى', 'x.jpg', makeImage());
      // نُفرغ الخزنةَ والمخبأ: تبقى المصغّرةُ في الصف (كما تصل بالمزامنة).
      store.deleteThumbFile(r.key);
      store.clearThumbCache();
      expect(store.thumbnailBytes(r.key), isNotNull,
          reason: 'صفُّ القاعدة تراجعٌ صالح (م65)');
      // ولأنه لا يُخبَّأ، فتحديثُ الصفِّ بدمجٍ خلفي يظهر فوراً — نتحقق
      // بأن القراءةَ ما زالت تسأل الصفَّ (حذفُ الصف ⇒ null فوراً).
      repos.xrays.delete(r.key);
      expect(store.thumbnailBytes(r.key), isNull,
          reason: 'لو خُبِّئ المسارُ الاحتياطي لعادت قيمةٌ بائتة');
    });

    test('الحذفُ يُبطل المخبأ فلا تبقى مصغّرةٌ شبحية', () async {
      final r = await store.ingestAsync('سلمى', 'x.jpg', makeImage());
      expect(store.thumbnailBytes(r.key), isNotNull);
      store.deleteXray(r.key);
      expect(store.thumbnailBytes(r.key), isNull,
          reason: 'صورةٌ محذوفةٌ لا تُعرض من الذاكرة');
    });

    test('كتابةُ مصغّرةٍ مسترجَعة تُحدّث المخبأ لا تُبيته', () async {
      final r = await store.ingestAsync('سلمى', 'x.jpg', makeImage());
      final before = store.thumbnailBytes(r.key)!.length;
      final replacement = compressXray(makeImage(w: 700, h: 500)).thumb;
      store.writeThumbBytes(r.key, replacement);
      expect(store.thumbnailBytes(r.key)!.length, replacement.length);
      expect(store.thumbnailBytes(r.key)!.length, isNot(before));
    });
  });

  group('م217/٤ — المصدرُ: العزلةُ موصولةٌ فعلاً بالواجهة', () {
    test('مدخلُ الرفع ينادي ingestAsync لا ingest', () {
      // م276/هـ — **مدخلُ الرفع انتقل** من `State` الشاشة إلى دالّةٍ حرّةٍ
      // تعمّر أطولَ منها (`xray_ingest.dart`)، كي لا يُلغي الخروجُ من ملفِّ
      // المريض دفعةَ صورٍ جارية. والنيّةُ المحروسةُ هنا لم تتغيّر: **العزلةُ
      // موصولةٌ بالمسار الحيّ**. فالفحصُ صار على المدخل حيث هو، ومنعُ
      // المسار المتزامن اتّسع ليشمل **الملفين معاً** — فلا يعود إلى أيِّهما.
      const entry = 'lib/features/xrays/xray_ingest.dart';
      const section = 'lib/features/xrays/xray_section.dart';
      final src = File(entry).readAsStringSync();
      expect(src.contains('await store.ingestAsync('), isTrue,
          reason: 'مدخلُ الرفع لم يعد يمرّ بالعزلة');
      for (final f in [entry, section]) {
        expect(File(f).readAsStringSync().contains('store.ingest('), isFalse,
            reason: 'عاد المسارُ المتزامن إلى $f — يتجمّد خيطُ الواجهة');
      }
      // وحارسٌ إضافيّ: الشاشةُ تنادي المدخلَ الوحيد ولا تُدخل بنفسها.
      final sec = File(section).readAsStringSync();
      expect(sec.contains('await ingestXrayBatch('), isTrue);
      expect(sec.contains('store.ingestAsync('), isFalse,
          reason: 'مسارُ إدخالٍ ثانٍ في الشاشة يُعيد ربطَ العمل بعمرها');
    });

    test('compute مستعملةٌ في المخزن (والاختباراتُ وحدَها تتجاوزها)', () {
      final src = File('lib/features/xrays/xray_store.dart').readAsStringSync();
      expect(src.contains('compute(compressXray'), isTrue,
          reason: 'الإنتاجُ يضغط في عزلة');
      // والمقبضُ الوحيد للتجاوز هو مُشغّلُ الاختبارات نفسُه — لا علمٌ
      // يمكن أن يُنسى مضبوطاً في الإنتاج.
      expect(src.contains("Platform.environment.containsKey('FLUTTER_TEST')"),
          isTrue);
    });
  });
}
