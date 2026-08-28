/// اختبارات م250 — رسالةٌ صادقةٌ، ورمزٌ لا يُحرَق على خطأِ كلمةِ مرور.
///
/// بلاغُ المالك (2026-08-28): «عندما اكتب كلمة مرور من 12345678 بقلي اول
/// مرة ضعيفة… ووقت يقلي ضعيفة وارجع حاول مرة تانية يقلي الرمز خطا».
///
/// الجذران — مقيسان على الخادم الحقيقيّ لا مفترضَين. أُعيد إنتاج الحالة
/// على حسابٍ معزولٍ حُذف بعدها، فردَّ الخادم:
///
///     HTTP 422 · error_code=same_password
///     "New password should be different from the old password."
///
///   (أ) **الرسالةُ كانت تكذب**: `translateAuthError` كان يقرأ النصَّ وحدَه
///       وفيه شرطٌ جامعٌ `contains('password')` ⇒ «كلمة المرور ضعيفة
///       (6 أحرف+)». وكلمةُ المالك لم تكن ضعيفةً أصلاً — سياسةُ الخادم
///       المقيسة: 6 أحرفٍ حدّاً أدنى، بلا شروطِ رموز، بلا فحصِ تسريب.
///       والخادمُ يرسل `error_code` دقيقاً لكنَّ الكودَ كان يرميه.
///
///   (ب) **الرمزُ كان يُحرَق**: الترتيبُ كان `verify` ثم `updatePassword`،
///       ورمزُ البريد يُستهلك مرةً واحدة. فإن رفض الخادمُ الكلمةَ يكون
///       الرمزُ قد مضى ⇒ المحاولةُ الثانية «الرمز غير صحيح». والرسالةُ
///       الكاذبةُ في (أ) هي التي كانت تدفع إلى تلك المحاولة.
///
/// ما تحرسه هذه الاختبارات:
///   • `same_password` يُترجَم بصدقٍ لا يُقال له «ضعيفة».
///   • رموزُ الأخطاء الأخرى (`weak_password` · `otp_expired` · حدُّ البريد).
///   • الشرطُ الجامعُ لم يبقَ يزعم الضعفَ ولا يزعم طولاً محدّداً.
///   • **إعادةُ المحاولة لا تُنادي `verify` ثانيةً** ⇒ الرمزُ لا يُحرَق،
///     والنجاحُ يقع من المحاولة الثانية بلا رمزٍ جديد.
///   • الحدُّ الأدنى مصدرٌ واحدٌ — والاستعادةُ لا تقبل ما يرفضه الدخول.
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart'
    show kEmailOtpLength, kMinPasswordLength;
import 'package:dental_clinic_flutter/data/cloud/gotrue_client.dart';
import 'package:dental_clinic_flutter/data/cloud/session_store.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_auth_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';

/// مخزنُ جلسةٍ في الذاكرة — لا قرصَ في هذه الاختبارات.
class _MemStore implements SessionStore {
  String? _v;
  @override
  String? read() => _v;
  @override
  void write(String raw) => _v = raw;
  @override
  void delete() => _v = null;
}

http.Response _json(Object body, int status) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  group('م250/أ — الرسالةُ تصدق', () {
    test('same_password: لا يقال له «ضعيفة»', () {
      final out = translateAuthError(
        'New password should be different from the old password.',
        code: 'same_password',
      );
      expect(out, 'كلمة المرور الجديدة يجب أن تختلف عن الحالية');
      expect(out.contains('ضعيفة'), isFalse,
          reason: 'هذا هو جوهرُ بلاغ المالك — الرسالةُ كانت تكذب');
    });

    test('same_password بلا رمز (خادمٌ أقدم): النصُّ يكفي', () {
      expect(
        translateAuthError(
            'New password should be different from the old password.'),
        'كلمة المرور الجديدة يجب أن تختلف عن الحالية',
      );
    });

    test('weak_password: يقال له ضعيفة — وهنا فقط', () {
      expect(translateAuthError('whatever', code: 'weak_password'),
          contains('ضعيفة'));
    });

    test('الرمزُ الدقيقُ يغلب النصَّ المضلِّل', () {
      // نصٌّ فيه كلمةُ password ورمزٌ يقول شيئاً آخرَ تماماً.
      expect(
        translateAuthError('password thing happened', code: 'otp_expired'),
        contains('الرمز'),
        reason: 'الرمزُ من الخادم أدقُّ من أيِّ استنتاجٍ من النصّ',
      );
    });

    test('حدُّ إرسال البريد يُترجَم بوضوحٍ لا كخطأٍ عامّ', () {
      expect(
        translateAuthError('too many', code: 'over_email_send_rate_limit'),
        contains('انتظر'),
      );
    });

    test('الشرطُ الجامعُ لم يبقَ يزعم الضعفَ ولا طولاً بعينه', () {
      final out = translateAuthError('some unknown password failure');
      expect(out.contains('ضعيفة'), isFalse);
      expect(out.contains('6'), isFalse,
          reason: 'كان يَعِد بـ«6 أحرف+» والتطبيقُ يشترط $kMinPasswordLength');
      expect(out, contains('الخادم رفض'));
    });
  });

  group('م250/ب — الرمزُ لا يُحرَق', () {
    /// يبني خدمةً تعدُّ نداءات `verify` و`PUT /user`، وتُفشل أولَ تعيينٍ
    /// بـ`same_password` ثم تنجح — كحالة المالك حرفياً.
    ({SupabaseAuthService svc, List<String> calls}) build() {
      final calls = <String>[];
      var putCount = 0;
      final client = GotrueClient(
        baseUrl: 'https://proj.supabase.co',
        anonKey: 'anon',
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/auth/v1/verify')) {
            calls.add('verify');
            return _json({
              'access_token': 'recovery-token',
              'refresh_token': 'r',
              'expires_at':
                  DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
              'user': {'id': 'u1', 'email': 'doc@clinic.ly'},
            }, 200);
          }
          if (req.method == 'PUT' && req.url.path.endsWith('/auth/v1/user')) {
            calls.add('put');
            putCount++;
            if (putCount == 1) {
              return _json({
                'error_code': 'same_password',
                'msg': 'New password should be different from the old password.'
              }, 422);
            }
            return _json({'id': 'u1', 'email': 'doc@clinic.ly'}, 200);
          }
          return _json({'msg': 'unexpected ${req.url.path}'}, 500);
        }),
      );
      return (
        svc: SupabaseAuthService(
            client: client, dbDir: '/tmp/m250', store: _MemStore()),
        calls: calls,
      );
    }

    test('المحاولةُ الثانيةُ تنجح بلا verify ثانٍ — ولا رمزٍ جديد', () async {
      final b = build();
      const email = 'doc@clinic.ly';
      const code = '12345678';

      // ① نفسُ حالة المالك: الخادم يرفض الكلمة.
      await expectLater(
        b.svc.confirmPasswordReset(
            email: email, code: code, newPassword: '12345678'),
        throwsA(predicate((e) =>
            '$e' == 'كلمة المرور الجديدة يجب أن تختلف عن الحالية')),
      );
      expect(b.calls, ['verify', 'put']);

      // ② يُصحّح كلمتَه ويُعيد — بنفس الرمز.
      await b.svc.confirmPasswordReset(
          email: email, code: code, newPassword: 'newpass12');

      expect(
        b.calls,
        ['verify', 'put', 'put'],
        reason: 'verify مرةً واحدةً فقط — الرمزُ لم يُحرَق ولم يُطلب جديد',
      );
    });

    test('رمزٌ مختلفٌ يُعيد التحقق (لا يُعاد استعمالُ جلسةٍ لرمزٍ آخر)',
        () async {
      final b = build();
      await expectLater(
        b.svc.confirmPasswordReset(
            email: 'doc@clinic.ly', code: '11111111', newPassword: '12345678'),
        throwsA(isA<Exception>()),
      );
      await b.svc.confirmPasswordReset(
          email: 'doc@clinic.ly', code: '22222222', newPassword: 'newpass12');
      expect(
        b.calls.where((c) => c == 'verify').length,
        2,
        reason: 'الجلسةُ المحتجَزةُ مرتبطةٌ برمزها — لا تُعار لرمزٍ غيره',
      );
    });

    test('بريدٌ مختلفٌ يُعيد التحقق أيضاً', () async {
      final b = build();
      await expectLater(
        b.svc.confirmPasswordReset(
            email: 'a@clinic.ly', code: '12345678', newPassword: '12345678'),
        throwsA(isA<Exception>()),
      );
      await b.svc.confirmPasswordReset(
          email: 'b@clinic.ly', code: '12345678', newPassword: 'newpass12');
      expect(b.calls.where((c) => c == 'verify').length, 2);
    });
  });

  group('م250/ج — الحدُّ الأدنى مصدرٌ واحد', () {
    SupabaseAuthService svc() => SupabaseAuthService(
          client: GotrueClient(
            baseUrl: 'https://proj.supabase.co',
            anonKey: 'anon',
            httpClient: MockClient((_) async =>
                _json({'msg': 'ما كان يجب أن يُنادى الخادم'}, 500)),
          ),
          dbDir: '/tmp/m250',
          store: _MemStore(),
        );

    test('كلمةٌ أقصرُ من الحد تُرفض محلياً بلا نداءِ خادم', () async {
      await expectLater(
        svc().confirmPasswordReset(
            email: 'doc@clinic.ly', code: '12345678', newPassword: 'abc1234'),
        throwsA(predicate((e) => '$e'.contains('$kMinPasswordLength'))),
        reason: 'كانت الاستعادةُ تشترط 6 والدخولُ 8 — فتُقبل كلمةٌ '
            'يرفضها الدخولُ بعدها',
      );
    });

    test('رمزٌ أقصرُ من طولِ الخادم يُرفض برسالةٍ بالطولِ الصحيح', () async {
      await expectLater(
        svc().confirmPasswordReset(
            email: 'doc@clinic.ly', code: '123456', newPassword: 'newpass12'),
        throwsA(predicate((e) => '$e'.contains('$kEmailOtpLength'))),
      );
      expect(kEmailOtpLength, 8);
    });

    test('الحدُّ الأدنى ثمانيةٌ — قرارُ المالك بعد مراجعةِ الثمن', () {
      expect(kMinPasswordLength, 8);
    });
  });
}
