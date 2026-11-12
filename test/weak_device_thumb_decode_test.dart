/// أداء الأجهزة الضعيفة — مصغّرات الأشعة وفكّها.
///
/// الجذر: عامل R2 يتجاهل `?v=thumb` فيعيد الملف الكامل، والمسترجِع كان
/// يكتبه في خانة المصغّرة. البلاطة تفكّه بحجمه الأصلي.
///
/// الشاهد السالب: لو عادت الكتابة كما كانت (`thumb = full`) لساوى طول
/// المصغّرة المخزّنة طول المصدر، ولجاوز عرضها 300.
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/widgets/bounded_memory_image.dart';
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart';
import 'package:dental_clinic_flutter/features/auth/password_hash.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_pipeline.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

class _Remote implements XrayRemote {
  final thumbs = <String, Uint8List>{};
  final full = <String, Uint8List>{};

  @override
  Future<Uint8List?> fetchBytes(String key, {bool thumb = false}) async =>
      thumb ? thumbs[key] : full[key];

  @override
  Future<void> delete(String key) async {}

  @override
  Future<String> upload(Uint8List bytes, String key,
          {String patientName = '',
          String fileName = '',
          String contentType = 'image/jpeg'}) async =>
      key;

  @override
  Future<R2HeadResult> headObject(String key) async =>
      const R2HeadResult(ok: true);
}

Uint8List _noisyJpeg() {
  final im = img.Image(width: 1400, height: 900);
  final rnd = Random(7);
  for (var y = 0; y < im.height; y++) {
    for (var x = 0; x < im.width; x++) {
      im.setPixelRgb(x, y, rnd.nextInt(256), rnd.nextInt(256), rnd.nextInt(256));
    }
  }
  return Uint8List.fromList(img.encodeJpg(im, quality: 85));
}

void main() {
  test('مصغّرة من ملف كبير: الضلع الأطول ≤ 300', () {
    final src = _noisyJpeg();
    expect(src.length, greaterThan(kXrayThumbByteCeiling),
        reason: 'عيّنة الاختبار يجب أن تتجاوز سقف المصغّرة وإلا لا تقيس العطل');
    final thumb = xrayThumbFromBytes(src);
    final decoded = img.decodeJpg(thumb)!;
    final longEdge =
        decoded.width > decoded.height ? decoded.width : decoded.height;
    expect(longEdge, lessThanOrEqualTo(kXrayThumbMaxEdge));
    expect(thumb.length, lessThan(src.length));
  });

  test('بايتات ليست صورة تُرفض ولا تُعاد كما هي', () {
    final junk = Uint8List.fromList(List.filled(200, 9));
    expect(() => xrayThumbFromBytes(junk), throwsA(isA<Exception>()));
  });

  test('مسترجِع: ردّ العامل الكامل على ?v=thumb لا يُحفظ مصغّرة', () async {
    final tmp = Directory.systemTemp.createTempSync('wd_thumb_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    addTearDown(c.dispose);
    final store = XrayStore(
        repos: c.read(reposProvider), baseDir: tmp.path, uid: 'anon');
    final src = _noisyJpeg();
    final remote = _Remote()..thumbs['k'] = src;
    final r = XrayThumbRestorer(store: store, remote: remote);
    r.request('k', online: true);
    await pumpEventQueue();

    final stored = store.thumbnailBytes('k');
    expect(stored, isNotNull);
    expect(stored!.length, lessThan(src.length),
        reason: 'الشاهد السالب: حفظ الملف الكامل كمصغّرة يساوي الطولين');
    final decoded = img.decodeJpg(stored)!;
    final longEdge =
        decoded.width > decoded.height ? decoded.width : decoded.height;
    expect(longEdge, lessThanOrEqualTo(kXrayThumbMaxEdge));
    expect(store.fileBytes('k'), src, reason: 'النسخة الكاملة تبقى للعرض');
    expect(r.isFailed('k'), isFalse);
  });

  test('مسترجِع: حمولة كبيرة ليست صورة تُعلَّم فشلاً ولا تُكتب', () async {
    final tmp = Directory.systemTemp.createTempSync('wd_junk_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    addTearDown(c.dispose);
    final store = XrayStore(
        repos: c.read(reposProvider), baseDir: tmp.path, uid: 'anon');
    final junk = Uint8List.fromList(List.filled(kXrayThumbByteCeiling + 8, 3));
    final remote = _Remote()..thumbs['bad'] = junk;
    final r = XrayThumbRestorer(store: store, remote: remote);
    r.request('bad', online: true);
    await pumpEventQueue();
    expect(r.isFailed('bad'), isTrue);
    expect(store.thumbnailBytes('bad'), isNull);
    expect(store.fileBytes('bad'), isNull,
        reason: 'الشاهد السالب: الكتابة قبل التحقق تُبقي ملفاً فاسداً يفضّله العارض');
  });

  test('صورة كبيرة الأبعاد وملفها صغير تُصغَّر حسب الضلع لا حسب البايتات',
      () async {
    final tmp = Directory.systemTemp.createTempSync('wd_flat_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    addTearDown(c.dispose);
    final store = XrayStore(
        repos: c.read(reposProvider), baseDir: tmp.path, uid: 'anon');
    final im = img.Image(width: 2000, height: 1600);
    img.fill(im, color: img.ColorRgb8(12, 40, 90));
    final src = Uint8List.fromList(img.encodePng(im));
    expect(src.length, lessThan(kXrayThumbByteCeiling),
        reason: 'سقف البايتات وحده كان سيُبقي هذه الصورة بلا تصغير');
    final remote = _Remote()..thumbs['flat'] = src;
    final r = XrayThumbRestorer(store: store, remote: remote);
    r.request('flat', online: true);
    await pumpEventQueue();
    final stored = store.thumbnailBytes('flat');
    expect(stored, isNotNull);
    final decoded = img.decodeJpg(stored!)!;
    final longEdge =
        decoded.width > decoded.height ? decoded.width : decoded.height;
    expect(longEdge, lessThanOrEqualTo(kXrayThumbMaxEdge));
    expect(store.fileBytes('flat'), src);
    expect(r.isFailed('flat'), isFalse);
  });

  test('مصغّرة صغيرة تُحفظ كما وصلت', () async {
    final tmp = Directory.systemTemp.createTempSync('wd_small_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    addTearDown(c.dispose);
    final store = XrayStore(
        repos: c.read(reposProvider), baseDir: tmp.path, uid: 'anon');
    final small = Uint8List.fromList(List.filled(32, 9));
    final remote = _Remote()..thumbs['s'] = small;
    final r = XrayThumbRestorer(store: store, remote: remote);
    r.request('s', online: true);
    await pumpEventQueue();
    expect(store.thumbnailBytes('s'), small);
  });

  testWidgets('فك البلاطة بعرضها لا بعرض الملف', (tester) async {
    final bytes = Uint8List.fromList(
        img.encodePng(img.Image(width: 8, height: 8)));
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
          width: 52,
          height: 52,
          child: BoundedMemoryImage(bytes, logicalWidth: 52, fit: BoxFit.cover),
        ),
      ),
    ));
    final image = tester.widget<Image>(find.byType(Image));
    expect(image.image, isA<ResizeImage>());
    final resized = image.image as ResizeImage;
    final dpr = tester.view.devicePixelRatio;
    expect(resized.policy, ResizeImagePolicy.fit);
    expect(resized.width, (52 * dpr).round());
    expect(resized.height, (52 * dpr).round());
  });

  testWidgets('صندوق طولي يحصر الارتفاع أيضاً', (tester) async {
    final bytes = Uint8List.fromList(
        img.encodePng(img.Image(width: 8, height: 8)));
    await tester.pumpWidget(MaterialApp(
      home: SizedBox(
        width: 100,
        height: 800,
        child: BoundedMemoryImage(
          bytes,
          logicalWidth: 100,
          logicalHeight: 800,
          maxDecodePx: 2048,
        ),
      ),
    ));
    final image = tester.widget<Image>(find.byType(Image));
    final resized = image.image as ResizeImage;
    final dpr = tester.view.devicePixelRatio;
    expect(resized.policy, ResizeImagePolicy.fit);
    expect(resized.width, (100 * dpr).round().clamp(1, 2048));
    expect(resized.height, (800 * dpr).round().clamp(1, 2048));
    expect(resized.height!, greaterThan(resized.width!));
  });

  test('دخول الحساب يتحقق خارج خيط الواجهة', () {
    final src = File('lib/features/auth/auth_service.dart').readAsStringSync();
    expect(src.contains('verifyPasswordOffUi'), isTrue);
    expect(src.contains('hashPasswordOffUi'), isTrue);
    expect(src.contains('verifyPassword('), isFalse);
    expect(src.contains('hashPassword('), isFalse);
  });

  test('hashPasswordOffUi يطابق hashPassword على تكرارات قليلة', () async {
    const password = 'secret12';
    final a = hashPassword(password, iterations: 2);
    final b = await hashPasswordOffUi(password, iterations: 2);
    // الملح عشوائي فالغلافان يختلفان، والتحقق يعبر عن التكافؤ.
    expect(verifyPassword(password, a), isTrue);
    expect(await verifyPasswordOffUi(password, a), isTrue);
    expect(verifyPassword(password, b), isTrue);
    expect(await verifyPasswordOffUi('other', b), isFalse);
  });
}
