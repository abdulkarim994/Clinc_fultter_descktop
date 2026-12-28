/// ============================================================================
///  م77 — سجلّ أعطال محلي: كيف يعلم المطوّر أن عيادةً تعطّلت؟
/// ============================================================================
///
///  المشكلة
///  ───────
///  لا يوجد في المشروع أي رصد أعطال — لا Sentry ولا أي قناة تلمترية، ولا
///  `FlutterError.onError`، ولا `runZonedGuarded`. فأي استثناء غير ملتقَط
///  في مسار كتابة **يختفي بلا أثر**: لا المستخدم يعلم، ولا المطوّر. في
///  تطبيق سجلّات طبية هذا أسوأ من العطل نفسه.
///
///  تُحفظ فئة الخطأ وموقعه في الشيفرة. تُنقّح السجلات القديمة مجددًا قبل الرفع.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// سقف حجم الملف. عند تجاوزه يُقصّ النصف الأقدم — فلا ينمو بلا حدّ على
/// جهاز عيادة، ويبقى الأحدث (وهو المطلوب عند التشخيص) دائماً.
const int kErrorLogMaxBytes = 64 * 1024;

/// عدد الأسطر المحفوظة من أثر المكدس. الأثر لا يحمل **قيماً** — أسماء دوال
/// وملفات وأرقام أسطر فقط — فهو آمن كاملاً ومفيد جداً.
const int kStackLines = 12;

final RegExp _arabicRun = RegExp(r'[؀-ۿ][؀-ۿ\s]*');
final RegExp _digitsRun = RegExp(r'\d{4,}');
final RegExp _emailLike = RegExp(r'[\w.+-]+@[\w-]+\.[\w.]+');

/// يحجب ما يُرجَّح أنه بيانات مريض من نصّ حرّ.
///
/// المنطق مبنيّ على واقع هذه الشيفرة تحديداً: **المعرّفات إنجليزية
/// والتعليقات والبيانات عربية**. فأي مقطع عربي في رسالة استثناء هو على
/// الأرجح اسم مريض أو ملاحظة سريرية أو اسم خدمة — لا مصطلح تقني. تُحجب
/// كذلك سلاسل الأرقام الطويلة (هواتف، معرّفات) والبُنى الشبيهة بالبريد.
///
/// الحجب متحفّظ عمداً: خسارة بعض السياق التشخيصي أهون بكثير من تسريب اسم
/// مريض إلى ملف قد يُرسَل بالبريد لاحقاً.
///
/// ⚠ الرموز البديلة **بالإنجليزية عمداً** رغم أن الملف كلّه عربي: رمزٌ عربي
/// مثل `<نص>` يقع فريسةَ تمريرة العربية التالية فيُحجَب هو نفسه، فيصير
/// `<بريد>` ← `<<نص>>`. (رُصد بمحاكاة الدالة قبل الاعتماد.)
String redactPhi(String input) => input
    .replaceAll(_emailLike, '<email>')
    .replaceAll(_arabicRun, '<text>')
    .replaceAll(_digitsRun, '<num>');

// Never persist arbitrary values supplied by exception messages, SQL bindings,
// HTTP responses, Flutter diagnostics, paths or free-form legacy log entries.
const _knownContexts = {
  'zone',
  'platform_dispatcher',
  'clinic-permission-cleanup',
  'account-wipe',
  'account-wipe:resume',
  'wipe-xray-images',
  'logout:service',
  'logout:factory-reset',
  'cloud-boot:session-store',
  'cloud-boot:supabase-sdk',
  'session-store:read',
  'session-store:migrate',
  'session-store:write',
  'session-store:delete',
  'db-boot:threw',
  'db-boot:migrated',
  'sync:merge-page',
  'sync:recovery-reset',
  'record_saver:archive_follow_up',
  'add_record:committed_follow_up',
  'add_record:committed_ui',
  'add_record:_save',
  'google-native:fallback',
  'settings:select_thermal_printer',
  'money_snapshot_upload',
  'money_snapshot_uploader',
  'money_snapshot_upload:skipped',
  'money_servercalc:parity',
  'money_servercalc:verify',
  'money_servercalc:fetch',
  'factory-reset:session',
  'factory-reset:key',
  'factory-reset:key-invariant',
  'factory-reset:clear-tables',
};

String diagnosticContext(String? value) {
  if (_knownContexts.contains(value)) return value!;
  for (final category in ['flutter', 'db-boot', 'uid', 'session-store']) {
    if (value == category || value?.startsWith('$category:') == true) {
      return category;
    }
  }
  return '-';
}

String diagnosticType(String value) {
  return RegExp(r'^_?[A-Za-z]{1,64}(?:Exception|Error)$').hasMatch(value) ||
          const {'Exception', '_Exception', 'Error'}.contains(value)
      ? value
      : 'Error';
}

String diagnosticMessage(String input) {
  final lower = input.toLowerCase();
  for (final message in const [
    'database is locked',
    'database is busy',
    'no such column',
    'no such table',
    'database disk image is malformed',
    'disk i/o error',
    'database or disk is full',
    'unique constraint failed',
    'foreign key constraint failed',
    'read timeout',
    'connection refused',
    'connection reset',
    'failed host lookup',
    'permission denied',
  ]) {
    if (lower.contains(message)) return message;
  }
  final kinds = <String>[
    if (_emailLike.hasMatch(input) || input.contains('<email>')) '<email>',
    if (_digitsRun.hasMatch(input) || input.contains('<num>')) '<num>',
    if (_arabicRun.hasMatch(input) || input.contains('<text>')) '<text>',
  ];
  return kinds.isEmpty ? '<redacted>' : kinds.join(' ');
}

// Keep only Dart source locations. No frame arguments, directories or URLs.
final _frame = RegExp(
  r'^#\d+\s+.*\((?:package:|dart:|file:)[^?\r\n]*[/\\]([A-Za-z0-9_]+\.dart:\d{1,6}:\d{1,5})\)$',
);
final _location = RegExp(r'^[A-Za-z0-9_]+\.dart:\d{1,6}:\d{1,5}$');

String diagnosticStack(String input) => input
    .split('\n')
    .take(kStackLines)
    .map((line) => line.trim())
    .map(
      (line) =>
          _location.hasMatch(line) ? line : _frame.firstMatch(line)?.group(1),
    )
    .whereType<String>()
    .join('\n');

/// وجهة الكتابة — تُضبط مرة عند الإقلاع بعد معرفة مجلد البيانات.
String? _dir;

void initErrorLog(String dbDir) => _dir = dbDir;

/// للاختبارات: إيقاف الكتابة على القرص.
void disposeErrorLog() => _dir = null;

File? errorLogFile(String dbDir) => File(p.join(dbDir, 'errors.log'));

/// عدّاد داخل التشغيل الواحد — تقرؤه الواجهة بلا لمس القرص.
int errorsThisRun = 0;

/// آخر نوع عطل — للعرض المختصر.
String? lastErrorType;

/// يسجّل عطلاً. **لا يرمي أبداً**: سجلٌّ يُسقط التطبيق أسوأ من لا سجلّ.
void recordError(Object error, StackTrace? stack, {String? context}) {
  errorsThisRun += 1;
  lastErrorType = error.runtimeType.toString();

  final dir = _dir;
  if (dir == null) return; // قبل الإقلاع أو في الاختبارات

  try {
    final buf = StringBuffer()
      ..writeln('── ${DateTime.now().toIso8601String()} ──')
      ..writeln('type   : ${diagnosticType(error.runtimeType.toString())}')
      ..writeln('context: ${diagnosticContext(context)}')
      ..writeln('message: ${diagnosticMessage(error.toString())}');
    if (stack != null) {
      final lines = diagnosticStack(stack.toString()).split('\n');
      for (final l in lines.take(kStackLines)) {
        if (l.trim().isNotEmpty) buf.writeln('  $l');
      }
    }
    buf.writeln();

    final f = errorLogFile(dir)!;
    f.writeAsStringSync(
      buf.toString(),
      mode: FileMode.append,
      flush: false,
      encoding: utf8,
    );
    _trimIfLarge(f);
  } catch (_) {
    // القرص ممتلئ أو المسار غير قابل للكتابة — لا شيء نفعله، ولا نُسقط.
  }
}

void _trimIfLarge(File f) {
  try {
    if (f.lengthSync() <= kErrorLogMaxBytes) return;
    final text = f.readAsStringSync(encoding: utf8);
    // نُبقي النصف الأحدث ونبدأ من أول فاصل سجلّ كامل كي لا يبقى نصف قيد.
    final half = text.substring(text.length ~/ 2);
    final cut = half.indexOf('── ');
    f.writeAsStringSync(
      cut >= 0 ? half.substring(cut) : half,
      flush: false,
      encoding: utf8,
    );
  } catch (_) {
    /* أفضل جهد */
  }
}
