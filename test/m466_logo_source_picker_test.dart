import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/core/widgets/logo_source_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('اختيار صورة PNG/JPG يتحول إلى PNG صالح للطباعة ويرفض الباقي', () {
    final bytes = Uint8List.fromList(
      File('assets/icon/icon-512.png').readAsBytesSync(),
    );
    final png = logoDataUrlFromPick(('clinic.png', bytes));
    expect(png, startsWith('data:image/png;base64,'));
    final jpg = logoDataUrlFromPick(('clinic.jpeg', bytes));
    expect(jpg, startsWith('data:image/png;base64,'));
    expect(logoDataUrlFromPick(('clinic.svg', bytes)), isNull);
    expect(logoDataUrlFromPick(('clinic.png', Uint8List(0))), isNull);
    expect(
      logoDataUrlFromPick(('clinic.jpg', Uint8List.fromList([1, 2, 3]))),
      isNull,
    );
  });

  testWidgets('على الهاتف يعرض اختيار المعرض ومدير الملفات', (tester) async {
    final bytes = Uint8List.fromList(
      File('assets/icon/icon-512.png').readAsBytesSync(),
    );
    final selected = <String?>[];
    var galleryCalls = 0;
    var fileCalls = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          logoGalleryPickProvider.overrideWithValue(() async {
            galleryCalls++;
            return ('gallery.png', bytes);
          }),
          logoFilePickProvider.overrideWithValue(() async {
            fileCalls++;
            return ('files.png', bytes);
          }),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Consumer(
                builder: (context, ref, _) => ElevatedButton(
                  key: const Key('choose-logo'),
                  onPressed: () async {
                    final picked = await chooseLogoImage(context, ref);
                    selected.add(picked?.$1);
                  },
                  child: const Text('اختيار'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('choose-logo')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('logo-source-gallery')), findsOneWidget);
    expect(find.byKey(const Key('logo-source-files')), findsOneWidget);
    await tester.tap(find.byKey(const Key('logo-source-gallery')));
    await tester.pumpAndSettle();
    expect(selected.last, 'gallery.png');
    expect(galleryCalls, 1);
    expect(fileCalls, 0);

    await tester.tap(find.byKey(const Key('choose-logo')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('logo-source-files')));
    await tester.pumpAndSettle();
    expect(selected.last, 'files.png');
    expect(galleryCalls, 1);
    expect(fileCalls, 1);
  });
}
