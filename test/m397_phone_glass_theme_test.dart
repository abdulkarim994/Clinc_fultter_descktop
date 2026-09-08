/// M397: executable regressions for the opt-in phone palette. No source-text
/// assertions: exercise the production provider, DentalApp, SettingsScreen,
/// inherited theme, Navigator/overlays, GlassPanel and ShinyFab.
library;

import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/core/theme/phone_glass_theme.dart';
import 'package:dental_clinic_flutter/core/widgets/shiny_fab.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/settings/settings_screen.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart';

const _probeKey = Key('m397-probe');
const _fieldKey = Key('m397-field');

ProviderContainer _container({String? preference, bool dark = false}) {
  final dir = Directory.systemTemp.createTempSync('m397_');
  addTearDown(() => dir.deleteSync(recursive: true));
  final c = ProviderContainer(
    overrides: [dbDirProvider.overrideWithValue(dir.path), staffAdminSession()],
  );
  addTearDown(c.dispose);
  final db = c.read(localDbProvider);
  if (preference != null) {
    db.execute('INSERT OR REPLACE INTO metadata(key,value) VALUES (?,?)', [
      'dental_phone_glass',
      preference,
    ]);
  }
  db.execute('INSERT OR REPLACE INTO metadata(key,value) VALUES (?,?)', [
    'dental_theme',
    dark ? 'dark' : 'light',
  ]);
  return c;
}

Future<void> _pumpApp(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(430, 932);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(container: c, child: const DentalApp()),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _tick(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

List<Object> _classicTokens() => [
  BrandColors.darkMode,
  BrandColors.brand900,
  BrandColors.brand700,
  BrandColors.brand600,
  BrandColors.brand,
  BrandColors.gold,
  BrandColors.goldLight,
  BrandColors.goldDark,
  BrandColors.paperLight,
  BrandColors.paperDark,
  BrandColors.surfaceLight,
  BrandColors.surfaceDark,
  BrandColors.surface2Light,
  BrandColors.surface2Dark,
  BrandColors.inkLight,
  BrandColors.inkDark,
  BrandColors.paper,
  BrandColors.surface,
  BrandColors.surface2,
  BrandColors.ink,
  BrandColors.inkInverse,
  BrandColors.mut,
  BrandColors.mut2,
  BrandColors.faint,
  BrandColors.faint2,
  BrandColors.line,
  BrandColors.strong,
  BrandColors.brandText,
  BrandColors.brandIcon,
  BrandColors.green,
  BrandColors.red,
  BrandColors.orange,
  BrandColors.brandGradient,
];

List<Object> _tokens(GlassColors c) => [
  c.darkMode,
  c.brand900,
  c.brand700,
  c.brand600,
  c.brand,
  c.gold,
  c.goldLight,
  c.goldDark,
  c.paperLight,
  c.paperDark,
  c.surfaceLight,
  c.surfaceDark,
  c.surface2Light,
  c.surface2Dark,
  c.inkLight,
  c.inkDark,
  c.paper,
  c.surface,
  c.surface2,
  c.ink,
  c.inkInverse,
  c.mut,
  c.mut2,
  c.faint,
  c.faint2,
  c.line,
  c.strong,
  c.brandText,
  c.brandIcon,
  c.green,
  c.red,
  c.orange,
  c.brandGradient,
];

class _Probe extends StatefulWidget {
  const _Probe({super.key});
  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  final controller = TextEditingController();
  int taps = 0;
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        Text(
          'probe',
          key: _probeKey,
          style: TextStyle(color: GlassColors.of(context).ink),
        ),
        TextField(key: _fieldKey, controller: controller),
        TextButton(
          onPressed: () => setState(() => taps++),
          child: Text('count:$taps'),
        ),
      ],
    ),
  );
}

// Intentionally no GlobalKey: reparenting must not rescue this local State.
class _PanelProbe extends StatefulWidget {
  const _PanelProbe();

  @override
  State<_PanelProbe> createState() => _PanelProbeState();
}

class _PanelProbeState extends State<_PanelProbe> {
  final controller = TextEditingController();
  final focusNode = FocusNode();
  int taps = 0;
  bool disposed = false;

  @override
  void dispose() {
    disposed = true;
    controller.dispose();
    focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Form(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton(
          onPressed: () => setState(() => taps++),
          child: Text('panel count:$taps'),
        ),
        TextFormField(
          key: _fieldKey,
          controller: controller,
          focusNode: focusNode,
          validator: (value) => value == 'valid' ? null : 'panel invalid',
        ),
      ],
    ),
  );
}

void _testWidgets(String name, WidgetTesterCallback body) {
  testWidgets(name, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      debugForceDesktopUi = null;
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    debugForceDesktopUi = null;
    BrandColors.darkMode = false;
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    debugForceDesktopUi = null;
    BrandColors.darkMode = false;
  });

  group('M397 preference', () {
    for (final value in <String?>[
      null,
      '',
      'false',
      'classic',
      'TRUE',
      '1',
      '{broken}',
      ' glass ',
    ]) {
      test('missing/invalid "$value" stays classic', () {
        final c = _container(preference: value);
        expect(c.read(phoneGlassProvider), isFalse);
        expect(c.read(themeModeProvider), 'light');
      });
    }
    for (final value in ['true', 'glass']) {
      test('explicit "$value" opts in without changing classic preference', () {
        final c = _container(preference: value, dark: true);
        expect(c.read(phoneGlassProvider), isTrue);
        expect(c.read(themeModeProvider), 'dark');
      });
    }
  });

  group('M397 platform gate in real DentalApp', () {
    for (final platform in [
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.macOS,
    ]) {
      _testWidgets('$platform defaults classic; opt-in only on a phone', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final c = _container();
        await _pumpApp(tester, c);
        final initial = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(initial.theme!.extension<GlassColors>(), isNull);
        expect(initial.theme!.colorScheme.primary, BrandColors.brand600);
        c.read(phoneGlassProvider.notifier).state = true;
        await _tick(tester);
        final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
        final phone =
            platform == TargetPlatform.android ||
            platform == TargetPlatform.iOS;
        final context = tester.element(find.byType(Navigator).first);
        expect(GlassColors.active(context), phone);
        expect(app.theme!.extension<GlassColors>() != null, phone);
        expect(
          app.theme!.colorScheme.primary,
          phone ? const Color(0xFF285DDA) : BrandColors.brand600,
        );
        // The 430px viewport must not turn a desktop into an eligible phone.
        expect(phoneGlassAllowed, phone);
        if (!phone) {
          final classic = buildAppTheme();
          expect(GlassColors.theme(classic), same(classic));
        }
        // Flutter synthesizes Android navigation-bar fields only on Android;
        // iOS and desktop latestStyle intentionally omit those fields.
        expect(SystemChrome.latestStyle!.statusBarBrightness, Brightness.dark);
        expect(
          SystemChrome.latestStyle!.statusBarIconBrightness,
          Brightness.light,
        );
        if (platform == TargetPlatform.android) {
          expect(SystemChrome.latestStyle, GlassColors.systemUiStyle);
        }
        final rootRegion = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find
              .ancestor(
                of: find.byType(GlassBackdrop).first,
                matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
              )
              .first,
        );
        expect(
          rootRegion.value,
          phone ? GlassColors.systemUiStyle : kDentalSystemUiStyle,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
    _testWidgets('debug forced desktop rejects a persisted opt-in on Android', (
      tester,
    ) async {
      debugForceDesktopUi = true;
      final c = _container(preference: 'true');
      final classic = buildAppTheme();
      expect(identical(GlassColors.theme(classic), classic), isTrue);
      await _pumpApp(tester, c);
      final ctx = tester.element(find.byType(Navigator).first);
      expect(c.read(phoneGlassProvider), isTrue);
      expect(GlassColors.active(ctx), isFalse);
      expect(_tokens(GlassColors.of(ctx)), _classicTokens());
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  for (final dark in [false, true]) {
    _testWidgets('M397 scope is local and reversible, classic dark=$dark', (
      tester,
    ) async {
      BrandColors.darkMode = dark;
      final before = _classicTokens();
      final classic = buildAppTheme(dark: dark);
      final glass = GlassColors.theme(classic);
      BuildContext? outer;
      BuildContext? inner;
      Widget tree(ThemeData nested) => MaterialApp(
        theme: classic,
        home: Builder(
          builder: (context) {
            outer = context;
            return Theme(
              data: nested,
              child: Builder(
                builder: (context) {
                  inner = context;
                  return const GlassBackdrop(
                    child: SizedBox(width: 100, height: 100),
                  );
                },
              ),
            );
          },
        ),
      );
      await tester.pumpWidget(tree(glass));
      expect(GlassColors.active(outer!), isFalse);
      expect(_tokens(GlassColors.of(outer!)), before);
      expect(GlassColors.active(inner!), isTrue);
      expect(GlassColors.of(inner!).paper, const Color(0xFF06152F));
      expect(GlassColors.of(inner!).ink, Colors.white);
      expect(
        _classicTokens(),
        before,
        reason: 'glass cannot mutate global classic tokens',
      );
      expect(classic.extension<GlassColors>(), isNull);
      await tester.pumpWidget(tree(classic));
      await _tick(tester);
      expect(GlassColors.active(inner!), isFalse);
      expect(_tokens(GlassColors.of(inner!)), before);
      final box = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(GlassBackdrop),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      expect((box.decoration as BoxDecoration).gradient, isNull);
    });

    _testWidgets(
      'M397 live switching preserves Navigator route and form; dark=$dark',
      (tester) async {
        final c = _container(dark: dark);
        await _pumpApp(tester, c);
        final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
        final key = GlobalKey<_ProbeState>();
        nav.push(MaterialPageRoute<void>(builder: (_) => _Probe(key: key)));
        await _tick(tester);
        await tester.enterText(find.byKey(_fieldKey), 'unsaved clinical draft');
        await tester.tap(find.text('count:0'));
        await tester.pump();
        final state = key.currentState!;
        final route = ModalRoute.of(state.context);
        final classic = _classicTokens();
        for (final enabled in [true, false, true, false]) {
          c.read(phoneGlassProvider.notifier).state = enabled;
          await _tick(tester);
          expect(
            tester.state<NavigatorState>(find.byType(Navigator).first),
            same(nav),
          );
          expect(key.currentState, same(state));
          expect(ModalRoute.of(state.context), same(route));
          expect(nav.canPop(), isTrue);
          expect(state.controller.text, 'unsaved clinical draft');
          expect(state.taps, 1);
          expect(GlassColors.active(state.context), enabled);
          expect(
            tester
                .widget<MaterialApp>(find.byType(MaterialApp))
                .themeAnimationDuration,
            Duration.zero,
            reason: 'both directions avoid incompatible palette interpolation',
          );
          expect(
            SystemChrome.latestStyle,
            enabled ? GlassColors.systemUiStyle : kDentalSystemUiStyle,
          );
          expect(c.read(themeModeProvider), dark ? 'dark' : 'light');
          expect(_classicTokens(), classic);
          if (!enabled) expect(_tokens(GlassColors.of(state.context)), classic);
        }
        nav.pop();
        await _tick(tester);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  _testWidgets('M397 dialogs and root OverlayEntry inherit the app palette', (
    tester,
  ) async {
    final c = _container(preference: 'true');
    await _pumpApp(tester, c);
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    BuildContext? overlayContext;
    final entry = OverlayEntry(
      builder: (context) {
        overlayContext = context;
        return const Positioned(top: 2, left: 2, child: Text('root overlay'));
      },
    );
    nav.overlay!.insert(entry);
    await tester.pump();
    expect(GlassColors.active(overlayContext!), isTrue);
    expect(
      Theme.of(overlayContext!).colorScheme.surface,
      const Color(0xFF112A50),
    );
    BuildContext? dialogContext;
    showDialog<void>(
      context: overlayContext!,
      useRootNavigator: true,
      builder: (context) {
        dialogContext = context;
        return const AlertDialog(
          title: Text('test dialog'),
          content: TextField(),
        );
      },
    );
    await _tick(tester);
    expect(GlassColors.active(dialogContext!), isTrue);
    expect(
      Theme.of(dialogContext!).dialogTheme.backgroundColor,
      const Color(0xFF112A50),
    );
    expect(Theme.of(dialogContext!).inputDecorationTheme.filled, isTrue);
    nav.pop();
    await _tick(tester);
    c.read(phoneGlassProvider.notifier).state = false;
    await _tick(tester);
    expect(GlassColors.active(overlayContext!), isFalse);
    expect(_tokens(GlassColors.of(overlayContext!)), _classicTokens());
    entry.remove();
    entry.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _testWidgets(
    'M397 system bar and appbar style has blue navigation and white icons',
    (tester) async {
      final style = GlassColors.systemUiStyle;
      expect(style.statusBarColor, Colors.transparent);
      expect(style.statusBarIconBrightness, Brightness.light);
      expect(style.statusBarBrightness, Brightness.dark);
      expect(style.systemNavigationBarColor, const Color(0xFF06152F));
      expect(style.systemNavigationBarIconBrightness, Brightness.light);
      expect(
        GlassColors.theme(buildAppTheme()).appBarTheme.systemOverlayStyle,
        style,
      );
      expect(
        kDentalSystemUiStyle.systemNavigationBarColor,
        BrandColors.brand900,
      );
    },
  );

  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.macOS,
  ]) {
    _testWidgets(
      'M397 SettingsScreen toggle persistence and eligibility $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        final c = _container(dark: true);
        await _pumpApp(tester, c);
        final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
        nav.push(
          MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
        );
        await _tick(tester);
        final scroll = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .last;
        await tester.scrollUntilVisible(
          find.byKey(const Key('group-theme')),
          250,
          scrollable: scroll,
        );
        await tester.tap(find.byKey(const Key('group-theme')));
        await _tick(tester);
        final toggle = find.byKey(const Key('set-phone-glass-theme'));
        final phone =
            platform == TargetPlatform.android ||
            platform == TargetPlatform.iOS;
        if (phone) {
          expect(toggle, findsOneWidget);
          await tester.ensureVisible(toggle);
          await tester.tap(toggle);
          await _tick(tester);
          expect(c.read(phoneGlassProvider), isTrue);
          expect(
            c.read(localDbProvider).queryFirst(
              'SELECT value FROM metadata WHERE key = ?',
              ['dental_phone_glass'],
            )?['value'],
            'true',
          );
          expect(c.read(themeModeProvider), 'dark');
          expect(
            c.read(localDbProvider).queryFirst(
              'SELECT value FROM metadata WHERE key = ?',
              ['dental_theme'],
            )?['value'],
            'dark',
          );
          c.invalidate(phoneGlassProvider);
          expect(
            c.read(phoneGlassProvider),
            isTrue,
            reason: 'recreated provider reads persisted opt-in',
          );
          await _tick(tester);
          await tester.tap(toggle);
          await _tick(tester);
          expect(c.read(phoneGlassProvider), isFalse);
          expect(
            c.read(localDbProvider).queryFirst(
              'SELECT value FROM metadata WHERE key = ?',
              ['dental_phone_glass'],
            )?['value'],
            'false',
          );
          c.invalidate(phoneGlassProvider);
          expect(c.read(phoneGlassProvider), isFalse);
        } else {
          expect(toggle, findsNothing);
          expect(c.read(phoneGlassProvider), isFalse);
        }
        nav.pop();
        await _tick(tester);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  _testWidgets('M397 DentalApp respects reduced-motion theme transitions', (
    tester,
  ) async {
    final c = _container();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: DentalApp(),
        ),
      ),
    );
    await _tick(tester);
    expect(
      tester
          .widget<MaterialApp>(find.byType(MaterialApp))
          .themeAnimationDuration,
      Duration.zero,
    );
    c.read(phoneGlassProvider.notifier).state = true;
    await _tick(tester);
    expect(
      tester
          .widget<MaterialApp>(find.byType(MaterialApp))
          .themeAnimationDuration,
      Duration.zero,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  group('M397 bounded GlassPanel', () {
    Future<void> panel(
      WidgetTester tester, {
      bool glass = true,
      bool highContrast = false,
      bool disableAnimations = false,
      bool bare = false,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: glass ? GlassColors.theme(buildAppTheme()) : buildAppTheme(),
          home: MediaQuery(
            data: MediaQueryData(
              highContrast: highContrast,
              disableAnimations: disableAnimations,
            ),
            child: Center(
              child: SizedBox(
                width: 180,
                height: 90,
                child: bare
                    ? const Text('panel child')
                    : const GlassPanel(
                        padding: EdgeInsets.all(8),
                        borderRadius: BorderRadius.all(Radius.circular(12)),
                        child: Text('panel child'),
                      ),
              ),
            ),
          ),
        ),
      );
    }

    _testWidgets('blur is 8px, clipped to card bounds, not screen', (
      tester,
    ) async {
      await panel(tester);
      final filterFinder = find.descendant(
        of: find.byType(GlassPanel),
        matching: find.byType(BackdropFilter),
      );
      expect(filterFinder, findsOneWidget);
      final filter = tester.widget<BackdropFilter>(filterFinder);
      expect(filter.filter, ImageFilter.blur(sigmaX: 8, sigmaY: 8));
      expect(filter.enabled, isTrue);
      final clipFinder = find.ancestor(
        of: filterFinder,
        matching: find.byType(ClipRRect),
      );
      expect(clipFinder, findsOneWidget);
      final clip = tester.widget<ClipRRect>(clipFinder);
      expect(clip.borderRadius, BorderRadius.circular(12));
      expect(clip.clipBehavior, isNot(Clip.none));
      expect(tester.getSize(filterFinder), const Size(180, 90));
      expect(tester.getRect(clipFinder), tester.getRect(filterFinder));
      final box = tester.widget<DecoratedBox>(
        find
            .descendant(of: filterFinder, matching: find.byType(DecoratedBox))
            .first,
      );
      expect((box.decoration as BoxDecoration).color!.a, closeTo(.86, .01));
    });
    for (final reason in ['high contrast', 'reduced motion']) {
      _testWidgets('$reason removes blur and uses opaque surface', (
        tester,
      ) async {
        await panel(
          tester,
          highContrast: reason == 'high contrast',
          disableAnimations: reason == 'reduced motion',
        );
        expect(find.byType(BackdropFilter), findsOneWidget);
        expect(
          tester.widget<BackdropFilter>(find.byType(BackdropFilter)).enabled,
          isFalse,
        );
        final box = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byType(GlassPanel),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        expect(
          (box.decoration as BoxDecoration).color,
          const Color(0xFF112A50),
        );
        expect(find.text('panel child'), findsOneWidget);
      });
    }
    _testWidgets(
      'classic paints nothing, disables blur/clip and ignores padding',
      (tester) async {
        await panel(tester, glass: false);
        Finder wrapper(Type type) => find.descendant(
          of: find.byType(GlassPanel),
          matching: find.byType(type),
        );
        expect(
          tester.widget<BackdropFilter>(wrapper(BackdropFilter)).enabled,
          isFalse,
        );
        expect(
          tester.widget<ClipRRect>(wrapper(ClipRRect)).clipBehavior,
          Clip.none,
        );
        expect(
          tester.widget<Padding>(wrapper(Padding)).padding,
          EdgeInsets.zero,
        );
        expect(
          tester.widget<DecoratedBox>(wrapper(DecoratedBox)).decoration,
          const BoxDecoration(),
        );
        expect(find.text('panel child'), findsOneWidget);
        final childRect = tester.getRect(find.text('panel child'));
        final paragraphRect = tester.getRect(find.byType(RichText));
        await panel(tester, glass: false, bare: true);
        expect(tester.getRect(find.text('panel child')), childRect);
        expect(tester.getRect(find.byType(RichText)), paragraphRect);
      },
    );

    for (final reason in ['high contrast', 'reduced motion']) {
      _testWidgets(
        'local state, focus and validation survive off-on-$reason-off',
        (tester) async {
          final classic = buildAppTheme();
          final glassTheme = GlassColors.theme(classic);
          Widget tree({required bool glass, bool opaque = false}) =>
              MaterialApp(
                theme: classic,
                home: Theme(
                  data: glass ? glassTheme : classic,
                  child: MediaQuery(
                    data: MediaQueryData(
                      highContrast: opaque && reason == 'high contrast',
                      disableAnimations: opaque && reason == 'reduced motion',
                    ),
                    child: const Material(
                      child: Center(
                        child: SizedBox(
                          width: 320,
                          child: GlassPanel(
                            padding: EdgeInsets.all(12),
                            child: _PanelProbe(),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
          await tester.pumpWidget(tree(glass: false));
          await tester.tap(find.text('panel count:0'));
          await tester.tap(find.byKey(_fieldKey));
          await tester.enterText(find.byKey(_fieldKey), 'unfinished');
          final state = tester.state<_PanelProbeState>(
            find.byType(_PanelProbe),
          );
          final controller = state.controller;
          final focusNode = state.focusNode;
          const selection = TextSelection(baseOffset: 1, extentOffset: 4);
          controller.selection = selection;
          final form = tester.state<FormState>(find.byType(Form));
          final field = tester.state<FormFieldState<String>>(
            find.byKey(_fieldKey),
          );
          expect(form.validate(), isFalse);
          await tester.pump();
          expect(find.text('panel invalid'), findsOneWidget);
          expect(focusNode.hasFocus, isTrue);

          final wrappers = <Type, Element>{
            for (final type in [
              ClipRRect,
              BackdropFilter,
              DecoratedBox,
              Padding,
            ])
              type: tester.element(
                find
                    .descendant(
                      of: find.byType(GlassPanel),
                      matching: find.byType(type),
                    )
                    .first,
              ),
          };
          for (final mode in [
            (glass: true, opaque: false),
            (glass: true, opaque: true),
            (glass: false, opaque: false),
          ]) {
            await tester.pumpWidget(
              tree(glass: mode.glass, opaque: mode.opaque),
            );
            await _tick(tester);
            expect(tester.state(find.byType(_PanelProbe)), same(state));
            expect(state.disposed, isFalse);
            expect(state.taps, 1);
            expect(find.text('panel count:1'), findsOneWidget);
            expect(state.controller, same(controller));
            expect(controller.text, 'unfinished');
            expect(controller.selection, selection);
            expect(state.focusNode, same(focusNode));
            expect(focusNode.hasFocus, isTrue);
            expect(tester.state(find.byType(Form)), same(form));
            expect(tester.state(find.byKey(_fieldKey)), same(field));
            expect(field.value, 'unfinished');
            expect(field.hasError, isTrue);
            expect(find.text('panel invalid'), findsOneWidget);
            for (final entry in wrappers.entries) {
              expect(
                tester.element(
                  find
                      .descendant(
                        of: find.byType(GlassPanel),
                        matching: find.byType(entry.key),
                      )
                      .first,
                ),
                same(entry.value),
              );
            }
            expect(
              tester
                  .widget<BackdropFilter>(find.byType(BackdropFilter))
                  .enabled,
              mode.glass && !mode.opaque,
            );
            expect(tester.takeException(), isNull);
          }
          // Still interactive after the complete round trip, not just retained.
          await tester.enterText(find.byKey(_fieldKey), 'valid');
          expect(form.validate(), isTrue);
          await tester.pump();
          expect(find.text('panel invalid'), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
          expect(state.disposed, isTrue);
        },
      );
    }
  });

  for (final flag in ['disableAnimations', 'accessibleNavigation']) {
    _testWidgets('M397 ShinyFab actively stops motion for $flag', (
      tester,
    ) async {
      Widget tree(bool reduce) => MaterialApp(
        theme: GlassColors.theme(buildAppTheme()),
        home: MediaQuery(
          data: MediaQueryData(
            disableAnimations: reduce && flag == 'disableAnimations',
            accessibleNavigation: reduce && flag == 'accessibleNavigation',
          ),
          child: Center(
            child: ShinyFab(tooltip: 'add', onTap: () {}),
          ),
        ),
      );
      await tester.pumpWidget(tree(false));
      final builder = tester.widget<AnimatedBuilder>(
        find
            .descendant(
              of: find.byType(ShinyFab),
              matching: find.byType(AnimatedBuilder),
            )
            .first,
      );
      // Production disables autoplay under Test bindings. Explicitly start the
      // real controller so this test witnesses stop/reset, not an idle default.
      final controller = builder.animation as AnimationController;
      controller.repeat();
      await tester.pump(const Duration(milliseconds: 600));
      expect(controller.isAnimating, isTrue);
      await tester.pumpWidget(tree(true));
      expect(controller.isAnimating, isFalse);
      expect(controller.value, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(controller.value, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
