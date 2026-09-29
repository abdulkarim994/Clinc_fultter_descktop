/// اختيار شعارٍ مدعوم للطباعة: معرض الهاتف أو مدير الملفات.
library;

import 'dart:convert' show base64Encode;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import '../../features/desktop/desktop_gate.dart' show isDesktopUi;

typedef LogoImagePick = Future<(String, Uint8List)?> Function();

Future<(String, Uint8List)?> _pickLogoFile() async {
  const type = XTypeGroup(
    label: 'صور الشعار',
    extensions: ['png', 'jpg', 'jpeg'],
  );
  final file = await openFile(acceptedTypeGroups: const [type]);
  if (file == null) return null;
  return (file.name, await file.readAsBytes());
}

Future<(String, Uint8List)?> _pickLogoGallery() async {
  final file = await ImagePicker().pickImage(
    source: ImageSource.gallery,
    imageQuality: 95,
  );
  if (file == null) return null;
  return (file.name, await file.readAsBytes());
}

final logoFilePickProvider = Provider<LogoImagePick>((ref) => _pickLogoFile);
final logoGalleryPickProvider = Provider<LogoImagePick>(
  (ref) => _pickLogoGallery,
);

/// الهاتف يختار بوضوح بين المعرض ومدير الملفات؛ الكمبيوتر يفتح مدير الملفات.
Future<(String, Uint8List)?> chooseLogoImage(
  BuildContext context,
  WidgetRef ref,
) async {
  if (isDesktopUi(context)) return ref.read(logoFilePickProvider)();
  final fromGallery = await showModalBottomSheet<bool>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            key: const Key('logo-source-gallery'),
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('اختيار من المعرض'),
            onTap: () => Navigator.pop(sheetContext, true),
          ),
          ListTile(
            key: const Key('logo-source-files'),
            leading: const Icon(Icons.folder_open_rounded),
            title: const Text('اختيار من مدير الملفات'),
            onTap: () => Navigator.pop(sheetContext, false),
          ),
        ],
      ),
    ),
  );
  if (fromGallery == null) return null;
  return fromGallery
      ? ref.read(logoGalleryPickProvider)()
      : ref.read(logoFilePickProvider)();
}

/// صور PNG/JPG تتحول إلى PNG موحّد الاتجاه قبل تخزينها؛ فيعرضها PDF
/// والمعاينة دائماً بالترميز نفسه. صيغة غير مدعومة تُرفض بدل حفظ شعارٍ فارغ.
String? logoDataUrlFromPick((String, Uint8List) image) {
  final ext = image.$1.split('.').last.toLowerCase();
  if (ext != 'png' && ext != 'jpg' && ext != 'jpeg') return null;
  if (image.$2.isEmpty) return null;
  try {
    final decoded = img.decodeImage(image.$2);
    if (decoded == null) return null;
    final png = img.encodePng(img.bakeOrientation(decoded));
    return 'data:image/png;base64,${base64Encode(png)}';
  } catch (_) {
    return null;
  }
}
