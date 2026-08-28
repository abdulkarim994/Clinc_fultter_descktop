/// اختبارات م242 + م243 — رمزُ تأكيد التسجيل: حوارٌ ثم **دخولٌ فوريّ**.
///
/// طلبُ المالك (2026-08-28): «بمجرد التسجيل بايميل جديد بيعطي شاشة منبثقة
/// يدخل الرمز… بمجرد يدخل الرمز بسجل دخول فوراً كالمعتاد (بدون الرجوع
/// لواجهة تسجيل الدخول في هذه الحالة)».
///
/// ما تحرسه هذه الاختبارات:
///   • تسجيلٌ يعيد [RegisterOutcome.needsEmailCode] ⇒ يظهر حوارُ الرمز.
///   • رمزٌ صحيح ⇒ [confirmSignup] تُنادى ⇒ **لا رجوعَ لواجهة الدخول**.
///   • رمزٌ خاطئ ⇒ الخطأُ **داخل الحوار** والحوارُ يبقى مفتوحاً للتصحيح.
///   • [RegisterOutcome.done] ⇒ السلوكُ القديم كما هو (لا حوار).
///   • **م243 — المسارُ المنسيّ**: دخولٌ يُرفض بـ«لم يتم تأكيده» يفتح
///     الحوارَ نفسَه بدل أن يترك المستخدمَ محبوساً.
///   • **م243 — إعادةُ الإرسال بمهلةٍ ظاهرة**: بعد النقر يصير الزرُّ
///     معطَّلاً بعدٍّ تنازليّ — حدُّ بريد Supabase في الساعة يوجبه.
///   • **م242 — طولُ الرمز ٨** لا ٦: حقلٌ بستٍّ كان يمنع كتابةَ الرمز
///     كاملاً، وهي عِلَّةٌ حيّةٌ كشفها فحصُ إعداد المشروع.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// خدمةُ مصادقةٍ مزيَّفة: تتحكم في نيّة التسجيل وتلتقط نداءات التأكيد.
class _FakeAuth implements AuthService {
  _FakeAuth({
    this.outcome = RegisterOutcome.needsEmailCode,
    this.loginError,
  });

  final RegisterOutcome outcome;

  /// رسالةُ رفضٍ يرميها [login] — لمحاكاة «البريد لم يتم تأكيده بعد».
  final String? loginError;

  final List<(String, String)> confirmCalls = [];
  final List<String> resendCalls = [];
  final List<String> loginCalls = [];
  int signedIn = 0;

  @override
  AuthUser? restoreSession() => null;

  @override
  Future<AuthUser> login(String email, String password,
      {bool remember = false}) async {
    loginCalls.add(email);
    if (loginError != null) throw Exception(loginError);
    signedIn++;
    return AuthUser(uid: 'u:$email', email: email);
  }

  @override
  Future<RegisterOutcome> register(String email, String password) async =>
      outcome;

  @override
  Future<AuthUser> confirmSignup({
    required String email,
    required String code,
    bool remember = true,
  }) async {
    confirmCalls.add((email, code));
    if (code != '12345678') throw Exception('الرمز غير صحيح');
    signedIn++;
    return AuthUser(uid: 'u:$email', email: email);
  }

  @override
  Future<void> resendSignupCode(String email) async => resendCalls.add(email);

  @override
  Future<void> logout() async {}

  @override
  Future<void> sendPasswordReset(String email) async {}

  @override
  Future<void> confirmPasswordReset({
    required String email,
    required String code,
    required String newPassword,
  }) async {}
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m242_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> boot(WidgetTester tester, _FakeAuth auth) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        dbDirProvider.overrideWithValue(tmp.path),
        authServiceProvider.overrideWithValue(auth),
      ],
      child: const DentalApp(),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
  }

  Future<void> fillCreds(WidgetTester tester) async {
    await tester.enterText(
        find.byKey(const Key('login-email')), 'new@clinic.ly');
    await tester.enterText(
        find.byKey(const Key('login-password')), 'secret12');
    await tester.enterText(
        find.byKey(const Key('reg-confirm')), 'secret12');
    await tester.pump();
  }

  /// يفتح تبويبَ «إنشاء حساب جديد» ويملأ الحقول ثم يضغط الإنشاء.
  Future<void> doRegister(WidgetTester tester) async {
    await tester.tap(find.text('إنشاء حساب جديد'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 400));
    await fillCreds(tester);
    await tester.tap(find.byKey(const Key('register-btn')),
        warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('م242: التسجيل بانتظار تأكيد ⇒ يظهر حوارُ الرمز', (tester) async {
    final auth = _FakeAuth();
    await boot(tester, auth);
    await doRegister(tester);

    expect(find.byKey(const Key('signup-code-dialog')), findsOneWidget);
    expect(find.byKey(const Key('signup-code')), findsOneWidget);
  });

  testWidgets('م242: حقلُ الرمز يتسع لثمانٍ لا لستّ', (tester) async {
    final auth = _FakeAuth();
    await boot(tester, auth);
    await doRegister(tester);

    final field =
        tester.widget<TextField>(find.byKey(const Key('signup-code')));
    expect(
      field.maxLength,
      kEmailOtpLength,
      reason: 'الخادمُ يولّد $kEmailOtpLength خانات — حقلٌ بستٍّ يمنع '
          'كتابةَ الرمز كاملاً',
    );
    expect(kEmailOtpLength, 8);
  });

  testWidgets('م242: رمزٌ صحيح ⇒ تأكيدٌ ودخولٌ فوريّ بلا رجوعٍ للدخول',
      (tester) async {
    final auth = _FakeAuth();
    await boot(tester, auth);
    await doRegister(tester);

    await tester.enterText(
        find.byKey(const Key('signup-code')), '12345678');
    await tester.tap(find.byKey(const Key('signup-code-submit')),
        warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(auth.confirmCalls, [('new@clinic.ly', '12345678')]);
    expect(auth.signedIn, 1, reason: 'الجلسةُ أُرسيت من التحقق نفسِه');
    expect(
      auth.loginCalls,
      isEmpty,
      reason: 'لا دورةَ دخولٍ ثانية — `verify` أعادت جلسةً كاملة',
    );
    expect(find.byKey(const Key('signup-code-dialog')), findsNothing);
    expect(
      find.byKey(const Key('login-btn')),
      findsNothing,
      reason: 'طلبُ المالك: لا رجوعَ لواجهة تسجيل الدخول',
    );
  });

  testWidgets('م242: رمزٌ خاطئ ⇒ الخطأ داخل الحوار والحوارُ يبقى مفتوحاً',
      (tester) async {
    final auth = _FakeAuth();
    await boot(tester, auth);
    await doRegister(tester);

    await tester.enterText(
        find.byKey(const Key('signup-code')), '00000000');
    await tester.tap(find.byKey(const Key('signup-code-submit')),
        warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(const Key('signup-code-dialog')), findsOneWidget);
    expect(find.byKey(const Key('signup-code-error')), findsOneWidget);
    expect(auth.signedIn, 0);
  });

  testWidgets('م242: التأكيد معطَّلٌ (done) ⇒ السلوكُ القديم بلا حوار',
      (tester) async {
    final auth = _FakeAuth(outcome: RegisterOutcome.done);
    await boot(tester, auth);
    await doRegister(tester);

    expect(
      find.byKey(const Key('signup-code-dialog')),
      findsNothing,
      reason: 'قلبُ المفتاح في Supabase وحدَه يبدّل المسار — لا الكود',
    );
    expect(auth.confirmCalls, isEmpty);
  });

  testWidgets('م243: دخولٌ ببريدٍ غيرِ مؤكَّد ⇒ يفتح حوارَ الرمز لا يحبس',
      (tester) async {
    final auth = _FakeAuth(loginError: 'البريد لم يتم تأكيده بعد');
    await boot(tester, auth);

    await tester.enterText(
        find.byKey(const Key('login-email')), 'new@clinic.ly');
    await tester.enterText(
        find.byKey(const Key('login-password')), 'secret12');
    await tester.pump();
    await tester.tap(find.byKey(const Key('login-btn')),
        warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(
      find.byKey(const Key('signup-code-dialog')),
      findsOneWidget,
      reason: 'بلا هذا يبقى المستخدمُ محبوساً: لا يدخل ولا يُعاد تسجيله',
    );
  });

  testWidgets('م243: إعادةُ الإرسال تُعطّل الزرَّ بمهلةٍ ظاهرة',
      (tester) async {
    final auth = _FakeAuth();
    await boot(tester, auth);
    await doRegister(tester);

    await tester.tap(find.byKey(const Key('signup-resend')),
        warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(auth.resendCalls, ['new@clinic.ly']);
    final btn =
        tester.widget<TextButton>(find.byKey(const Key('signup-resend')));
    expect(
      btn.onPressed,
      isNull,
      reason: 'حدُّ بريد Supabase في الساعة — نقراتٌ متتالية تحرق الحصّة',
    );
    expect(find.textContaining('إعادة الإرسال بعد'), findsOneWidget);

    // المهلةُ تنقضي فيعود الزرُّ — لا تعطيلَ أبديّ.
    await tester.pump(const Duration(seconds: 61));
    await tester.pump();
    final after =
        tester.widget<TextButton>(find.byKey(const Key('signup-resend')));
    expect(after.onPressed, isNotNull);
  });
}
