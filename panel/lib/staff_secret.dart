/// م203 — توليدُ سرِّ حسابِ الإدارة في لوحة التحكم: مغلَّفُ PBKDF2 نفسه
/// الذي يفهمه التطبيق، ورمزُ استردادٍ بنفس أبجديته.
///
///  لماذا في اللوحة لا في الخادم: التطبيق يخزّن كلمة المرور
///  **PBKDF2-HMAC-SHA256** بمغلَّفٍ نصّي `pbkdf2$sha256$<iters>$<salt>$<key>`
///  (120000 تكرار · ملحٌ 16 بايت · مفتاحٌ 32 بايت). وPostgres لا يقدّم هذه
///  الدالة بهذا المغلَّف — `pgcrypto` تعطي bcrypt/md5 لا PBKDF2-SHA256. فحسابُ
///  المغلَّف هنا بنفس الخوارزمية حرفاً بحرف، والخادمُ يستلمه **جاهزاً** ولا
///  يرى كلمةَ المرور أبداً.
///
///  والتطابقُ شرطٌ لا اختيار: أي انحراف (عددُ تكرارات · طولُ ملح · ترتيبُ
///  الأجزاء) يُنتج مغلَّفاً يرفضه `verifyPassword` في التطبيق، فتُعاد كلمةٌ
///  «صحيحة» لا تعمل. ولذلك الثوابتُ منسوخةٌ من `password_hash.dart` ويحرسها
///  اختبارٌ يقارن الملفَّين.
///
///  ولا نصَّ صريحاً يُرسل ولا يُخزَّن: تُحسب البصمةُ محلياً وتُمرَّر، ثم
///  تُعرض كلمةُ المرور (أو الرمز) للمسؤول **مرةً واحدة** ليُبلغها.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// منسوخةٌ حرفياً من `password_hash.dart` في التطبيق — أي تغييرٍ هناك يجب
/// أن يُنسخ هنا، ويحرس ذلك اختبارُ التطابق.
const int kPbkdf2Iterations = 120000;
const int _saltBytes = 16;
const int _keyBytes = 32;
const String _algoTag = 'pbkdf2';
const String _prfTag = 'sha256';

final Random _rng = Random.secure();

Uint8List _randomSalt() => Uint8List.fromList([
  for (var i = 0; i < _saltBytes; i++) _rng.nextInt(256),
]);

/// PBKDF2-HMAC-SHA256 (RFC 8018).
Uint8List pbkdf2({
  required List<int> password,
  required List<int> salt,
  required int iterations,
  int keyLength = _keyBytes,
}) {
  final hmac = Hmac(sha256, password);
  const hLen = 32;
  final blocks = (keyLength + hLen - 1) ~/ hLen;
  final out = BytesBuilder();
  for (var block = 1; block <= blocks; block++) {
    final blockIndex = Uint8List(4)
      ..[0] = (block >> 24) & 0xff
      ..[1] = (block >> 16) & 0xff
      ..[2] = (block >> 8) & 0xff
      ..[3] = block & 0xff;
    var u = Uint8List.fromList(hmac.convert([...salt, ...blockIndex]).bytes);
    final acc = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = Uint8List.fromList(hmac.convert(u).bytes);
      for (var j = 0; j < hLen; j++) {
        acc[j] ^= u[j];
      }
    }
    out.add(acc);
  }
  return Uint8List.fromList(out.takeBytes().sublist(0, keyLength));
}

/// مغلَّفٌ جديد بملحٍ عشوائي — بنفس صيغة التطبيق تماماً.
String hashSecret(String secret, {int iterations = kPbkdf2Iterations}) {
  final salt = _randomSalt();
  final key = pbkdf2(
    password: utf8.encode(secret),
    salt: salt,
    iterations: iterations,
  );
  return '$_algoTag\$$_prfTag\$$iterations\$'
      '${base64.encode(salt)}\$${base64.encode(key)}';
}

/// أبجديةُ رمز الاسترداد نفسها في التطبيق: بلا 0/O/1/I/L الملتبِسة — فيُقرأ
/// على الهاتف بلا خطأ (سيُتلى صوتاً في الغالب).
const String _codeAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

/// رمزٌ مقروء: أربعُ مجموعاتٍ من أربعة محارف — `7K4M-9QRT-2FWX-H3PN`.
String generateRecoveryCode([Random? rng]) {
  final r = rng ?? Random.secure();
  final groups = <String>[];
  for (var g = 0; g < 4; g++) {
    final b = StringBuffer();
    for (var i = 0; i < 4; i++) {
      b.write(_codeAlphabet[r.nextInt(_codeAlphabet.length)]);
    }
    groups.add(b.toString());
  }
  return groups.join('-');
}

/// تطبيعُ الرمز قبل تجزئته — كما يفعل التطبيق عند التحقق: أحرفٌ كبيرة
/// وإسقاطُ ما ليس حرفاً أو رقماً. بلا هذا التطبيع يفشل التحقق لأن المستخدم
/// يُدخل الرمز بشُرَطٍ أو بأحرفٍ صغيرة.
String normalizeCode(String raw) =>
    raw.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '');

/// كلمةُ مرورٍ مؤقتة مقروءة (حين لا يريد المسؤول اختيارَ واحدة بنفسه).
String generateTempPassword([Random? rng]) {
  final r = rng ?? Random.secure();
  final b = StringBuffer();
  for (var i = 0; i < 10; i++) {
    b.write(_codeAlphabet[r.nextInt(_codeAlphabet.length)]);
  }
  return b.toString();
}
