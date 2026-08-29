/// اختبارات م259 (خارطةُ الطريق أ-4) — لا اسمَ مريضٍ صريحاً في نقل الأشعة.
///
/// العلّةُ المقيسةُ على الإنتاج (2026-08-29):
/// ─────────────────────────────────────────
/// كان العميلُ يرسل `X-Patient-Name: <الاسمُ الصريح>`، والعاملُ يبني منه
/// **مسارَ الكائن**: `${userId}/${patientName}/${Date.now()}_${fileName}`.
/// فينتهي الاسمُ في ثلاثة مواضعَ دائمة:
///   ١) ترويسةُ HTTP — تُسجَّل في سجلات الوسائط والوكلاء.
///   ٢) مسارُ الملف في Cloudflare R2 — دائم.
///   ٣) **معرّفُ صفِّ الأشعة في Supabase** — لأن المعرّفَ **هو** المسار.
///      مُثبَتٌ بقياس الإنتاج: `<uid>/%D9%85%D8%AD%D9%85%D8%AF…/1787…jpg`
///      = `<uid>/محمد حسن/1787…jpg`.
///
/// العلاج: بصمةٌ لا تُعكس (`patientRef`) في نفس الترويسة — فالعاملُ منشورٌ
/// على Cloudflare ولا نملك نشرَه، وإرسالُ البصمة يجعله يبني
/// `<uid>/<بصمة>/…` بلا تغييرِ سطرٍ فيه.
///
/// ما تحرسه هذه الاختبارات:
///   • **الترويسةُ لا تحمل الاسمَ** ولا أيَّ جزءٍ منه — لا صريحاً ولا مرمَّزاً.
///   • البصمةُ **حتميةٌ** (نفسُ المريض ⇒ نفسُ المجلد) و**فارقةٌ** (مريضان
///     مختلفان لا يندمجان).
///   • التطبيعُ يمنع تشعُّبَ مريضٍ واحدٍ لفرقِ مسافة.
///   • البصمةُ **لا تُعكس**: لا تحتوي الاسمَ ولا حروفَه العربية.
///   • **الاسمُ الفارغُ لا يُسرّب فراغاً غامضاً** بل قيمةً صريحة.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('م259/أ — الترويسةُ لا تحمل هويةَ المريض', () {
    /// يرفع صورةً ويعيد ترويساتِ الطلب كما أُرسلت فعلاً.
    Future<Map<String, String>> upload(String patientName) async {
      Map<String, String> sent = {};
      final client = R2Client(
        workerUrl: 'https://w.example',
        accessToken: () async => 'tok',
        httpClient: MockClient((req) async {
          sent = Map<String, String>.from(req.headers);
          return http.Response('{"key":"k/1.jpg"}', 200);
        }),
      );
      await client.upload(Uint8List.fromList([1, 2, 3]), 'tmp/1.jpg',
          patientName: patientName, fileName: '1.jpg');
      return sent;
    }

    test('🔴 الاسمُ الصريحُ لا يظهر في أيِّ ترويسة', () async {
      const name = 'محمد حسن';
      final h = await upload(name);
      final all = h.entries.map((e) => '${e.key}: ${e.value}').join(' | ');

      expect(all.contains(name), isFalse,
          reason: 'كان يُرسل نصاً صريحاً في X-Patient-Name');
      expect(all.contains(Uri.encodeComponent(name)), isFalse,
          reason: 'ولا مرمَّزاً — الترميزُ ليس تعمية');
      // ولا أيُّ مقطعٍ عربيٍّ من الاسم
      for (final part in name.split(' ')) {
        expect(all.contains(part), isFalse, reason: 'المقطع «$part» ظاهر');
        expect(all.contains(Uri.encodeComponent(part)), isFalse);
      }
    });

    test('الترويسةُ موجودةٌ وتحمل بصمةً سداسيةً بطول 16', () async {
      final h = await upload('محمد حسن');
      final v = h['x-patient-name'] ?? h['X-Patient-Name'];
      expect(v, isNotNull,
          reason: 'العاملُ يبني المسارَ منها — حذفُها يُلقي كلَّ الصور '
              'في مجلد «unknown» فيضيع التجميع');
      expect(v, matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(v, patientRef('محمد حسن'));
    });
  });

  group('م259/ب — البصمةُ: حتميةٌ · فارقةٌ · لا تُعكس', () {
    test('حتميةٌ — نفسُ المريض يُجمَّع في نفس المجلد', () {
      expect(patientRef('محمد حسن'), patientRef('محمد حسن'));
    });

    test('فارقةٌ — مريضان مختلفان لا يندمجان', () {
      expect(patientRef('محمد حسن'), isNot(patientRef('محمد حسين')));
      expect(patientRef('أحمد'), isNot(patientRef('احمد')),
          reason: 'الهمزةُ حرفٌ مختلف — التطبيعُ لا يمسّ الحروفَ عمداً '
              'كي تبقى البصمةُ مطابقةً لمفتاح الهوية القائم');
    });

    test('التطبيعُ يمنع تشعُّبَ مريضٍ واحدٍ لفرقِ مسافة', () {
      final base = patientRef('محمد حسن');
      expect(patientRef('  محمد حسن  '), base);
      expect(patientRef('محمد   حسن'), base);
      expect(patientRef('محمد\tحسن'), base);
    });

    test('🔴 لا تُعكس — لا الاسمُ ولا حروفُه في الناتج', () {
      const name = 'محمد حسن';
      final ref = patientRef(name);
      expect(ref.contains(name), isFalse);
      expect(ref.contains('محمد'), isFalse);
      expect(ref, matches(RegExp(r'^[0-9a-f]{16}$')),
          reason: 'سداسيٌّ صرفٌ ⇒ لا حرفَ عربياً يمكن أن يتسرّب');
      // البصمةُ ليست ترميزاً: طولُها ثابتٌ لأيِّ طول اسم
      expect(patientRef('ا').length, ref.length);
      expect(patientRef('اسمٌ طويلٌ جداً جداً لمريضٍ افتراضيّ').length,
          ref.length);
    });

    test('اسمٌ فارغٌ ⇒ قيمةٌ صريحةٌ لا فراغٌ غامض', () {
      expect(patientRef(''), 'anon');
      expect(patientRef('   '), 'anon');
    });

    test('البصمةُ مقطعُ sha256 الحقيقيّ (لا اختراعَ خاصّ)', () {
      // تُحسب هنا استقلالاً عن التنفيذ: أوّلُ 16 خانةً من sha256 للاسم المطبَّع.
      final expected = sha256Hex('محمد حسن').substring(0, 16);
      expect(patientRef('محمد حسن'), expected);
    });
  });
}

/// حسابٌ مستقلٌّ للتحقق: ينادي حزمةَ `crypto` مباشرةً لا دالةَ الإنتاج —
/// فلو غُيّرت `patientRef` إلى تعميةٍ أضعفَ أو إلى ترميزٍ سقط الاختبار.
String sha256Hex(String s) => sha256.convert(utf8.encode(s)).toString();
