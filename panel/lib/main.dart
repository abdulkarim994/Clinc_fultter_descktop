/// لوحة تحكم «طب الأسنان الرقمي» — نقطة الدخول.
///
/// الإعداد السحابي يُدفع وقت البناء بنفس أسماء تطبيق العيادة
/// (--dart-define=SUPABASE_URL/SUPABASE_ANON_KEY من tool/cloud.env) —
/// فلا سرّ في الشيفرة، وبناءٌ بلا قيم يعرض شاشة «غير مضبوط» الصادقة
/// بدل الانهيار الغامض.
library;

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'admin_api.dart';
import 'brand.dart';
import 'home_shell.dart';
import 'login_screen.dart';

const _supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const _supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  AdminApi? api;
  if (_supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
    // القيمة publishable فعلاً منذ م84 (بُدّل مفتاح JWT القديم) — البارامتر
    // الحديث أصح دلالياً، واسم متغيّر البيئة بقي كتطبيق العيادة توافقاً.
    await Supabase.initialize(
      url: _supabaseUrl,
      publishableKey: _supabaseAnonKey,
    );
    api = SupabaseAdminApi(Supabase.instance.client);
  }
  runApp(ControlPanelApp(api: api));
}

class ControlPanelApp extends StatelessWidget {
  const ControlPanelApp({super.key, required this.api});

  /// null = بناء بلا إعداد سحابي (تشخيص لا استعمال).
  final AdminApi? api;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'لوحة التحكم',
      debugShowCheckedModeBanner: false,
      theme: Brand.theme(),
      // عربية RTL في كل الشجرة — كتطبيق العيادة.
      builder: (context, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: child ?? const SizedBox.shrink(),
      ),
      home: api == null
          ? const _UnconfiguredScreen()
          : api!.hasSession
          ? HomeShell(api: api!)
          : LoginScreen(api: api!),
    );
  }
}

/// بناءٌ وصل بلا قيم سحابية — رسالة صريحة للمطوّر لا شاشة بيضاء.
class _UnconfiguredScreen extends StatelessWidget {
  const _UnconfiguredScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_rounded,
                key: Key('unconfigured'),
                size: 64,
                color: Brand.mut,
              ),
              const SizedBox(height: 16),
              const Text(
                'بناءٌ بلا إعداد سحابي',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Brand.ink,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'مرّر SUPABASE_URL وSUPABASE_ANON_KEY عبر --dart-define '
                'كما في tool/build_cloud.sh لتطبيق العيادة.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13.5, color: Brand.mut),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
