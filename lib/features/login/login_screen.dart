/// شاشة تسجيل الدخول — **بطاقة بيضاء بعائلة البوابة** (قرار مالك v21):
/// الخلفية كما هي (تدرج الهوية + النقش الذهبي + الهالات)، والبطاقة في
/// الوسط **بيضاء** بنمط شاشتي الترحيب والإعداد حرفياً (زوايا 22 وحد أخضر
/// شعري وظل ناعم) — عائلة واحدة لكل شاشات الدخول. الشعار الذهبي بأيقونة
/// السن، حقول inp البيضاء بتركيز أخضر، زر دخول **أخضر متدرج** فخم
/// (كزر «بدء تجهيز الحساب») بتصغير لمسي وسبنر داخلي، و«إنشاء حساب جديد»
/// كبسولة ذهبية — **بلا أي تغيير في السلوك**.
library;

import '../../core/theme/phone_glass_theme.dart';

import 'dart:async' show Timer;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/auth/auth_contracts.dart'
    show RegisterOutcome, kEmailOtpLength;
import '../../core/widgets/app_toast.dart' show captureAppToast, showAppToast;
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../desktop/widgets/desktop_dialogs.dart' show showDesktopDialog;
import '../../core/theme/app_theme.dart' show BrandColors;

// لوحة الهوية (نفس الشريط/الهيدر).
const _brand600 = Color(0xFF15604A);
const _brand900 = Color(0xFF0A3024);
const _brandDeep = Color(0xFF071E16);
const _gold = Color(0xFFC9A24B);
const _goldDLight = Color(0xFF9C7A2E);

/// م476 — يتكيّف مع الثيم: في الداكن يصير فاتحاً مقروءاً.
/// م476 — حبرُ الحقول والنصوص الثانوية: داكنٌ فاتحاً، فاتحٌ داكناً.
Color get _inkAdaptive => BrandColors.darkMode ? const Color(0xFFEAF3EE) : const Color(0xFF0F2A20);




/// م476 — الذهبيُّ الداكنُ يتكيّف مع الثيم: في الوضع الداكن يصير ذهبياً
/// فاتحاً مقروءاً، لا بنيّاً على خلفية داكنة (كان عيبَ التباين 1.00).
Color get _goldD =>
    BrandColors.darkMode ? const Color(0xFFE8C77A) : _goldDLight;

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  /// م180/د — مبدّل منزلق أعلى البطاقة: يمين «تسجيل الدخول» ويسار
  /// «إنشاء حساب جديد»، بخطٍّ متحرك تحت الخيار النشط (هوية مؤشر
  /// تبويبات م173). يستبدل القسم القابل للطي أسفل الشاشة.
  Widget _authSwitcher() => Container(
    key: const Key('auth-switcher'),
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: (GlassColors.active(context)
          ? GlassColors.of(context).surface2.withValues(alpha: .6)
          : const Color.fromRGBO(20, 80, 59, .05)),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(
        color: (GlassColors.active(context)
            ? GlassColors.of(context).line
            : const Color.fromRGBO(20, 80, 59, .10)),
      ),
    ),
    child: LayoutBuilder(
      builder: (context, box) {
        final w = (box.maxWidth - 8) / 2;
        return SizedBox(
          height: 40,
          child: Stack(
            children: [
              // الخط/الحبة المنزلقة: يمين للدخول ويسار للإنشاء.
              AnimatedAlign(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                alignment: _showRegister
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                child: Container(
                  width: w,
                  height: 40,
                  decoration: BoxDecoration(
                    color: (GlassColors.active(context)
                        ? GlassColors.of(context).surface
                        : (BrandColors.darkMode
                              ? const Color(0xFF0E3328)
                              : Colors.white)),
                    borderRadius: BorderRadius.circular(11),
                    boxShadow: [
                      BoxShadow(
                        color: (GlassColors.active(context)
                            ? GlassColors.of(
                                context,
                              ).brand900.withValues(alpha: .10)
                            : const Color.fromRGBO(10, 48, 36, .10)),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ],
                    border: Border(
                      bottom: BorderSide(
                        color: (GlassColors.active(context)
                            ? GlassColors.of(context).goldDark
                            : _goldD),
                        width: 2.5,
                      ),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  _switchTab(
                    'تسجيل الدخول',
                    !_showRegister,
                    () => setState(() {
                      _showRegister = false;
                      _error = '';
                    }),
                    key: const Key('auth-tab-login'),
                  ),
                  _switchTab(
                    'إنشاء حساب جديد',
                    _showRegister,
                    () => setState(() {
                      _showRegister = true;
                      _error = '';
                    }),
                    key: const Key('auth-tab-register'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  );

  Widget _switchTab(
    String label,
    bool on,
    VoidCallback onTap, {
    required Key key,
  }) => Expanded(
    child: InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Center(
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: on ? FontWeight.w900 : FontWeight.w700,
            color: on
                ? (GlassColors.active(context)
                      ? GlassColors.of(context).brandText
                      : (BrandColors.darkMode
                            ? const Color(0xFFEAF3EE)
                            : const Color(0xFF114A38)))
                : (GlassColors.active(context)
                          ? GlassColors.of(context).ink
                          : (BrandColors.darkMode
                                ? const Color(0xFFEAF3EE)
                                : _inkAdaptive))
                      // م476 — في الداكن نرفع الشفافية لتخطّي حدّ التباين 4.5.
                      .withValues(alpha: BrandColors.darkMode ? .60 : .55),
          ),
        ),
      ),
    ),
  );

  /// م186 — «نسيت كلمة المرور؟» صار تدفقاً كاملاً **داخل التطبيق**:
  /// (١) حوار البريد ⇐ إرسال رمز التحقق، (٢) حوار الرمز + كلمة المرور
  /// الجديدة وتأكيدها ⇐ تحقق واستبدال فوري. (رابط البريد القديم كان
  /// يوجّه لصفحة معطوبة — بلاغ المالك — فزال الاعتماد على المتصفح
  /// نهائياً: يعمل على الهاتف والكمبيوتر سواء.) الخادم لا يفصح عن وجود
  /// البريد من عدمه — فالصياغة محايدة عمداً.
  Future<void> _forgotPassword() async {
    final ctl = TextEditingController(text: _email.text.trim());
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('forgot-dialog'),
          title: const Text(
            'إعادة تعيين كلمة المرور',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'أدخل بريد حسابك وسنرسل لك رمز تحقق مكوَّناً من '
                '$kEmailOtpLength أرقام.',
                style: TextStyle(fontSize: 12.5, height: 1.6),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('forgot-email'),
                controller: ctl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'البريد الإلكتروني',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('forgot-send'),
              onPressed: () => Navigator.pop(dctx, true),
              child: const Text('إرسال الرمز'),
            ),
          ],
        ),
      ),
    );
    final email = ctl.text.trim();
    _dialogCtls.add(ctl);
    if (ok != true || !mounted) return;
    setState(() => _loading = true);
    try {
      await ref.read(authServiceProvider).sendPasswordReset(email);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '';
      });
      showAppToast(context, 'أرسلنا رمز التحقق إلى بريدك إن كان مسجلاً');
      await _resetWithCode(email);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e'.replaceFirst('Exception: ', '');
      });
    }
  }

  /// م242 — حوارُ مصادقةٍ **بتصميمٍ يناسب كلَّ منصّة** (قاعدةُ المالك
  /// 2026-08-28: كلُّ تعديلٍ للهاتف والمكتب معاً، وبتصميمٍ يليق بشاشة كلٍّ
  /// منهما، وبهوية التطبيق نفسِها).
  ///
  /// المكتب يستعمل [showDesktopDialog] — سطحُ الحوار المعتمد في التطبيق
  /// بترويسته وعرضه المضبوط؛ والهاتف يبقى على `AlertDialog`. وكان
  /// حوارُ الاستعادة (م186) يستعمل الحوارَ العاديَّ على المنصّتين، فبدا
  /// على المكتب مربّعاً صغيراً غريباً عن بقية حواراته — وقد وُوئم هنا مع
  /// حوار التسجيل بمصدرٍ واحد كي لا يفترق التوأمان ثانيةً (§17-٣).
  Future<T?> _authDialog<T>({
    required String title,
    required Widget Function(void Function(void Function()) setDialog) content,
    required List<Widget> Function(
      BuildContext dctx,
      void Function(void Function()) setDialog,
    )
    actions,
    Key? key,
  }) {
    Widget body(BuildContext dctx) => StatefulBuilder(
          builder: (dctx, setDialog) => isDesktopUi(context)
              ? Column(
                  key: key,
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    content(setDialog),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        for (final a in actions(dctx, setDialog)) ...[
                          a,
                          const SizedBox(width: 8),
                        ],
                      ],
                    ),
                  ],
                )
              : AlertDialog(
                  key: key,
              title: Text(
                title,
                      style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                ),
              ),
                  content: SingleChildScrollView(child: content(setDialog)),
                  actions: actions(dctx, setDialog),
                ),
        );

    if (isDesktopUi(context)) {
      return showDesktopDialog<T>(
        context,
        title: title,
        width: 460,
        barrierDismissible: false,
        builder: body,
      );
    }
    return showDialog<T>(
      context: context,
      barrierDismissible: false,
      builder: (dctx) =>
          Directionality(textDirection: TextDirection.rtl, child: body(dctx)),
    );
  }

  /// م186 — الخطوة الثانية: الرمز + الكلمة الجديدة وتأكيدها. الخطأ يُعرض
  /// **داخل الحوار** (لا يُغلق) كي يصحح المستخدم الرمز ويعيد مباشرة.
  Future<void> _resetWithCode(String email) async {
    final codeCtl = TextEditingController();
    final passCtl = TextEditingController();
    final confirmCtl = TextEditingController();
    var busy = false;
    String dialogError = '';
    final done = await _authDialog<bool>(
      key: const Key('reset-dialog'),
      title: 'أدخل الرمز وكلمة المرور الجديدة',
      content: (setDialog) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'أرسلنا الرمز إلى $email — تحقق من صندوق الوارد '
            'أو الرسائل غير المرغوبة.',
            style: const TextStyle(fontSize: 12, height: 1.6),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('reset-code'),
            controller: codeCtl,
            keyboardType: TextInputType.number,
            // م242 — كان 6 والخادمُ يولّد 8: تعذّرت كتابةُ الرمز كاملاً.
            maxLength: kEmailOtpLength,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              letterSpacing: 8,
            ),
            decoration: InputDecoration(
              isDense: true,
              counterText: '',
              hintText: '•  ' * kEmailOtpLength,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('reset-newpass'),
            controller: passCtl,
            obscureText: true,
            decoration: const InputDecoration(
              isDense: true,
              hintText: 'كلمة المرور الجديدة (6 أحرف+)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('reset-confirm'),
            controller: confirmCtl,
            obscureText: true,
            decoration: const InputDecoration(
              isDense: true,
              hintText: 'تأكيد كلمة المرور الجديدة',
              border: OutlineInputBorder(),
            ),
          ),
          if (dialogError.isNotEmpty) ...[
            const SizedBox(height: 10),
            Builder(
              builder: (context) => Text(
                dialogError,
                key: const Key('reset-error'),
                style: TextStyle(
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).red
                      : const Color(0xFFC62828)),
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ],
      ),
      actions: (dctx, setDialog) => [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(dctx, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const Key('reset-submit'),
          onPressed: busy
              ? null
              : () async {
                  if (passCtl.text != confirmCtl.text) {
                    setDialog(() => dialogError = 'كلمتا المرور غير متطابقتين');
                    return;
                  }
                  setDialog(() {
                    busy = true;
                    dialogError = '';
                  });
                  try {
                    await ref
                        .read(authServiceProvider)
                        .confirmPasswordReset(
                          email: email,
                          code: codeCtl.text,
                          newPassword: passCtl.text,
                        );
                    if (dctx.mounted) Navigator.pop(dctx, true);
                  } catch (e) {
                    setDialog(() {
                      busy = false;
                      dialogError = '$e'.replaceFirst('Exception: ', '');
                    });
                  }
                },
          child: Text(busy ? 'جار التحقق...' : 'تعيين كلمة المرور'),
        ),
      ],
    );
    _dialogCtls.addAll([codeCtl, passCtl, confirmCtl]);
    if (done == true && mounted) {
      showAppToast(context, 'تم تغيير كلمة المرور — سجّل الدخول بها الآن');
    }
  }

  /// م242 — حوارُ رمز تأكيد التسجيل: يُدخل الرمزَ **فيدخل فوراً**.
  ///
  /// طلبُ المالك حرفياً: «بمجرد يدخل الرمز بسجل دخول فوراً كالمعتاد
  /// (بدون الرجوع لواجهة تسجيل الدخول)». وهو ممكنٌ بنيوياً لأن نقطة
  /// `verify` تعيد **جلسةً كاملة** — فلا حاجة لدورةِ دخولٍ ثانية.
  ///
  /// [password] تُمرَّر لأن مُتحقِّق فتح القفل (م79) يحتاج الكلمةَ الصريحة،
  /// وهذه آخرُ لحظةٍ تمرّ فيها. ولولاها لدخل مستخدمُ التسجيل بلا مُتحقِّق
  /// فتعذّر عليه فتحُ القفل بلا إنترنت — فرقٌ صامتٌ بينه وبين مستخدم الدخول.
  ///
  /// م243 — «إعادة إرسال» بمهلةِ تهدئةٍ **ظاهرة**: بريدُ Supabase محدودٌ
  /// بعددٍ في الساعة، ونقراتٌ متتالية تحرق الحصّة فيبقى المستخدمُ بلا رمز.
  Future<void> _confirmSignupWithCode(String email, String password) async {
    final codeCtl = TextEditingController();
    _dialogCtls.add(codeCtl);
    var busy = false;
    var cooldown = 0;
    Timer? ticker;
    String dialogError = '';

    final done = await _authDialog<bool>(
      key: const Key('signup-code-dialog'),
      title: 'أكّد بريدك للدخول',
      content: (setDialog) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'أرسلنا رمزاً من $kEmailOtpLength أرقام إلى $email — تحقق من '
            'صندوق الوارد أو الرسائل غير المرغوبة.',
            style: const TextStyle(fontSize: 12, height: 1.6),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('signup-code'),
            controller: codeCtl,
            keyboardType: TextInputType.number,
            maxLength: kEmailOtpLength,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              letterSpacing: 8,
            ),
            decoration: InputDecoration(
              isDense: true,
              counterText: '',
              hintText: '•  ' * kEmailOtpLength,
              border: const OutlineInputBorder(),
            ),
          ),
          if (dialogError.isNotEmpty) ...[
            const SizedBox(height: 10),
            Builder(
              builder: (context) => Text(
                dialogError,
                key: const Key('signup-code-error'),
                style: TextStyle(
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).red
                      : const Color(0xFFC62828)),
                  fontSize: 12,
                ),
              ),
            ),
          ],
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const Key('signup-resend'),
              onPressed: (busy || cooldown > 0)
                  ? null
                  : () async {
                      setDialog(() => dialogError = '');
                      try {
                        await ref
                            .read(authProvider.notifier)
                            .resendSignupCode(email);
                        setDialog(() => cooldown = 60);
                        ticker?.cancel();
                        ticker = Timer.periodic(const Duration(seconds: 1), (
                          t,
                        ) {
                          if (cooldown <= 1) t.cancel();
                          setDialog(() => cooldown -= 1);
                        });
                      } catch (e) {
                        setDialog(
                          () => dialogError = '$e'.replaceFirst(
                            'Exception: ',
                            '',
                          ),
                        );
                      }
                    },
              child: Text(
                cooldown > 0
                    ? 'إعادة الإرسال بعد $cooldown ثانية'
                    : 'لم يصلك الرمز؟ إعادة الإرسال',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
        ],
      ),
      actions: (dctx, setDialog) => [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(dctx, false),
          child: const Text('لاحقاً'),
        ),
        FilledButton(
          key: const Key('signup-code-submit'),
          onPressed: busy
              ? null
              : () async {
                  setDialog(() {
                    busy = true;
                    dialogError = '';
                  });
                  try {
                    await ref
                        .read(authProvider.notifier)
                        .confirmSignupAndSignIn(
                          email: email,
                          code: codeCtl.text,
                          password: password,
                          remember: _remember,
                        );
                    if (dctx.mounted) Navigator.pop(dctx, true);
                  } catch (e) {
                    setDialog(() {
                      busy = false;
                      dialogError = '$e'.replaceFirst('Exception: ', '');
                    });
                  }
                },
          child: Text(busy ? 'جار التحقق...' : 'تأكيد ودخول'),
        ),
      ],
    );
    ticker?.cancel();
    // النجاح ⇒ الحالةُ صارت SignedIn وشجرةُ التطبيق بدّلت الشاشة بنفسها:
    // لا `setState` هنا ولا رجوعَ لتبويب الدخول.
    if (done != true && mounted) {
      setState(
        () =>
            _error = 'بريدك لم يُؤكَّد بعد — سجّل الدخول وسنطلب الرمز مجدداً.',
      );
    }
  }

  // م186 — متحكمان مشتركان بين التبويبين (قرار المالك: «مربع الإيميل
  // مكانه بتسجيل الدخول وإنشاء حساب») — ما يكتبه المستخدم يبقى عند
  // التبديل، وزال المتحكمان المكرران القديمان للإنشاء.
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  /// م186 — متحكمات حوارات الاستعادة: تُتلف مع الشاشة لا لحظة إغلاق
  /// الحوار — الإتلاف الفوري كان يفجّر حقول الحوار وهي تُعاد بناءً أثناء
  /// حركة الخروج (A TextEditingController was used after being disposed).
  final _dialogCtls = <TextEditingController>[];

  bool _showPassword = false;
  bool _remember = true;
  bool _loading = false;
  bool _showRegister = false;
  bool _pressed = false; // التصغير اللمسي لزر الدخول.
  bool _cardIn = false; // الدخول المتحرك للبطاقة.
  String _error = '';

  @override
  void initState() {
    super.initState();
    // login-card: انزلاق 28px + تكبير من .95 بمنحنى نابض (~550ms).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _cardIn = true);
    });
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _confirm.dispose();
    for (final c in _dialogCtls) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _login() async {
    setState(() {
      _error = '';
      _loading = true;
    });
    try {
      await ref
          .read(authProvider.notifier)
          .login(_email.text, _password.text, _remember);
    } catch (e) {
      final msg = '$e'.replaceFirst('Exception: ', '');
      // م243 — **المسارُ المنسيّ**: مَن سجّل ثم أغلق التطبيق قبل إدخال
      // الرمز يبقى محبوساً للأبد — لا يدخل لأن بريده غيرُ مؤكَّد، ولا
      // يُعاد تسجيله لأن الحساب موجود. فالتقاطُ الرفض هنا يفتح الحوارَ
      // نفسَه بإعادة إرساله، ويُنهيه بالدخول. بلا هذا لا تكون الميزةُ
      // مكتملةً بل فخّاً.
      if (msg.contains('لم يتم تأكيده')) {
        if (!mounted) return;
        setState(() => _loading = false);
        await _confirmSignupWithCode(_email.text.trim(), _password.text);
        return;
      }
      setState(() => _error = msg);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _register() async {
    // م186 — تحقق التطابق قبل أي نداء (حقل التأكيد الجديد).
    if (_password.text != _confirm.text) {
      setState(() => _error = 'كلمتا المرور غير متطابقتين');
      return;
    }
    setState(() {
      _error = '';
      _loading = true;
    });
    final messenger = captureAppToast(context); // م239
    try {
      // م242 — النيّةُ تأتي من ردّ الخادم لا من إعدادٍ مكتوبٍ هنا، فيعمل
      // المساران بلا تغييرِ سطرٍ عند قلبِ مفتاح تأكيد البريد في Supabase.
      final outcome = await ref
          .read(authProvider.notifier)
          .register(_email.text, _password.text);
      if (!mounted) return;
      if (outcome == RegisterOutcome.needsEmailCode) {
        final email = _email.text.trim();
        final password = _password.text;
        _confirm.clear();
        setState(() => _loading = false);
        await _confirmSignupWithCode(email, password);
        return;
      }
      messenger.show('تم إنشاء الحساب — سجّل الدخول الآن');
      _confirm.clear();
      setState(() => _showRegister = false);
    } catch (e) {
      setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// م88 — دخول Google (OAuth PKCE عبر Supabase). البوابة نفسها تتكفّل بما
  /// بعده: جديدٌ ⇒ إعداد إجباري، عائدٌ ⇒ ترحيبٌ باسمه. وحتى اكتمال إعداد
  /// المزوّد، يرمي المزوّدُ الافتراضيّ رسالةً لطيفة تُعرَض هنا بلا انهيار.
  Future<void> _googleLogin() async {
    setState(() {
      _error = '';
      _loading = true;
    });
    try {
      await ref.read(authProvider.notifier).signInWithGoogle();
    } catch (e) {
      setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// حقل عائلة البوابة: أبيض بحد أخضر شفاف وزوايا 12 وتركيز أخضر.
  InputDecoration _dec(String hint, {IconData? icon}) => InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(
      color: (GlassColors.active(context)
          ? GlassColors.of(context).mut
          : (BrandColors.darkMode
                ? const Color.fromRGBO(234, 243, 238, .6)
                : const Color.fromRGBO(15, 42, 32, .55))),
      fontSize: 13.5,
    ),
    filled: true,
    fillColor: (GlassColors.active(context)
        ? GlassColors.of(context).surface
        : (BrandColors.darkMode ? const Color(0xFF0E3328) : Colors.white)),
    prefixIcon: icon == null
        ? null
        : Icon(
            icon,
            size: 19,
            color:
                (GlassColors.active(context)
                        ? GlassColors.of(context).goldDark
                        : _goldD)
                    .withValues(alpha: .8),
          ),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(
        color: (GlassColors.active(context)
            ? GlassColors.of(context).line
            : const Color.fromRGBO(20, 80, 59, .14)),
      ),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(
        color: (GlassColors.active(context)
            ? GlassColors.of(context).brandIcon
            : const Color(0xFF1B5E47)),
        width: 1.4,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          // ── الخلفية: تدرج الهوية الثلاثي (نفس الشريط) ──
          Positioned.fill(
            child: GlassBackdrop(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: GlassColors.active(context)
                      ? null
                      : LinearGradient(
                          begin: Alignment(-0.34, -0.94),
                          end: Alignment(0.34, 0.94),
                          stops: [0.0, 0.6, 1.0],
                          colors: [_brand600, _brand900, _brandDeep],
                        ),
                ),
              ),
            ),
          ),
          // ── هالات توهج ناعمة (عمق 2026) ──
          Positioned(
            top: -120,
            right: -80,
            child: _glow(
              (GlassColors.active(context)
                      ? GlassColors.of(context).gold
                      : _gold)
                  .withValues(alpha: .14),
              300,
            ),
          ),
          Positioned(
            bottom: -140,
            left: -100,
            child: _glow(
              (GlassColors.active(context)
                      ? GlassColors.of(context).brand600
                      : _brand600)
                  .withValues(alpha: .5),
              340,
            ),
          ),
          // ── النقش الهندسي الذهبي ──
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: GlassColors.active(context)
                    ? null
                    : _GoldPatternPainter(),
              ),
            ),
          ),

          // ── البطاقة الزجاجية المصنفرة بدخول متحرك ──
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: AnimatedSlide(
                offset: _cardIn ? Offset.zero : const Offset(0, 0.06),
                duration: const Duration(milliseconds: 550),
                curve: const Cubic(0.34, 1.36, 0.64, 1),
                child: AnimatedScale(
                  scale: _cardIn ? 1 : .95,
                  duration: const Duration(milliseconds: 550),
                  curve: const Cubic(0.34, 1.36, 0.64, 1),
                  child: AnimatedOpacity(
                    opacity: _cardIn ? 1 : 0,
                    duration: const Duration(milliseconds: 420),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 372),
                      child: GlassPanel(
                        borderRadius: BorderRadius.circular(22),
                        child: Container(
                          key: const Key('login-glass-card'),
                          padding: const EdgeInsets.fromLTRB(26, 30, 26, 24),
                          decoration: GlassColors.active(context)
                              ? null
                              : BoxDecoration(
                                  // م476 — بطاقةُ البوابة تتبع الثيم (بيضاء فاتحاً، داكنة في الداكن).
                                  color: BrandColors.darkMode
                                      ? const Color(0xFF123F30)
                                      : Colors.white,
                                  borderRadius: BorderRadius.circular(22),
                                  border: Border.all(
                                    color: const Color.fromRGBO(
                                      20,
                                      80,
                                      59,
                                      .12,
                                    ),
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: _brandDeep.withValues(alpha: .28),
                                      blurRadius: 44,
                                      offset: const Offset(0, 14),
                                    ),
                                  ],
                                ),
                          child: _cardBody(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cardBody() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      // ── الشعار الرسمي كاملاً (لوحة الهوية نفسها) ──
      // م182 — الشعار صار لوحةً مربّعة بحوافّ مستديرة تحمل الاسم
      // «DENTSHINE PRO» داخلها، فحُذف القصّ الدائري (كان يبتر النصّ
      // والشريط السفلي) وحلّت محلّه حوافّ مستديرة بنسبة اللوحة نفسها،
      // وحُذف سطر «DENTSHINE» المكرَّر أسفلها (صار داخل الشعار).
      Center(
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(26),
            boxShadow: [
              BoxShadow(
                color:
                    (GlassColors.active(context)
                            ? GlassColors.of(context).gold
                            : _gold)
                        .withValues(alpha: .30),
                blurRadius: 28,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(26),
            child: Image.asset(
              'assets/icon/icon-512.png',
              width: 118,
              height: 118,
              fit: BoxFit.contain,
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      Text(
        'لعيادة أكثر ذكاءً وتنظيمًا',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: (GlassColors.active(context)
              ? GlassColors.of(context).goldDark
              : _goldD),
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 22),

      // ── الحقول (الترتيب الحرفي: 0 بريد، 1 كلمة المرور) ──
      // م180/د — المبدّل المنزلق أعلى الحقول (بدل الطي أسفل الشاشة).
      _authSwitcher(),
      const SizedBox(height: 14),
      // ═══ م186 — بنية صفوف واحدة ثابتة الارتفاع للتبويبين ═══
      // كانت البطاقة تقفز حجماً عند التبديل: كتلة الدخول تُخفى كلها
      // وتُبنى كتلة إنشاءٍ مختلفة فيتنقل زر Google من أسفل لأعلى
      // (بلاغ المالك: «المربع بكبر وبصغر»). الآن الصفوف نفسها في
      // التبويبين: البريد وكلمة المرور **نفس الصندوقين** (متحكمان
      // مشتركان — ما يُكتب يبقى عند التبديل)، والصف الثالث «تذكّر» ↔
      // «تأكيد كلمة المرور» بارتفاع مثبّت، والزر الرئيسي واحدٌ يتحول
      // لوناً ونصاً، وما بعده خانتان مثبتتا الارتفاع («نسيت» وGoogle
      // في الدخول، فراغان مكافئان في الإنشاء) — فارتفاع العمود متساوٍ
      // بالبناء لا بالمصادفة، وزر Google صار مسارَ دخولٍ حصراً.

      // ── الصف ١: البريد الإلكتروني (مشترك) ──
      TextField(
        key: const Key('login-email'), // م242 — مقبضُ اختبار
        controller: _email,
        keyboardType: TextInputType.emailAddress,
        style: TextStyle(
          color: (GlassColors.active(context)
              ? GlassColors.of(context).ink
              : _inkAdaptive),
          fontSize: 13.5,
        ),
        decoration: _dec(
          'البريد الإلكتروني',
          icon: Icons.alternate_email_rounded,
        ),
      ),
      const SizedBox(height: 12),

      // ── الصف ٢: كلمة المرور (مشتركة، بعين الإظهار) ──
      TextField(
        key: const Key('login-password'), // م242 — مقبضُ اختبار
        controller: _password,
        obscureText: !_showPassword,
        onSubmitted: (_) => _showRegister ? _register() : _login(),
        style: TextStyle(
          color: (GlassColors.active(context)
              ? GlassColors.of(context).ink
              : _inkAdaptive),
          fontSize: 13.5,
        ),
        decoration:
            _dec(
              'كلمة المرور (6 أحرف+)',
              icon: Icons.lock_outline_rounded,
            ).copyWith(
              suffixIcon: IconButton(
                tooltip: _showPassword ? 'إخفاء' : 'إظهار',
                icon: Icon(
                  _showPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  color:
                      (GlassColors.active(context)
                              ? GlassColors.of(context).goldDark
                              : _goldD)
                          .withValues(alpha: .85),
                  size: 20,
                ),
                onPressed: () => setState(() => _showPassword = !_showPassword),
              ),
            ),
      ),
      const SizedBox(height: 10),

      // ── الصف ٣ (ارتفاع مثبت): «تذكّر» ↔ «تأكيد كلمة المرور» ──
      SizedBox(
        height: 50,
        child: Center(
          child: _showRegister
              ? TextField(
                  key: const Key('reg-confirm'),
                  controller: _confirm,
                  obscureText: true,
                  onSubmitted: (_) => _register(),
                  style: TextStyle(
                    color: (GlassColors.active(context)
                        ? GlassColors.of(context).ink
                        : _inkAdaptive),
                    fontSize: 13.5,
                  ),
                  decoration: _dec(
                    'تأكيد كلمة المرور',
                    icon: Icons.lock_reset_rounded,
                  ),
                )
              : Row(
                  children: [
                    Expanded(
                      child: Text(
                        'تذكّر بيانات الدخول',
                        style: TextStyle(
                          color:
                              (GlassColors.active(context)
                                      ? GlassColors.of(context).ink
                                      : _inkAdaptive)
                                  .withValues(alpha: .85),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Switch(
                      key: const Key('login-remember-switch'),
                      value: _remember,
                      activeTrackColor: (GlassColors.active(context)
                          ? GlassColors.of(context).gold
                          : _gold),
                      thumbColor: const WidgetStatePropertyAll(Colors.white),
                      onChanged: (v) => setState(() => _remember = v),
                    ),
                  ],
                ),
        ),
      ),
      if (_error.isNotEmpty)
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: (GlassColors.active(context)
                ? GlassColors.of(context).red.withValues(alpha: .12)
                : const Color.fromRGBO(255, 68, 85, .12)),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: (GlassColors.active(context)
                  ? GlassColors.of(context).red.withValues(alpha: .3)
                  : const Color.fromRGBO(255, 68, 85, .3)),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: 15,
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).red
                    : const Color(0xFFFF8A80)),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  _error,
                  style: TextStyle(
                    color: (GlassColors.active(context)
                        ? GlassColors.of(context).red
                        : const Color(0xFFFF8A80)),
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
        ),
      const SizedBox(height: 4),

      // ── الصف ٤: الزر الرئيسي الواحد — أخضر «تسجيل الدخول» يتحول
      //   ذهبياً «إنشاء الحساب» بانتقالٍ ناعم (الظل يتبع اللون). ──
      GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        child: AnimatedScale(
          scale: _pressed ? .97 : 1,
          duration: const Duration(milliseconds: 120),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(50),
              gradient: LinearGradient(
                begin: const Alignment(-0.34, -0.94),
                end: const Alignment(0.34, 0.94),
                colors: _showRegister
                    ? [
                        (GlassColors.active(context)
                            ? GlassColors.of(context).gold
                            : _gold),
                        (GlassColors.active(context)
                            ? GlassColors.of(context).goldDark
                            : _goldD),
                      ]
                    : [
                        (GlassColors.active(context)
                            ? GlassColors.of(context).brand600
                            : _brand600),
                        (GlassColors.active(context)
                            ? GlassColors.of(context).brand900
                            : _brand900),
                      ],
              ),
              boxShadow: [
                BoxShadow(
                  color:
                      (_showRegister
                              ? (GlassColors.active(context)
                                    ? GlassColors.of(context).goldDark
                                    : _goldD)
                              : (GlassColors.active(context)
                                    ? GlassColors.of(context).brand900
                                    : _brand900))
                          .withValues(alpha: .30),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Material(
              color: Colors.transparent,
              clipBehavior: Clip.antiAlias,
              borderRadius: BorderRadius.circular(50),
              child: InkWell(
                key: Key(_showRegister ? 'register-btn' : 'login-btn'),
                borderRadius: BorderRadius.circular(50),
                onTap: _loading ? null : (_showRegister ? _register : _login),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_loading) ...[
                        SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: GlassColors.active(context) && _showRegister
                                ? GlassColors.of(context).brand900
                                : Colors.white,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Text(
                        _loading
                            ? (_showRegister
                                  ? 'جار الإنشاء...'
                                  : 'جار الدخول...')
                            : (_showRegister ? 'إنشاء الحساب' : 'تسجيل الدخول'),
                        style: TextStyle(
                          color: GlassColors.active(context) && _showRegister
                              ? GlassColors.of(context).brand900
                              : Colors.white,
                          fontSize: 14,
                          // قرار مالك: وزن medium بلا تثخين.
                          fontWeight: FontWeight.w500,
                          letterSpacing: .4,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 10),

      // ── الصف ٥ (ارتفاع مثبت): «نسيت كلمة المرور؟» ↔ فراغ ──
      SizedBox(
        height: 28,
        child: _showRegister
            ? const SizedBox.shrink()
            : Center(
                child: InkWell(
                  key: const Key('forgot-password'),
                  onTap: _loading ? null : _forgotPassword,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Text(
                      'نسيت كلمة المرور؟',
                      style: TextStyle(
                        color: (GlassColors.active(context)
                            ? GlassColors.of(context).goldDark
                            : _goldD),
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        decoration: TextDecoration.underline,
                        decorationColor:
                            (GlassColors.active(context)
                                    ? GlassColors.of(context).goldDark
                                    : _goldD)
                                .withValues(alpha: .5),
                      ),
                    ),
                  ),
                ),
              ),
      ),
      const SizedBox(height: 12),

      // ── الصف ٦ (ارتفاع مثبت): Google — مسار دخولٍ حصراً (م88) ──
      SizedBox(
        height: 44,
        child: _showRegister
            ? const SizedBox.shrink()
            : Material(
                color: (GlassColors.active(context)
                    ? GlassColors.of(context).surface
                    : (BrandColors.darkMode
                          ? const Color(0xFF0E3328)
                          : Colors.white)),
                borderRadius: BorderRadius.circular(50),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const Key('google-signin-btn'),
                  onTap: _loading ? null : _googleLogin,
                  child: Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(50),
                      border: Border.all(
                        color: (GlassColors.active(context)
                            ? GlassColors.of(context).line
                            : const Color.fromRGBO(20, 80, 59, .18)),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        // شعار G بألوانه — مرسومٌ نصّاً كي لا نضيف
                        // أصلاً صورةً.
                        Container(
                          width: 18,
                          height: 18,
                          alignment: Alignment.center,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: Color(0xFF4285F4),
                          ),
                          child: const Text(
                            'G',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            'المتابعة باستخدام Google',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: (GlassColors.active(context)
                                  ? GlassColors.of(context).ink
                                  : _inkAdaptive),
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    ],
  );

  Widget _glow(Color color, double size) => IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
        gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
          ),
        ),
      );
}

/// النقش الهندسي الذهبي — نفس بلاطة login-header-pattern (60×60،
/// معيّنان ودائرة بخطوط ذهبية رفيعة، شفافية 7%).
class _GoldPatternPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    const tile = 60.0;
    final gold = _gold.withValues(alpha: .07);
    final outer = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .5
      ..color = gold;
    final inner = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .3
      ..color = gold;
    for (var x = 0.0; x < size.width; x += tile) {
      for (var y = 0.0; y < size.height; y += tile) {
        final o = Path()
          ..moveTo(x + 30, y)
          ..lineTo(x + 60, y + 30)
          ..lineTo(x + 30, y + 60)
          ..lineTo(x, y + 30)
          ..close();
        canvas.drawPath(o, outer);
        final i = Path()
          ..moveTo(x + 30, y + 10)
          ..lineTo(x + 50, y + 30)
          ..lineTo(x + 30, y + 50)
          ..lineTo(x + 10, y + 30)
          ..close();
        canvas.drawPath(i, inner);
        canvas.drawCircle(Offset(x + 30, y + 30), 8, inner);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _GoldPatternPainter old) => false;
}
