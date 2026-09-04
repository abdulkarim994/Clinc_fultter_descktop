/// م352 — **نموذجُ مستكشف الأشعة — دوالٌ نقيّةٌ فوق الإعدادات**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «أضف وظيفةً لهذا (حصة التخزين وصور الأشعة): الدخولُ على كامل صور الأشعة
/// لهذا الحساب — مجلداتٌ أنيقةٌ مرتّبة (المجلد باسم ملف المريض) شبيهةٌ
/// بويندوز 11 … قائمةٌ أو مصغّرات، والقائمةُ تعطي تفاصيلَ مثل الويندوز تماماً
/// … الحذفُ الحقيقيُّ من داخل النافذة مع شريطٍ للمساحة … حذفُ المجلد كاملاً
/// أو مشاركتُه zip».
///
/// ## مصدرُ الحقيقة (لا جدولَ جديد)
///
/// * `config.patientXrays[سطل] = [مفاتيح]` — السطلُ «اسم|أرقام الهاتف» للهوية،
///   أو الاسمُ وحدَه للصور القديمة (`xrayGalleryKey`). **مجلدٌ لكلِّ سطل**:
///   سميّان بهاتفَين مختلفَين مجلدان مستقلّان — كما يفصلهما التطبيقُ أصلاً.
/// * `config.xrayMeta[مفتاح] = {name, createdAt, clinic}` — الاسمُ والتاريخُ.
/// * الحجمُ من `StorageMeter.sizeOf` (صفرٌ = غيرُ معروفٍ لصورةٍ قديمة).
///
/// كلُّ ما هنا نقيٌّ (لا Riverpod ولا ملفات) كي يُختبر وحدَه بلا واجهة.
library;

import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'xray_store.dart' show xrayMetaFor;

typedef JMap = Map<String, Object?>;

/// صورةٌ واحدة كما يراها المستكشف.
class XrayItem {
  const XrayItem({
    required this.key,
    required this.name,
    required this.createdAt,
    required this.clinic,
    required this.bytes,
  });

  final String key;
  final String name;

  /// مللي ثانية منذ الحقبة — صفرٌ حين لا تاريخ (صورةٌ قديمةٌ جداً).
  final int createdAt;
  final String clinic;

  /// بايتات (صفرٌ = غيرُ معروف).
  final int bytes;

  String get displayName => name.trim().isEmpty ? 'أشعة' : name.trim();
}

/// مجلدُ مريضٍ (سطلٌ واحد).
class XrayFolder {
  const XrayFolder({
    required this.bucket,
    required this.name,
    required this.phone,
    required this.items,
  });

  final String bucket;
  final String name;

  /// أرقامُ الهاتف من السطل الهوياتي — فارغةٌ للسطل القديم (بالاسم وحدَه).
  final String phone;
  final List<XrayItem> items;

  int get count => items.length;
  int get bytes => items.fold(0, (a, b) => a + b.bytes);

  /// أحدثُ صورة (مللي) — صفرٌ حين لا تواريخ.
  int get latestTs => items.fold(0, (a, b) => b.createdAt > a ? b.createdAt : a);

  /// كم صورةً بلا حجمٍ معروف (تُعرض «تقديري»).
  int get unsized => items.where((i) => i.bytes <= 0).length;

  String get title => name.trim().isEmpty ? '(بلا اسم)' : name.trim();
  String get subtitle => phone.isEmpty ? 'بلا هاتف' : phone;

  XrayFolder copyWith({List<XrayItem>? items}) => XrayFolder(
        bucket: bucket,
        name: name,
        phone: phone,
        items: items ?? this.items,
      );
}

enum XraySort { newest, name, size, count }

enum XrayView { grid, list }

/// يفصل السطلَ إلى (اسم، هاتف): «اسم|123» ⇒ (اسم، 123)؛ «اسم» ⇒ (اسم، '').
(String, String) splitBucket(String bucket) {
  final i = bucket.indexOf('|');
  if (i < 0) return (bucket.trim(), '');
  return (bucket.substring(0, i).trim(), bucket.substring(i + 1).trim());
}

/// يبني المجلداتَ من الإعدادات. السطلُ الخالي لا يُعرض (لا مجلداتَ فارغة).
List<XrayFolder> buildXrayFolders(JMap cfg, int Function(String key) sizeOf) {
  final px = cfg['patientXrays'];
  if (px is! Map) return const [];
  final out = <XrayFolder>[];
  for (final e in px.entries) {
    final bucket = '${e.key}'.trim();
    final raw = e.value;
    if (bucket.isEmpty || raw is! List) continue;
    final seen = <String>{};
    final items = <XrayItem>[];
    for (final k in raw) {
      if (k is! String || k.isEmpty || !seen.add(k)) continue;
      final meta = xrayMetaFor(cfg, k);
      final ts = meta['createdAt'];
      items.add(XrayItem(
        key: k,
        name: '${meta['name'] ?? ''}',
        createdAt: ts is num ? ts.toInt() : 0,
        clinic: '${meta['clinic'] ?? ''}',
        bytes: sizeOf(k),
      ));
    }
    if (items.isEmpty) continue;
    items.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final (name, phone) = splitBucket(bucket);
    out.add(XrayFolder(bucket: bucket, name: name, phone: phone, items: items));
  }
  return sortFolders(out, XraySort.newest);
}

/// ترتيبٌ مستقرّ: التعادلُ يُحسم بالاسم ثم السطل (لا يتراقص العرض).
List<XrayFolder> sortFolders(List<XrayFolder> folders, XraySort by) {
  final list = List<XrayFolder>.of(folders);
  int tie(XrayFolder a, XrayFolder b) {
    final c = a.title.compareTo(b.title);
    return c != 0 ? c : a.bucket.compareTo(b.bucket);
  }
  list.sort((a, b) {
    final c = switch (by) {
      XraySort.newest => b.latestTs.compareTo(a.latestTs),
      XraySort.name => a.title.compareTo(b.title),
      XraySort.size => b.bytes.compareTo(a.bytes),
      XraySort.count => b.count.compareTo(a.count),
    };
    return c != 0 ? c : tie(a, b);
  });
  return list;
}

/// بحثٌ بالاسم أو الهاتف (بلا حساسيةٍ للحالة والمسافات).
List<XrayFolder> searchFolders(List<XrayFolder> folders, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return folders;
  return [
    for (final f in folders)
      if (f.title.toLowerCase().contains(q) || f.phone.contains(q)) f,
  ];
}

/// اسمُ ملفٍ آمنٌ داخل الـzip: `01_اسم-الصورة.jpg` — فريدٌ بالترقيم.
String xrayZipEntryName(XrayItem item, int index) {
  var base = item.displayName.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '-');
  if (base.length > 60) base = base.substring(0, 60);
  final n = (index + 1).toString().padLeft(2, '0');
  return '${n}_$base.jpg';
}

/// اسمُ مجلدٍ آمنٌ للملف المضغوط.
String xrayZipFileName(XrayFolder f) => xrayZipFileNameFor(f.title, f.phone);

/// م354 — نفسُه من (عنوان، هاتف) — لعقد الشجرة التي لا تحمل قائمةَ الصور.
String xrayZipFileNameFor(String title, String phone) {
  final base = title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '-');
  final ph = phone.isEmpty ? '' : '-$phone';
  return 'اشعة-$base$ph.zip';
}

/// م354 — السطلُ الذي يحوي [key] فعلاً في الإعدادات ⇒ (اسم، هاتف)، أو `null`.
///
/// لماذا: `patient_id` يحمل الهاتفَ مطبَّعاً (`911`) بينما سطلُ الإعدادات يحمل
/// أرقامَه كما كُتبت (`0911`) — فدلالةُ الحذف المشتركة تحتاج السطلَ الحقيقيَّ
/// كي لا تبقى صورةٌ شبحيةٌ في ملف المريض. مسحٌ خطيٌّ **عند الحذف فقط**.
(String name, String phone)? xrayBucketOfKey(JMap cfg, String key) {
  final px = cfg['patientXrays'];
  if (px is! Map) return null;
  for (final e in px.entries) {
    final v = e.value;
    if (v is List && v.contains(key)) return splitBucket('${e.key}');
  }
  return null;
}

/// م354 — عددُ مفاتيح الصور في الإعدادات (لحارس التوافق مع جدول `xrays`):
/// إن زاد على صفوف الجدول فهناك صورٌ قديمةٌ بلا سجلٍّ تظهر من ملف المريض فقط.
int xrayConfigKeyCount(JMap cfg) {
  final px = cfg['patientXrays'];
  if (px is! Map) return 0;
  final seen = <String>{};
  for (final v in px.values) {
    if (v is List) {
      for (final k in v) {
        if (k is String && k.isNotEmpty) seen.add(k);
      }
    }
  }
  return seen.length;
}

/// يبني ملفَ zip من (اسمُ المدخل، بايتات) — يصلح للتشغيل في عزلةٍ (compute).
Uint8List buildXrayZip(List<(String, Uint8List)> files) {
  final archive = Archive();
  for (final (name, bytes) in files) {
    archive.addFile(ArchiveFile.bytes(name, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// تاريخٌ مختصرٌ بصيغة ويندوز `2026-09-04 14:20` — فارغٌ حين لا تاريخ.
String xrayDateLabel(int ms) {
  if (ms <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}
