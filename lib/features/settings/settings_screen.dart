/// شاشة الإعدادات — نسخة 1:1 من SettingsModal.vue: عشر مجموعات قابلة للطي
/// بنفس الترتيب والرؤوس (أيقونة + عنوان + سهم يدور) وبطاقات داخلية وحقول
/// سطرية بأزرار حفظ ذهبية، ثم تسجيل الخروج وبطاقة حساب المستخدم وبطاقة
/// الدعم الفني — وأسفلها مجموعة «السحابة والترحيل» الخاصة بنسخة Flutter.
///
/// النموذج المحلي كما في الأصل (localCfg): متحكمات تُبذر من config وتُكتب
/// بأزرار الحفظ عبر settings.set (يُختم HLC ويُدمج بنيوياً عند المزامنة).
library;

import 'dart:async' show unawaited;
import 'dart:convert';
// م211 — exit للخروج المكتبي: بعد المسح المصنعي يُغلق التطبيقُ فوراً كي
// لا يُبنى إطارٌ يقرأ localDbProvider المُبطل فيُنشئ قاعدةً بمفتاحٍ محذوف.
import 'dart:io' show exit;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart'
    show StateController, StateProvider;
import 'package:url_launcher/url_launcher.dart';

import '../../app/providers.dart';
import '../../core/error_log.dart' show recordError;
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../desktop/security/factory_reset.dart' show runFactoryReset;
// م-خروج آمن — البوابة الموحّدة (هاتف + سطح مكتب) ورسائلها.
import '../auth/account_cleaner.dart'
    show PendingCounts, countAccountPending, logoutBlockedMessageAr;
import '../desktop/widgets/desktop_dialogs.dart' show showDesktopDialog;
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin;
import '../staff/staff_recovery.dart'
    show showEnableStaffSystemDialog, showDisableStaffSystemDialog;
import '../staff/staff_store.dart' show StaffStore;
import '../staff/staff_users_screen.dart' show StaffUsersScreen;
import '../staff/activity_log_screen.dart' show ActivityLogScreen;
import '../staff/staff_account_screen.dart'
    show StaffAccountCard, StaffAccountScreen;
import '../../core/app_version.dart' show appVersionLabel;
import '../../core/locked_services.dart'
    show
        isServiceHidden,
        kLockedServices,
        kVariablePriceLabel,
        kVariablePriceServices,
        kZeroPriceLabel;
import '../../core/theme/phone_glass_theme.dart';
import '../../core/display_prefs.dart' show applyDisplayPrefs;
import '../labs/lab_logo.dart';
import 'app_update_card.dart' show AppUpdateCard;
import 'data_export_card.dart' show DataExportCard;
import 'space_maintenance_card.dart' show SpaceMaintenanceCard;
import '../xrays/xray_pipeline.dart' show pendingDeletes;
import '../xrays/xray_explorer_screen.dart' show openXrayExplorer;
import '../../data/license/license_state.dart' show xrayAllowedProvider;
import '../xrays/storage_meter.dart'
    show StorageMeter, StorageLevel, humanBytesAr;
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart' show genId;
import '../../data/sync/archive/cold_archive.dart' show ArchiveRestoreResult;
import '../../data/db/local_db.dart' show LocalDb;
import '../../data/rates/rate_snapshot.dart';
import '../../data/rates/rate_period_actions.dart'
    show applyRateRulesToSavedRows, replaceRatePeriodRule;
import '../../data/license/clinic_access.dart';
import '../../data/repositories/repositories.dart' show Repositories;
import '../../data/sync/db_sync.dart' show getMetaValue, setMetaValue;
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../finance/finance_screen.dart' show financeRevProvider;
import '../records/default_treatment.dart' show clearLastTreatment;
import '../records/record_saver.dart' show isProsthetic;
import 'settings_actions.dart';
import '../patients/file_code_duplicates.dart' show FileCodesSection;
import 'account_section.dart' show AccountSection, ClinicMemberAccountScreen;
import 'settings_access.dart'
    show SettingsDestination, resolveSettingsDestination;
import 'clinic_accounts_section.dart' show ClinicAccountsSection;
import 'booking_alert_preferences_section.dart'
    show BookingAlertPreferencesSection;
import 'subscription_section.dart';
import '../auth/idle_lock.dart' show hasLockVerifier;
import '../auth/lock_prefs.dart';
import '../auth/pin_setup.dart';
import 'clinic_admin.dart'
    show
        clinicDeleteInventory,
        jsonDeepCopy,
        copyClinicRatePeriods,
        deleteClinicCascade,
        renameMonthAlignedEnabled,
        renameClinicNewOnly;
// م210 — نصُّ تنبيه العيادة المحميّة: مفردةٌ واحدة للمنصّتين.
import 'clinic_write_guard.dart' show kReadOnlyClinicTitle;
import '../records/medical_conditions.dart';
// م212 — الودجةُ المشتركة للتنبيه (الإعدادات + مداخل الحجز).
import 'readonly_notice.dart' show blockedByReadOnly, showReadOnlyClinicNotice;
import 'analyses3.dart'
    show
        kTriAnalysesCfgKey,
        kTriAnalysesName,
        triAnalysesEnabled,
        triAnalysesPrice,
        triCfgWrite, // م168 — كاتب الكتلة المركزي (يدير disabledOn)
        triRepeatMonths;
import '../../core/widgets/app_toast.dart'
    show AppToastHandle, captureAppToast, showAppToast;
import '../../core/widgets/logo_source_picker.dart'
    show
        chooseLogoImage,
        logoDataUrlFromPick,
        logoFilePickProvider,
        LogoImagePick;
// م425/م426 — الطباعة المباشرة بالبلوتوث: منتقي الطابعات + لاصقة QR.
import '../printing/printer_picker.dart'
    show printOnSavedPrinter, thermalTransportFactory;
import '../printing/thermal_transport.dart' show ThermalDevice;
import '../printing/thermal_protocol.dart'
    show PrinterFamily, printerFamilyMessage;
import '../printing/thermal_printer_preferences.dart'
    show
        readThermalPrinterPreferences,
        saveThermalPrinterPreferences,
        thermalPrinterPermissionRequestProvider;
import '../patients/file_code_label.dart' show renderFileCodeThermal;
import '../../data/sync/feature_flags.dart' show activePatientMonths;

typedef JMap = Map<String, Object?>;
typedef ImagePick = LogoImagePick;
final logoPickProvider = logoFilePickProvider;
typedef _RateWindow = ({String from, String through});

String _rateYmd(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}-'
    '${day.month.toString().padLeft(2, '0')}-'
    '${day.day.toString().padLeft(2, '0')}';

// م143 — الافتراضات المقفولة: طرق الدفع كاش/تحويل لا تُحذف (والإضافة
// موقوفة حالياً)، والمعالجة «تركيبات» لا تُحذف — حمايةً من بثِّ حذفٍ
// (شاهد قبر) لافتراضٍ إلى كل الأجهزة. حذف/تعديل باقي المعالجات (حشوا
// العصب وأيّ إضافة) يبقى متاحاً.
// م181 — مجموعة المعالجات المقفلة صارت مشتركة (core/locked_services)
// لأن المعالج ونماذج الإدخال وهجرة التطهير تشاركها؛ وسعر «تركيبات» لم
// يعد قابلاً للضبط إطلاقاً (سعرها متغيّر بطبيعته — قرار المالك).
const Set<String> _kLockedPayments = {'كاش', 'تحويل'};

// م143 — مهلة التراجع عن الحذف (بالثواني): تفضيلٌ محليٌّ لكل جهاز في
// sync_meta (لا يُزامَن — نفس مكان تفضيلات القفل م87). الغياب ⇒ 3 ثوانٍ،
// و0 ⇒ إيقاف المؤقّت (حذفٌ فوري). قسم الأشعة يقرأ هذا المفتاح لِمُهلة
// «تراجع» في شريط الإشعار عند الحذف.
const String _kXrayDeleteUndoSecsKey = 'xray.delete_undo_secs';
const int _kXrayDeleteUndoDefault = 3;
const List<int> _kXrayDeleteUndoChoices = [3, 5, 10, 0];

/// يقرأ مهلة التراجع عن الحذف — الغياب/غير الصالح ⇒ الافتراضي (3).
int xrayDeleteUndoSecs(LocalDb db) {
  final v = getMetaValue(db, _kXrayDeleteUndoSecsKey);
  if (v == null) return _kXrayDeleteUndoDefault;
  final n = int.tryParse('$v'.trim());
  return (n != null && n >= 0) ? n : _kXrayDeleteUndoDefault;
}

/// يكتب مهلة التراجع (بختم المالك، نمط تفضيلات القفل).
void setXrayDeleteUndoSecs(LocalDb db, int secs) {
  try {
    setMetaValue(db, _kXrayDeleteUndoSecsKey, '$secs', db.getOwnerUid() ?? '');
  } catch (_) {
    /* أفضل جهد */
  }
}

/// م179 — بريد المطور (بطاقة التواصل في «حول التطبيق»).
const String kDeveloperEmail = 'abdulkareem.1994@hotmail.com';

// م179 — منتقي JSON ومزوّده (TextFilePick/jsonPickProvider) حُذفا مع
// «استعادة JSON»: لا مستدعٍ لهما بعد إلغاء النسخ الاحتياطي.

/// م70 — نبضة إعادة بناء بطاقة الأرشفة (حالتها تعيش في sync_meta لا هنا).
final _archiveRev = StateProvider<int>((ref) => 0);

/// افتراضي رسالة الدور — حرفياً من الأصل.
const kDefaultQueueWaTemplate =
    'مرحباً {name} 🦷\nدوركم اقترب في {center} ({clinic}).\nيرجى التوجّه خلال الوقت المتوقع: {time}';

/// أنواع التأكيد المزدوج — dcItems حرفياً.
const dcItems = [
  ('rec', 'السجلات', 'سجلات العلاج والتركيبات'),
  ('debt', 'الديون', 'سجلات الديون والدفعات'),
  ('pat', 'المرضى', 'حذف بيانات مريض بالكامل'),
  ('appt', 'المواعيد', 'حذف مواعيد المرضى'),
];

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  /// م92 — القسم المفتوح حالياً (null = القائمة الرئيسية).
  ///
  /// كانت الأقسام أكورديوناً في صفحة واحدة (`Set<String> open`)، وصارت
  /// «قائمة رئيسية ← صفحة قسم» على نمط تطبيقات المراسلة. التبديل يحدث
  /// **داخل نفس كائن الحالة** لا بدفع Route: أجسام الأقسام تتشارك
  /// المتحكمات وعقد التركيز (الحفظ عند فقد التركيز م55) ودوال الحفظ،
  /// وRoute منفصل يقطع setState عن شجرته فتتجمد مفاتيح التبديل.
  String? openSection;
  final Set<String> _rateScopeAllClinics = {};
  bool _printerBusy = false;

  /// م92 — مغادرة القسم تمرّ من هنا حصراً (سهم الرجوع وزر النظام معاً).
  ///
  /// شبكة أمان أسعار المعالجات: م55 كانت تعتمد فقدَ تركيز الحقل — يفي
  /// بذلك تفكيكُ المسار عند مغادرة الشاشة كلها، أما التبديل الداخلي
  /// فيُخرج الحقل من الشجرة عبر AnimatedSwitcher وقد يسبق حتى اكتمالَ
  /// طلب التركيز نفسه (كتابةٌ ثم مغادرة فورية) فلا يقع فقدُ تركيزٍ ولا
  /// التزام. فيُلتزم هنا بكل سعرٍ معلّق قبل الإغلاق — و[_commitSvcPrice]
  /// تكتب فقط عند تغيّرٍ حقيقي، فالنداء الشامل بلا كلفة ولا ضجيج.
  void _closeSection() {
    for (final svc in svcPriceCtls.keys.toList()) {
      _commitSvcPrice(svc, ui: false);
    }
    // «التحاليل الثلاثية» — يُلتزم بالسعر المعلّق قبل إغلاق القسم (توأم svc).
    _commitTriAnalPrice(ui: false);
    setState(() => openSection = null);
  }

  // ── النموذج المحلي (localCfg) ──
  final centerCtl = TextEditingController();
  final currencyCtl = TextEditingController();
  final newClinicCtl = TextEditingController();
  final newServiceCtl = TextEditingController();
  final newPaymentCtl = TextEditingController();
  final qMorningCtl = TextEditingController();
  final qEveningCtl = TextEditingController();
  final qSlotCtl = TextEditingController();
  // ساعات دوام النظام التقليدي (مدى جدول المواعيد الأسبوعي).
  final workdayStartCtl = TextEditingController();
  final workdayEndCtl = TextEditingController();
  final qWaCtl = TextEditingController();
  final syncMinCtl = TextEditingController();
  final newLabCtl = TextEditingController();
  final newLabTypeNameCtl = TextEditingController();
  final newLabTypePriceCtl = TextEditingController();

  // «التحاليل الثلاثية» — متحكم سعر التحليل الثابت وعقدة تركيزه.
  // م179 — علمَا «لمس المستخدم»: الالتزام لا يكتب إلا لحقلٍ عدّله
  // المستخدم فعلاً في هذه الجلسة. بدونهما كان `_closeSection` يلتزم
  // بمتحكمٍ فارغ (بطاقة التحاليل لم تُبنَ) فيكتب 0 فوق السعر المحفوظ —
  // «افتح الإعدادات ← أي قسم ← رجوع» كان يمحو السعر (بلاغ المالك).
  bool _triAnalPriceTouched = false;
  bool _triAnalRepeatTouched = false;

  final triAnalPriceCtl = TextEditingController();
  final triAnalPriceFocus = FocusNode(debugLabel: 'tri-anal-price');
  // م149 — متحكم «المدة المسموح بها لإعادة التحليل (بالأشهر)» وعقدته.
  final triAnalRepeatCtl = TextEditingController();
  final triAnalRepeatFocus = FocusNode(debugLabel: 'tri-anal-repeat');

  int? editingClinicIdx;
  final renameClinicCtl = TextEditingController();

  // م345 — قائمةُ الأمراض العامة: إضافةٌ وتعديلٌ بالموضع.
  int? editingMedIdx;
  final medCondAddCtl = TextEditingController();
  final medCondEditCtl = TextEditingController();

  // أسعار المعالجات ومدد التأكيد — متحكمات ثابتة عبر إعادة البناء.
  final svcPriceCtls = <String, TextEditingController>{};
  final dcDurCtls = <String, TextEditingController>{};

  // م55 — عقدة تركيز لكل حقل سعر معالجة: مغادرة الحقل = حفظ (كان الحفظ
  // على Enter فقط فيضيع السعر عند اللمس خارجاً أو الرجوع من الشاشة).
  final svcPriceFocusNodes = <String, FocusNode>{};

  // قوالب واتساب والمختبرات — قوائم محلية تُحفظ بزر (نموذج الأصل).
  List<Map<String, TextEditingController>> waTpls = [];
  List<TextEditingController> labCtls = [];
  List<(TextEditingController, TextEditingController)> labTypeCtls = [];

  /// م162 — المختبر الذي تُحرَّر أنواعه حالياً (لكل مختبر أنواعه وأسعاره).
  String labTypesEditLab = '';
  bool _seeded = false;
  // م87 — تفضيلات القفل محليّة (sync_meta) لا من app.config المُزامَن.
  bool _lockOnStart = true;
  bool _biometric = false;
  // م143 — مهلة التراجع عن الحذف (ثوانٍ، محليّة): 3 افتراضاً، 0 = إيقاف.
  int _deleteUndoSecs = _kXrayDeleteUndoDefault;

  @override
  void initState() {
    super.initState();
    // م54 — فتح الإعدادات = لحظة نظر المستخدم: دورة مزامنة فورية تلتقط
    // ما أضافه الجهاز الآخر (معالجة/سعر/عيادة) بدل انتظار نبضة الاستطلاع.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) kickPresenceSync(ref);
    });
  }

  // م55 — مبلّغ الإشعارات ومرجع المستودع/عدّاد النسخة ملتقطة وهي حية:
  // dispose لا يجوز أن يلمس `ref` (BuildContext غير آمن بعد التعطيل —
  // إرشاد Riverpod نفسه: احفظ الحالة في حقل). فحفظ السعر عند مغادرة
  // الشاشة يمر عبر هذه المراجع المحفوظة لا عبر ref.
  AppToastHandle? _messenger; // م239 — مِقبضٌ محتجَزٌ بدل مُراسِل الـScaffold
  Repositories? _repos;
  StateController<int>? _configRev;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = captureAppToast(context);
    _repos = ref.read(reposProvider);
    _configRev = ref.read(configRevProvider.notifier);
  }

  @override
  void dispose() {
    // م55 — لا حفظ داخل dispose: مغادرة الشاشة (رجوع مباشر) تُفقد حقلَ
    // السعر تركيزه ضمن تفكيك المسار، فيمرّ مستمع فقد التركيز على
    // _commitSvcPrice ويكتب للقاعدة قبل فحص mounted (الكتابة تسبقه).
    // الاستعلام من القاعدة أثناء التفكيك كان هشّاً ويكسر ترتيب الفك.
    for (final n in svcPriceFocusNodes.values) {
      n.dispose();
    }
    // «التحاليل الثلاثية» — تفكيك عقدتَي تركيز السعر والمدة.
    triAnalPriceFocus.dispose();
    triAnalRepeatFocus.dispose();
    for (final c in [
      centerCtl,
      currencyCtl,
      newClinicCtl,
      newServiceCtl,
      newPaymentCtl,
      qMorningCtl,
      qEveningCtl,
      qSlotCtl,
      workdayStartCtl,
      workdayEndCtl,
      qWaCtl,
      syncMinCtl,
      newLabCtl,
      newLabTypeNameCtl,
      newLabTypePriceCtl,
      triAnalPriceCtl,
      triAnalRepeatCtl,
      renameClinicCtl,
      medCondAddCtl,
      medCondEditCtl,
    ]) {
      c.dispose();
    }
    for (final c in svcPriceCtls.values) {
      c.dispose();
    }
    for (final c in dcDurCtls.values) {
      c.dispose();
    }
    for (final t in waTpls) {
      t['lbl']!.dispose();
      t['msg']!.dispose();
    }
    for (final c in labCtls) {
      c.dispose();
    }
    for (final (a, b) in labTypeCtls) {
      a.dispose();
      b.dispose();
    }
    super.dispose();
  }

  void _seed(JMap cfg) {
    if (_seeded) return;
    _seeded = true;
    final db = ref.read(localDbProvider);
    // م97 — العرض الفعّال: المفتاحان لا يظهران مفعَّلَين إلا برمزٍ
    // معيَّن، مهما كان التفضيل المخزَّن — فالقاعدة «لا قفل ولا بصمة بلا
    // رمز» تنعكس في الواجهة كما في السلوك.
    final pinned = hasPinVerifier(db);
    _biometric = biometricEnabled(db) && pinned;
    _lockOnStart =
        lockOnStartEnabled(db) && (hasLockVerifier(db) || biometricEnabled(db));
    _deleteUndoSecs = xrayDeleteUndoSecs(db);
    centerCtl.text = '${cfg['centerName'] ?? ''}';
    currencyCtl.text = '${cfg['currency'] ?? 'د.ل'}';
    qMorningCtl.text = '${cfg['queueMorningStart'] ?? '09:00'}';
    qEveningCtl.text = '${cfg['queueEveningStart'] ?? '16:00'}';
    workdayStartCtl.text = '${cfg['workdayStart'] ?? '09:00'}';
    workdayEndCtl.text = '${cfg['workdayEnd'] ?? '21:00'}';
    qSlotCtl.text = jsNumOr0(jsOr(cfg['queueSlotMin'], 15)).toStringAsFixed(0);
    qWaCtl.text = '${jsOr(cfg['queueWaTemplate'], kDefaultQueueWaTemplate)}';
    syncMinCtl.text = jsNumOr0(jsOr(cfg['syncMin'], 30)).toStringAsFixed(0);
    waTpls = [
      for (final t in (cfg['waTemplates'] as List? ?? const []))
        if (t is Map)
          {
            'lbl': TextEditingController(text: '${t['lbl'] ?? ''}'),
            'msg': TextEditingController(text: '${t['msg'] ?? ''}'),
          },
    ];
    labCtls = [
      for (final l in (cfg['labs'] as List? ?? const []))
        TextEditingController(text: '$l'),
    ];
    labTypeCtls = [
      for (final t in (cfg['labTypes'] as List? ?? const []))
        if (t is Map)
          (
            TextEditingController(text: '${t['name'] ?? ''}'),
            TextEditingController(
              text: jsNumOr0(t['defaultPrice']).toStringAsFixed(0),
            ),
          ),
    ];
  }

  /// م162 — تحميل أنواع المختبر المحدد إلى المحرر (بالتراجع للقائمة
  /// العامة القديمة حين لا قائمة خاصة له — توافق خلفي كامل).
  void _loadLabTypeCtls(JMap cfg, String lab) {
    for (final (a, b) in labTypeCtls) {
      a.dispose();
      b.dispose();
    }
    List src = const [];
    final byLab = cfg['labTypesByLab'];
    if (lab.isNotEmpty &&
        byLab is Map &&
        byLab[lab] is List &&
        (byLab[lab] as List).isNotEmpty) {
      src = byLab[lab] as List;
    } else if (cfg['labTypes'] is List) {
      src = cfg['labTypes'] as List;
    }
    labTypeCtls = [
      for (final t in src)
        if (t is Map)
          (
            TextEditingController(text: '${t['name'] ?? ''}'),
            TextEditingController(
              text: jsNumOr0(t['defaultPrice']).toStringAsFixed(0),
            ),
          ),
    ];
  }

  /// م430 — 🔴 **حذفٌ حقيقيٌّ لا يعود** (بلاغ المالك: «مهما حذفت ترجع»).
  ///
  ///  الجذرُ المقيس: الحذف كان `removeAt` من محرّر الذاكرة وحدَه ثم ينتظر
  ///  زرَّ «حفظ» — والأسوأ أنّ `_loadLabTypeCtls` **يتراجع** للقائمة العامة
  ///  القديمة (`labTypes`) حين تفرغ قائمةُ المختبر، فتعود المحذوفةُ منها.
  ///
  ///  الإصلاح: الحذفُ **يحفظ فوراً** ويكتب المصدرَين معاً — قائمةَ المختبر
  ///  (`labTypesByLab[lab]`) **والقائمةَ العامة** (`labTypes`) — فلا تراجعَ
  ///  يعيدها. وإن فرغت قائمةُ المختبر تُكتب **فارغةً صراحةً** (لا تُحذف
  ///  المفتاحُ فيتراجع للعامة) — فالفراغُ قرارٌ محفوظٌ لا غيابٌ يُملأ.
  void _deleteLabType(int i) {
    if (i < 0 || i >= labTypeCtls.length) return;
    final name = labTypeCtls[i].$1.text.trim();
    labTypeCtls[i].$1.dispose();
    labTypeCtls[i].$2.dispose();
    setState(() => labTypeCtls.removeAt(i));
    if (labTypesEditLab.isEmpty) return;
    final remaining = [
      for (final (a, b) in labTypeCtls)
        if (a.text.trim().isNotEmpty)
          {'name': a.text.trim(), 'defaultPrice': jsNumOr0(b.text)},
    ];
    _update((c) {
      // ① قائمة المختبر: تُكتب كما هي (حتى لو فارغة — فالفراغ قرارٌ محفوظ).
      final byLab = c['labTypesByLab'] is Map
          ? Map<String, Object?>.from(c['labTypesByLab'] as Map)
          : <String, Object?>{};
      byLab[labTypesEditLab] = remaining;
      // ② القائمة العامة القديمة: يُحذف منها الاسم نفسُه — فلا تراجعَ يعيده
      //    لمختبرٍ بلا قائمةٍ خاصة (مصدرُ «ترجع مهما حذفت»).
      final global = c['labTypes'] is List
          ? [
              for (final t in c['labTypes'] as List)
                if (t is Map && '${t['name'] ?? ''}'.trim() != name)
                  Map<String, Object?>.from(t),
            ]
          : c['labTypes'];
      return {...c, 'labTypesByLab': byLab, 'labTypes': global};
    });
    _snack('حُذف النوع «$name» نهائياً');
  }

  void _update(JMap Function(JMap cfg) mutate) {
    final cfg = Map<String, Object?>.from(ref.read(appConfigProvider));
    // v30 — نمرّر اللقطة الأساس: يُكتب ما غيّرته هذه الشاشة فقط، فلا
    // تُرجَع قيمة قديمة فوق تعديل جهاز آخر وصل بين القراءة والحفظ.
    final next = mutate(Map<String, Object?>.from(cfg));
    ref.read(reposProvider).settings.set('app.config', next, configBase: cfg);
    // التفضيل المرئي وقت/أرقام يُطبّق فور تبديله، حتى لو كانت شاشة
    // الحجوزات ب route أعلى من الصدفة ولم تُعد الصدفة بناء نفسها بعد.
    applyDisplayPrefs(next);
    ref.read(configRevProvider.notifier).state++;
    setState(() {});
  }

  /// v30 — حذف عنصر قائمة **بنداء صريح** (شاهد قبر على صفه): حتمي على
  /// كل الأجهزة، ولا يمكن لحفظ من لقطة قديمة أن يمحو عنصراً أضافه غيرنا.
  void _removeItem(List<String> path, Object? item) {
    ref.read(reposProvider).settings.configRemoveItem(path, item);
    ref.read(configRevProvider.notifier).state++;
    setState(() {});
  }

  /// إضافة عنصر قائمة (صف مستقل ⇒ إضافتان من جهازين تنجوان معاً).
  void _addItem(List<String> path, Object? item) {
    ref.read(reposProvider).settings.configAddItem(path, item);
    ref.read(configRevProvider.notifier).state++;
    setState(() {});
  }

  /// م377 — [actionLabel]/[onAction] تمريرٌ محضٌ إلى قناةٍ **موجودةٍ سلفاً**
  /// في `AppToastHandle.show` و`showAppToast` ولم تكن مستعملةً هنا. فصار
  /// «أعد المحاولة» **زرّاً يُضغط** لا كلمةً في نصّ — وهو أنفعُ استعمالٍ
  /// لعلم النجاح من تلوينٍ يقتضي تعديلَ ودجةٍ مشتركة.
  void _snack(String msg, {String? actionLabel, VoidCallback? onAction}) {
    final h = _messenger;
    if (h != null) {
      h.show(msg, actionLabel: actionLabel, onAction: onAction);
    } else {
      showAppToast(context, msg, actionLabel: actionLabel, onAction: onAction);
    }
  }

  /// م377 — استرجاعُ الأرشيف البارد. **استُخرج من `onPressed`** لسببٍ واحد:
  /// زرُّ «إعادة المحاولة» في الإشعار يحتاج أن ينادي المسارَ نفسَه — ونسخُه
  /// في موضعَين يجعل النسختين تتباعدان (درسُ م205/م212 في هذا المشروع).
  Future<void> _restoreArchive() async {
    final arch = ref.read(coldArchiveProvider);
    if (arch == null) return;
    _snack('جاري الاسترجاع من الأرشيف…');
    // 🔴 كان النداءُ بلا حرسٍ: أيُّ استثناءٍ يخرج من `restore()` (كتابةُ
    // حالةٍ، قاعدةٌ مقفولة) يترك المستخدمَ على «جاري الاسترجاع…» **بلا
    // نهايةٍ ولا خبر** — طريقٌ مسدودٌ صامتٌ، وهو أسوأُ «الحجب بلا مخرج».
    ArchiveRestoreResult? r;
    try {
      r = await arch.restore();
    } catch (_) {
      // لا نطبع نصَّ الاستثناء: يحمل تفاصيلَ بنيةٍ لا تعني المستخدمَ
      // (قاعدةُ م94)، والتشخيصُ يذهب إلى مساره لا إلى الشاشة.
    }
    if (!mounted) return;
    // ترطيبُ صفوفٍ يستوجب تحديثَ الإسقاطات (كما بعد السحب).
    ref.read(patientsRevProvider.notifier).state++;
    ref.read(configRevProvider.notifier).state++;
    ref.read(_archiveRev.notifier).state++;
    if (r == null) {
      _snack(
        'تعذّر إتمام الاسترجاع. أعد تشغيل التطبيق ثمّ أعد المحاولة.',
        actionLabel: 'إعادة المحاولة',
        onAction: _restoreArchive,
      );
      return;
    }
    // `r.ok` كان **لا يُقرأ إطلاقاً**: الفشلُ يُرسم بنفس الشريط المحايد
    // تماماً كالنجاح. والآن يحمل الفشلُ **زرَّ إعادةٍ حقيقياً** — مخرجٌ
    // يُضغط لا كلمةٌ تُقرأ (والقناةُ موجودةٌ في `showAppToast` سلفاً).
    _snack(
      r.reason,
      actionLabel: r.ok ? null : 'إعادة المحاولة',
      onAction: r.ok ? null : _restoreArchive,
    );
  }

  List<String> _list(JMap cfg, String key) =>
      cfg[key] is List ? [for (final e in cfg[key] as List) '$e'] : <String>[];

  /// تطبيع وقت HH:MM بتسامح (يقبل «9»، «9:5»، «09:05») — يعيد [fallback]
  /// عند التعذّر، ويقصّ الساعة 0-23 والدقيقة 0-59.
  String _normHHMM(String raw, String fallback) {
    final m = RegExp(r'^\s*(\d{1,2})\s*[:.]?\s*(\d{1,2})?\s*$').firstMatch(raw);
    if (m == null) return fallback;
    final h = int.parse(m.group(1)!).clamp(0, 23);
    final mi = int.tryParse(m.group(2) ?? '0')?.clamp(0, 59) ?? 0;
    return '${h.toString().padLeft(2, '0')}:${mi.toString().padLeft(2, '0')}';
  }

  JMap _dc(JMap cfg) {
    final v = cfg['dcConfirm'];
    final m = v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
    return {
      for (final (key, _, _) in dcItems) ...{
        '${key}On': m['${key}On'] != false,
        '${key}Dur': jsNumOr0(jsOr(m['${key}Dur'], 3)),
      },
    };
  }

  @override
  Widget build(BuildContext context) {
    final staff = ref.watch(currentStaffProvider);
    final auth = ref.watch(authProvider);
    final access = resolveSettingsDestination(
      cloudConfigured: ref.watch(cloudConfigProvider) != null,
      signedIn: auth is SignedIn,
      membership: ref.watch(membershipProvider).membership,
      staffSession: staff != null,
      staffAdmin: staffIsAdmin(staff),
    );
    if (access == SettingsDestination.account) {
      return const ClinicMemberAccountScreen();
    }
    if (access == SettingsDestination.staffAccount) {
      return const StaffAccountScreen();
    }

    final cfg = ref.watch(appConfigProvider);
    _seed(cfg);

    // م46/v24 — الخلفية فاتحة كما كانت، والشريط العلوي وحده نسخة حرفية
    // من هيدر الصدفة (عبدالكريم): تدرج الهوية نفسه بنفس الحشوات، يبدأ
    // من أول بكسل خلف شريط النظام الشفاف — لون واحد متصل بلا فاصل.
    //
    // م92 — «قائمة رئيسية ← صفحة قسم»: الهيدر واحدٌ يبدّل عنوانه ووجهةَ
    // رجوعه، والجسم يتبادل بين قائمة الأقسام وصفحة القسم المفتوح.
    // زرُّ رجوع النظام يغلق القسمَ أولاً (PopScope) — كسلوك المراسلات.
    final section = openSection == null
        ? null
        : _sections.firstWhere((s) => s.id == openSection);
    // م163 — النمط أ «الصندوق الناعم» (قرار المالك): سمة حقول مركزية
    // تعيد تصميم كل حقول الإعدادات وقوائمها دفعةً واحدة — خلفية ناعمة
    // وزوايا 12 بلا خط سفلي، وإطار أخضر رقيق عند التركيز. لا مساس بأي
    // منطق أو مفاتيح.
    final inputTheme = Theme.of(context).copyWith(
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: GlassColors.active(context)
            ? GlassColors.of(context).surface2.withValues(alpha: .72)
            : GlassColors.of(context).ink.withValues(alpha: .045),
        hintStyle: TextStyle(fontSize: 12, color: GlassColors.of(context).mut2),
        labelStyle: TextStyle(fontSize: 12, color: GlassColors.of(context).mut),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 10,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          // حدٌّ شعري خفيف يمنح الصندوق تعريفاً على خلفية البطاقة.
          borderSide: BorderSide(
            color: GlassColors.of(context).line,
            width: .7,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: GlassColors.of(context).brand600,
            width: 1.3,
          ),
        ),
      ),
    );
    return PopScope(
      canPop: section == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && mounted) _closeSection();
      },
      child: Theme(
        data: inputTheme,
        child: Scaffold(
          body: Column(
            children: [
              Container(
                key: const Key('settings-header'),
                decoration: BoxDecoration(
                  gradient: GlassColors.of(context).brandGradient,
                ),
                padding: EdgeInsets.only(
                  top: MediaQuery.paddingOf(context).top + 10,
                  bottom: 10,
                  left: 12,
                  right: 12,
                ),
                child: Row(
                  children: [
                    section == null
                        ? BackButton(
                            color: Colors.white,
                            onPressed: () => Navigator.of(context).maybePop(),
                          )
                        : BackButton(
                            key: const Key('settings-section-back'),
                            color: Colors.white,
                            onPressed: _closeSection,
                          ),
                    Expanded(
                      child: Text(
                        section?.title ?? 'الإعدادات',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 48), // موازنة زر الرجوع.
                  ],
                ),
              ),
              Expanded(
                // انتقالٌ ناعم بإيقاع حركة التطبيق (تلاشٍ + انزياح خفيف).
                child: AnimatedSwitcher(
                  duration:
                      GlassColors.active(context) &&
                          MediaQuery.of(context).disableAnimations
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, .015),
                        end: Offset.zero,
                      ).animate(anim),
                      child: child,
                    ),
                  ),
                  child: section != null
                      ? ListView(
                          key: ValueKey('section-${section.id}'),
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 60),
                          children: [section.body(cfg)],
                        )
                      : ListView(
                          key: const ValueKey('settings-hub'),
                          padding: const EdgeInsets.fromLTRB(8, 6, 8, 60),
                          children: [
                            // م124 — بطاقة حساب الموظف أعلى الإعدادات (ترتيب الهيدر):
                            // التبديل والخروج انتقلا هنا من زر الترويسة المحذوف.
                            if (ref.watch(currentStaffProvider) != null) ...[
                              _glass(child: const StaffAccountCard()),
                              const SizedBox(height: 6),
                            ],
                            for (final s in _sections) _hubRow(s),
                            // م64 — مجموعة «السحابة والترحيل» أُزيلت: الاتصال السحابي
                            // يُبنى وقت البناء (dart-define) ومحرك المزامنة يعمل تلقائياً
                            // بلا حاجة لمحرر داخل التطبيق أو أداة ترحيل.

                            // ── تسجيل الخروج ──
                            const SizedBox(height: 6),
                            _glass(
                              child: SizedBox(
                                width: double.infinity,
                                child: TextButton.icon(
                                  key: const Key('logout-btn'),
                                  style: TextButton.styleFrom(
                                    foregroundColor:
                                        (GlassColors.active(context)
                                        ? GlassColors.of(context).red
                                        : const Color(0xFFFF4455)),
                                    backgroundColor: const Color(
                                      0xFFFF4455,
                                    ).withValues(alpha: .1),
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  onPressed: _confirmLogout,
                                  icon: const Icon(
                                    Icons.logout_rounded,
                                    size: 17,
                                  ),
                                  label: const Text(
                                    'تسجيل الخروج',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),

                            // م94 — بطاقةُ البريد المستقلة أُزيلت (طلب المالك): البريد
                            // وإدارتُه صارا داخل قسم «إعدادات الحساب» نفسه، وبطاقتا الحالة
                            // والدعم انتقلتا إلى قسم «حول التطبيق» — فلا يبقى هنا إلا الخروج.
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ═══ م94 — جسم قسم «حول التطبيق» ═══

  /// نسخة التطبيق وحالة المزامنة (v28) + التواصل مع المطور — كانتا
  /// بطاقتين أسفل القائمة الرئيسية وانتقلتا قسماً مستقلاً بطلب المالك.
  // ignore: unused_element_parameter
  Widget _aboutBody(JMap cfg) {
    // م179 — بطاقة «حالة التطبيق والمزامنة» أُلغيت (قرار المالك): زالت
    // أسطر آخر مزامنة والتغييرات غير المدفوعة. ويبقى **سطر نسخة التطبيق**
    // (مرجع التحقق من تطابق الأجهزة) و**تنبيه الصفوف المحجورة** الذي
    // أعاده المالك — لكنه الآن بطاقةٌ مستقلة **لا تظهر إلا عند وجود
    // محجورٍ فعلاً** (صفر محجور = لا شيء على الشاشة إطلاقاً).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ── تنبيه الصفوف المحجورة (م77) — عند وجودها فقط ──
        _quarantineGlass(),
        // ── نسخة التطبيق ──
        _glass(
          child: Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 16,
                color: GlassColors.of(context).brandIcon,
              ),
              const SizedBox(width: 6),
              Text(
                'نسخة التطبيق',
                style: TextStyle(
                  fontSize: 12,
                  color: GlassColors.of(context).mut2,
                ),
              ),
              const Spacer(),
              Text(
                // م196 — النسخة **الحقيقية المثبَّتة** لا ثابتاً يدوياً.
                appVersionLabel,
                key: const Key('appinfo-version'),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: GlassColors.of(context).brandText,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),

        // ── م275 — تحديثات التطبيق: تحقّقٌ يدويٌّ + مفتاحُ زرِّ التحميل ──
        // موضعُها هنا مقصود: من يبحث عن نسخته يبحث عنها في «حول التطبيق».
        // وهي **البابُ الذي يجعل تكرارَ التنبيه مقبولاً** — تنبيهٌ يُغلَق
        // بلا طريقٍ للعودة إليه ميزةٌ نصفُ مصنوعة.
        _glass(child: const AppUpdateCard()),

        // ── م179 — التواصل مع المطور: واتساب + بريد بهوية التطبيق ──
        // بطاقة زجاجية بترويسة ذهبية وزرَّين متساويَي المقاس: الأول بلون
        // واتساب الرسمي والثاني بلون العلامة — أيقونة + عنوان + العنوان
        // الفعلي أسفلها، بزوايا 14 وحدٍّ شعري بلون الزر (هوية البطاقات).
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.support_agent_rounded,
                    size: 17,
                    color: GlassColors.of(context).goldDark,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'التواصل مع المطور',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: GlassColors.of(context).brandText,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: _contactTile(
                        key: const Key('support-wa'),
                        icon: Icons.chat_rounded,
                        title: 'واتساب',
                        value: '0919292258',
                        color: const Color(0xFF25D366),
                        onTap: () => _openUri('https://wa.me/218919292258'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _contactTile(
                        key: const Key('support-mail'),
                        icon: Icons.alternate_email_rounded,
                        title: 'البريد',
                        value: kDeveloperEmail,
                        color: GlassColors.of(context).brand600,
                        onTap: () => _openUri('mailto:$kDeveloperEmail'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// م179/ب — تنبيه الصفوف المحجورة (م77) عاد بطلب المالك، بصيغته
  /// الأضيق: بطاقةٌ مستقلة **لا تُبنى أصلاً إلا عند وجود محجورٍ فعلاً**
  /// (عناصر أخفقت ثماني مرات فتوقف المحرك عن محاولتها). صفر محجور =
  /// لا شيء على الشاشة — لا ضجيج على الحالة السليمة. زر «أعد المحاولة»
  /// هو المقبض الوحيد لـ retryFailedAndSync (الآلية القائمة والمختبَرة).
  Widget _quarantineGlass() {
    ref.watch(_archiveRev); // إعادة البناء بعد إعادة المحاولة
    var quarantined = 0;
    try {
      quarantined = ref.read(syncEngineProvider).getEngineStatus().quarantined;
    } catch (_) {
      /* أفضل جهد — وضع محلي أو محرك غير جاهز */
    }
    if (quarantined <= 0) return const SizedBox.shrink();
    return _glass(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: 15,
                color: GlassColors.of(context).red,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  // م206 — الصيغةُ السابقة («عنصراً تحتاج انتباهاً») تُقلق
                  // ولا تُخبر: لا تقول ما العنصر، ولا أن البيانات سليمة،
                  // ولا ما على المالك فعله. فصارت تشرح الثلاثة صريحاً.
                  '$quarantined تعديلاً محفوظاً على هذا الجهاز لم يصل '
                  'الخادم بعد عدة محاولات، فتوقّف الإرسال التلقائي. '
                  'لا شيء ضائع — اضغط «أعد المحاولة» لإرساله الآن.',
                  key: const Key('quarantine-notice'),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: GlassColors.of(context).red,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const Key('quarantine-retry'),
              onPressed: () async {
                // م211 — الصدقُ بالنتيجة لا بالنية: كانت الرسالةُ تعلن
                // «أُعيدت المحاولة» دائماً بينما الدورةُ (بلا force حينها)
                // يبتلعها التراجعُ فلا يُرسَل شيء. الآن الدورةُ قسرية
                // والرسالةُ من نتيجتها الفعلية.
                var ok = false;
                try {
                  ok = (await ref.read(syncEngineProvider).retryFailedAndSync())
                      .ok;
                } catch (_) {
                  /* أفضل جهد */
                }
                if (mounted) {
                  _snack(
                    ok
                        ? 'أُعيد إرسال العناصر المتوقفة'
                        : 'ما زال الإرسال متعذراً — تحقق من الاتصال',
                  );
                  ref.read(_archiveRev.notifier).state++;
                  setState(() {});
                }
              },
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('أعد المحاولة', style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }

  /// م179 — فتح رابطٍ خارجي بأفضل جهد مع إبلاغ فشلٍ صريح (لا صمت).
  Future<void> _openUri(String uri) async {
    try {
      final ok = await launchUrl(
        Uri.parse(uri),
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) _snack('تعذّر فتح التطبيق المطلوب');
    } catch (_) {
      if (mounted) _snack('تعذّر فتح التطبيق المطلوب');
    }
  }

  /// م179 — بلاطة تواصل: أيقونة في مربع ملوّن + عنوان + القيمة، بخلفية
  /// 8٪ من لون القناة وحدٍّ 22٪ وزوايا 14 — توأم بطاقات الأقسام.
  Widget _contactTile({
    required Key key,
    required IconData icon,
    required String title,
    required String value,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Material(
      color: color.withValues(alpha: .08),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: color.withValues(alpha: .22)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 18, color: color),
              ),
              const SizedBox(height: 7),
              Text(
                title,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: color,
                ),
              ),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  value,
                  maxLines: 1,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ═══ م92 — سجلّ الأقسام وصفوف القائمة الرئيسية ═══

  /// سجلّ الأقسام العشرة: القائمة الرئيسية تُبنى منه (أيقونة + عنوان +
  /// سطر وصفٍ يلخّص محتوى القسم **فعلياً** — لا شعارات عامة)، وصفحة
  /// القسم تستدعي جسمه القائم كما هو بلا أي تعديل.
  ///
  /// الأجسام تُستدعى كسولاً كما في م82: القائمة الرئيسية لا تبني قسماً
  /// واحداً، وصفحة القسم تبني قسمها وحده.
  List<
    ({
      String id,
      IconData icon,
      Color? iconColor,
      String title,
      String sub,
      Widget Function(JMap) body,
    })
  >
  get _sections => [
    // المرحلة د — «الاشتراك والترخيص»: للحسابات السحابية وحدها (بلا اتصال
    // لا اشتراكَ يُعرض). في المقدّمة لأهميته.
    if (ref.read(cloudConfigProvider) != null)
      (
        id: 'subscription',
        icon: Icons.workspace_premium_rounded,
        iconColor: GlassColors.of(context).gold,
        title: 'الاشتراك والترخيص',
        sub: 'خطتك وحالتها، التخزين والأجهزة، التجديد والترقية',
        body: (_) => const SubscriptionSection(),
      ),
    (
      id: 'center',
      icon: Icons.apartment_rounded,
      iconColor: null,
      title: 'معلومات المركز',
      sub: 'اسم المركز أو الطبيب، شعار التقرير، عملة الدفع',
      body: _centerBody,
    ),
    (
      id: 'clinic',
      icon: Icons.medical_services_rounded,
      iconColor: null,
      title: 'العيادات والمعالجات',
      sub: 'العيادات، المعالجات وأسعارها، المعالجة الافتراضية، طرق الدفع',
      body: _clinicBody,
    ),
    (
      id: 'medical',
      icon: Icons.medical_information_rounded,
      iconColor: null,
      title: 'الملف الطبي',
      sub: 'قائمةُ الأمراض العامة في بطاقة المريض — إضافةٌ وتعديلٌ وحذف',
      body: _medicalBody,
    ),
    (
      id: 'rates',
      icon: Icons.percent_rounded,
      iconColor: null,
      title: 'نسب الطبيب',
      sub: 'نسبة الطبيب من المعالجات الخاصة لكل عيادة',
      body: _ratesBody,
    ),
    (
      id: 'booking',
      icon: Icons.event_note_rounded,
      iconColor: null,
      title: 'نظام الحجز',
      sub: 'التقليدي أو الدور، حساب الوقت المتوقع، رسالة الدور الجاهزة',
      body: _bookingBody,
    ),
    if (ref.watch(clinicAccountsVisibleProvider))
      (
        id: 'booking-alerts',
        icon: Icons.notifications_active_rounded,
        iconColor: null,
        title: 'تنبيهات حجوزات العيادات',
        sub: 'إرسال التنبيه تلقائياً عند إضافة حجز جديد',
        body: (_) => const BookingAlertPreferencesSection(),
      ),
    // م425 — «الطابعة»: اختيار طابعة البلوتوث الحرارية واختبار طباعة.
    (
      id: 'printer',
      icon: Icons.qr_code_2_rounded,
      iconColor: null,
      title: 'الطابعة',
      sub: 'اختيار طابعة البلوتوث الحرارية واختبار طباعة لاصقة QR',
      body: _printerBody,
    ),
    (
      id: 'camera-scan',
      icon: Icons.qr_code_scanner_rounded,
      iconColor: null,
      title: 'مسح الكاميرا',
      sub: 'فتح ملف المريض تلقائياً عند قراءة رمز QR داخل الإطار',
      body: _cameraScanBody,
    ),
    (
      id: 'protect',
      icon: Icons.shield_rounded,
      iconColor: null,
      title: 'الحماية والتأكيدات',
      sub: 'قفل الدخول، البصمة، رمز القفل، تأكيدات الحذف المزدوجة',
      body: _protectBody,
    ),
    // م-تكافؤ — قسم رئيسي مستقل (قرار المالك): كان مدفوناً في «المظهر».
    (
      id: 'staff',
      icon: Icons.manage_accounts_rounded,
      iconColor: null,
      title: 'الموظفون والصلاحيات',
      sub: 'تفعيل نظام الموظفين، الحسابات والصلاحيات، سجل النشاط',
      body: _staffBody,
    ),
    (
      id: 'notif',
      icon: Icons.notifications_rounded,
      iconColor: null,
      title: 'الإشعارات',
      sub: 'تذكير مواعيد اليوم والغد عند فتح التطبيق',
      body: _notifBody,
    ),
    (
      id: 'expenses',
      icon: Icons.account_balance_wallet_rounded,
      iconColor: null,
      title: 'المصروفات والرواتب',
      sub: 'سياسة ترحيل المتبقّي من الرواتب',
      body: _expensesBody,
    ),
    (
      id: 'theme',
      icon: Icons.dark_mode_rounded,
      iconColor: null,
      title: 'المظهر والعرض',
      sub: 'المظهر، حجم الخط، شريط التبويبات، الزر العائم، شارة الديون',
      body: _themeBody,
    ),
    // م388 — «أرقام الملفّات»: كم بلا رقم، وأيُّ رقمٍ تكرّر. **إخبارٌ لا
    //  حسم** — قرارُ المالك: «دون دمجٍ تلقائيٍّ للملفّات».
    (
      id: 'filecodes',
      icon: Icons.qr_code_2_rounded,
      iconColor: null,
      title: 'أرقام الملفات',
      sub: 'الملفات بلا رقم، والأرقام المتكررة بين ملفين',
      body: (_) => const FileCodesSection(),
    ),
    (
      id: 'storage',
      icon: Icons.cloud_rounded,
      iconColor: null,
      title: 'التخزين والنسخ الاحتياطي',
      sub: 'الأرشفة الباردة، المزامنة، النسخ الاحتياطي',
      body: _storageBody,
    ),
    (
      id: 'wa',
      icon: Icons.chat_rounded,
      iconColor: const Color(0xFF25D366),
      title: 'قوالب رسائل واتساب',
      sub: 'قوالب جاهزة باسم المريض والعيادة للتذكير والمتابعة',
      body: _waBody,
    ),
    (
      id: 'labs',
      icon: Icons.biotech_rounded,
      iconColor: null,
      title: 'إعدادات المختبرات',
      sub: 'قائمة المختبرات، أنواع التركيبات وأسعارها',
      body: _labsBody,
    ),
    // م93 — «إعدادات الحساب»: أسفل المختبرات، للحسابات السحابية وحدها
    // (بلا اتصالٍ سحابي لا حسابَ يُدار). المنطق في AccountAdmin؛
    // الجسم واجهةٌ صرفة في account_section.dart.
    if (ref.read(accountAdminProvider) != null)
      (
        id: 'account',
        icon: Icons.manage_accounts_rounded,
        iconColor: null,
        title: 'إعدادات الحساب',
        sub: 'البريد، كلمة المرور، حذف الحساب',
        body: (_) => const AccountSection(),
      ),
    // م-عزل (المرحلة 10) — «حسابات العيادات»: للمالك وحده (يُخفى عن أيّ
    // عضو وفي الوضع المحلي). واجهةٌ صرفة في clinic_accounts_section.dart —
    // هاتفاً وسطح مكتب (الشاشةُ نفسُها، `isDesktopUi` يختار التخطيط فقط).
    if (ref.watch(clinicAccountsVisibleProvider))
      (
        id: 'clinic-accounts',
        icon: Icons.groups_rounded,
        iconColor: null,
        title: 'حسابات العيادات',
        sub: 'إنشاء حسابٍ لكل عيادة، تحديد عياداته، إيقافه أو إعادة كلمة مروره',
        body: (_) => const ClinicAccountsSection(),
      ),
    // م94 — «حول التطبيق»: بطاقتا «حالة التطبيق والمزامنة» (v28)
    // و«التواصل مع المطور» انتقلتا من أسفل القائمة إلى هنا (طلب
    // المالك) — فلا يبقى أسفل الصفوف إلا زرّ تسجيل الخروج.
    (
      id: 'about',
      icon: Icons.info_outline_rounded,
      iconColor: null,
      title: 'حول التطبيق',
      sub: 'نسخة التطبيق، حالة المزامنة، التواصل مع المطور',
      body: _aboutBody,
    ),
  ];

  /// صفُّ القائمة الرئيسية — نمط قوائم المراسلات بهوية التطبيق: أيقونة
  /// داخل قرصٍ بلون العلامة الباهت، عنوانٌ عريض، وسطرُ وصفٍ رمادي.
  /// المفتاح `group-$id` نفسه القديم فتبقى مسالك الاختبارات كما هي،
  /// والنقر يفتح صفحة القسم بدل طيّ الأكورديون.
  Widget _hubRow(
    ({
      String id,
      IconData icon,
      Color? iconColor,
      String title,
      String sub,
      Widget Function(JMap) body,
    })
    s,
  ) {
    final tint = s.iconColor ?? GlassColors.of(context).brand600;
    return InkWell(
      key: Key('group-${s.id}'),
      borderRadius: BorderRadius.circular(14),
      onTap: () => setState(() => openSection = s.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: tint.withValues(alpha: .10),
              ),
              child: s.id == 'labs'
                  ? LabLogo(size: 19, color: tint)
                  : Icon(s.icon, size: 19, color: tint),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.title,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s.sub,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.35,
                      color: GlassColors.of(context).mut2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _glass({required Widget child}) => Container(
    width: double.infinity,
    margin: const EdgeInsets.symmetric(vertical: 5),
    padding: const EdgeInsets.all(13),
    decoration: BoxDecoration(
      color:
          GlassColors.active(context) &&
              !MediaQuery.of(context).highContrast &&
              !MediaQuery.of(context).disableAnimations
          ? GlassColors.of(context).surface2.withValues(alpha: .88)
          : GlassColors.of(context).surface2,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: GlassColors.of(context).line),
    ),
    child: Material(type: MaterialType.transparency, child: child),
  );

  Widget _secH(String s) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      children: [
        Container(
          width: 4,
          height: 14,
          decoration: BoxDecoration(
            color: GlassColors.of(context).gold,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          s,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
        ),
      ],
    ),
  );

  /// حقل + زر حفظ ذهبي (نمط الأصل السطري).
  Widget _inputSave(
    Key key,
    TextEditingController ctl,
    String hint,
    VoidCallback onSave, {
    Key? saveKey,
  }) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            key: key,
            controller: ctl,
            decoration: InputDecoration(isDense: true, hintText: hint),
          ),
        ),
        const SizedBox(width: 8),
        FilledButton(
          key: saveKey,
          style: FilledButton.styleFrom(
            backgroundColor: GlassColors.of(context).gold,
            foregroundColor: GlassColors.of(context).brand900,
            visualDensity: VisualDensity.compact,
          ),
          onPressed: onSave,
          child: const Text('حفظ', style: TextStyle(fontSize: 12)),
        ),
      ],
    );
  }

  Widget _toggleRow(
    String title,
    String sub,
    bool value,
    void Function(bool) onChanged, {
    Key? key,
  }) {
    return _glass(
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (sub.isNotEmpty)
                  Text(
                    sub,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: GlassColors.of(context).mut2,
                    ),
                  ),
              ],
            ),
          ),
          Switch(key: key, value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  // ═══ 1) معلومات المركز ═══

  Widget _centerBody(JMap cfg) {
    // م264/د-8أ — الشعارُ لم يعد داخل كتلة الإعدادات (ميغابايتٌ لكلِّ قراءة).
    final logo = ref.watch(clinicLogoProvider);
    return Column(
      children: [
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('اسم المركز'),
              _inputSave(
                const Key('center-name-input'),
                centerCtl,
                'DENTSHINE',
                saveKey: const Key('center-name-save'),
                () {
                  _update((c) => {...c, 'centerName': centerCtl.text.trim()});
                  _snack('تم الحفظ');
                },
              ),
            ],
          ),
        ),
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('شعار طباعة التقرير'),
              if (logo.startsWith('data:'))
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: GlassColors.of(context).surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: GlassColors.of(context).line),
                      ),
                      child: _logoImage(logo),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      key: const Key('logo-remove'),
                      style: TextButton.styleFrom(
                        foregroundColor: GlassColors.of(context).red,
                      ),
                      onPressed: () {
                        _update((c) => {...c, 'logo': ''});
                        _snack('تم حذف الشعار');
                      },
                      child: const Text(
                        '✕ حذف',
                        style: TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const Key('logo-upload'),
                  onPressed: () async {
                    final picked = await chooseLogoImage(context, ref);
                    if (picked == null) return;
                    final dataUrl = logoDataUrlFromPick(picked);
                    if (dataUrl == null) {
                      _snack('اختر صورة PNG أو JPG صالحة');
                      return;
                    }
                    _update((c) => {...c, 'logo': dataUrl});
                    _snack('تم حفظ الشعار');
                  },
                  icon: const Icon(Icons.upload_rounded, size: 15),
                  label: const Text(
                    'اختيار مصدر الشعار',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
              Text(
                'PNG/JPG — يظهر قرب اسم المركز في أعلى ملف المريض المطبوع',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
            ],
          ),
        ),
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('عملة الدفع'),
              _inputSave(
                const Key('currency-input'),
                currencyCtl,
                'د.ل',
                saveKey: const Key('currency-save'),
                () => unawaited(_saveCurrencyWithGuard()),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _logoImage(String dataUrl) {
    try {
      final i = dataUrl.indexOf('base64,');
      if (i < 0 || dataUrl.contains('svg')) {
        return Icon(
          Icons.image_rounded,
          size: 34,
          color: GlassColors.of(context).faint,
        );
      }
      return Image.memory(
        base64Decode(dataUrl.substring(i + 7)),
        height: 44,
        fit: BoxFit.contain,
      );
    } catch (_) {
      return Icon(
        Icons.broken_image_rounded,
        size: 34,
        color: GlassColors.of(context).faint,
      );
    }
  }

  // ═══ 2) العيادات والمعالجات ═══

  /// م345 — **الأمراضُ العامة قابلةٌ للتعديل** (طلبُ المالك 2026-09-03).
  ///
  /// كانت ثابتةً في الكود (8 عناصر). صارت في `config.medConditions` وتتزامن
  /// كقائمةٍ واحدة (LWW — فالحذفُ يصل الأجهزةَ الأخرى). أوّلُ تعديلٍ يبدأ من
  /// الافتراضيات الثمانية فلا يفقد المالكُ شيئاً. وحذفُ مرضٍ من القائمة **لا
  /// يمحو ما سُجّل للمرضى**: يبقى في بطاقتهم موسوماً «سابق».
  void _writeMedConditions(JMap cfg, List<String> list) {
    final repos = ref.read(reposProvider);
    repos.settings.set('app.config', {
      ...cfg,
      kMedConditionsCfgKey: list,
    }, configBase: cfg);
    _configRev?.state++;
    if (!mounted) return;
    setState(() {});
  }

  Widget _medicalBody(JMap cfg) {
    final list = medConditionsOf(cfg);
    Widget row(Widget content, {required List<Widget> actions}) => Container(
      margin: const EdgeInsets.symmetric(vertical: 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: GlassColors.of(context).line),
      ),
      child: Row(
        children: [
          Expanded(child: content),
          ...actions,
        ],
      ),
    );

    return Column(
      children: [
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('الأمراض العامة'),
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'تظهر رقائقَ في بطاقة «المعلومات الطبية» للمريض. حذفُ مرضٍ '
                  'من هنا لا يمحوه ممّن سُجّل له — يبقى في بطاقته موسوماً «سابق».',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: GlassColors.of(context).mut,
                  ),
                ),
              ),
              for (var i = 0; i < list.length; i++)
                editingMedIdx == i
                    ? row(
                        TextField(
                          key: const Key('medcond-edit'),
                          controller: medCondEditCtl,
                          autofocus: true,
                          style: const TextStyle(fontSize: 12),
                          decoration: const InputDecoration(isDense: true),
                          onSubmitted: (_) => _commitMedRename(cfg, list, i),
                        ),
                        actions: [
                          TextButton(
                            key: const Key('medcond-edit-save'),
                            onPressed: () => _commitMedRename(cfg, list, i),
                            child: const Text(
                              'حفظ',
                              style: TextStyle(fontSize: 11),
                            ),
                          ),
                          TextButton(
                            onPressed: () =>
                                setState(() => editingMedIdx = null),
                            child: const Text(
                              'إلغاء',
                              style: TextStyle(fontSize: 11),
                            ),
                          ),
                        ],
                      )
                    : row(
                        Text(list[i], style: const TextStyle(fontSize: 12.5)),
                        actions: [
                          IconButton(
                            key: Key('medcond-edit-${list[i]}'),
                            tooltip: 'تعديل الاسم',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() {
                              editingMedIdx = i;
                              medCondEditCtl.text = list[i];
                            }),
                            icon: Icon(
                              Icons.edit_rounded,
                              size: 16,
                              color: GlassColors.of(context).mut,
                            ),
                          ),
                          IconButton(
                            key: Key('medcond-del-${list[i]}'),
                            tooltip: 'حذف من القائمة',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _writeMedConditions(cfg, [
                              for (var j = 0; j < list.length; j++)
                                if (j != i) list[j],
                            ]),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: GlassColors.of(context).red,
                            ),
                          ),
                        ],
                      ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('medcond-add'),
                      controller: medCondAddCtl,
                      style: const TextStyle(fontSize: 12.5),
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'مرضٌ جديد…',
                      ),
                      onSubmitted: (_) => _commitMedAdd(cfg, list),
                    ),
                  ),
                  TextButton(
                    key: const Key('medcond-add-btn'),
                    onPressed: () => _commitMedAdd(cfg, list),
                    child: const Text('إضافة', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const Key('medcond-reset'),
                  onPressed: () =>
                      _writeMedConditions(cfg, kDefaultMedConditions),
                  icon: const Icon(Icons.restart_alt_rounded, size: 16),
                  label: const Text(
                    'استعادة القائمة الافتراضية',
                    style: TextStyle(fontSize: 11.5),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _commitMedAdd(JMap cfg, List<String> list) {
    final v = medCondAddCtl.text.trim();
    if (v.isEmpty) return;
    if (list.contains(v)) {
      _snack('«$v» موجودٌ في القائمة');
      return;
    }
    medCondAddCtl.clear();
    _writeMedConditions(cfg, [...list, v]);
  }

  void _commitMedRename(JMap cfg, List<String> list, int i) {
    final v = medCondEditCtl.text.trim();
    if (v.isEmpty || v == list[i]) {
      setState(() => editingMedIdx = null);
      return;
    }
    if (list.contains(v)) {
      _snack('«$v» موجودٌ في القائمة');
      return;
    }
    editingMedIdx = null;
    _writeMedConditions(cfg, [
      for (var j = 0; j < list.length; j++) j == i ? v : list[j],
    ]);
  }

  Widget _clinicBody(JMap cfg) {
    final clinics = _list(cfg, 'clinics');
    final services = _list(cfg, 'services');
    final payments = _list(cfg, 'payments');
    final prices = cfg['servicePrices'] is Map
        ? Map<String, Object?>.from(cfg['servicePrices'] as Map)
        : <String, Object?>{};

    Widget itemRow(Widget content, {required List<Widget> actions}) =>
        Container(
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: GlassColors.of(context).surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: GlassColors.of(context).line),
          ),
          child: Row(
            children: [
              Expanded(child: content),
              ...actions,
            ],
          ),
        );

    return Column(
      children: [
        // ── العيادات (إعادة تسمية متعاقبة + حذف + إضافة) ──
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('العيادات'),
              for (var i = 0; i < clinics.length; i++)
                editingClinicIdx == i
                    ? itemRow(
                        TextField(
                          key: const Key('clinic-rename-input'),
                          controller: renameClinicCtl,
                          autofocus: true,
                          style: const TextStyle(fontSize: 12),
                          decoration: const InputDecoration(isDense: true),
                        ),
                        actions: [
                          TextButton(
                            key: const Key('clinic-rename-save'),
                            onPressed: () => _confirmRenameClinic(i, clinics),
                            child: const Text(
                              'حفظ',
                              style: TextStyle(fontSize: 11),
                            ),
                          ),
                          TextButton(
                            onPressed: () =>
                                setState(() => editingClinicIdx = null),
                            child: const Text(
                              'إلغاء',
                              style: TextStyle(fontSize: 11),
                            ),
                          ),
                        ],
                      )
                    : itemRow(
                        Text(
                          clinics[i],
                          style: const TextStyle(fontSize: 12.5),
                        ),
                        actions: [
                          // م170 — قائمة ⋮ تجمع التعديل والحذف (يسار الاسم
                          // في RTL — قرار المالك) بدل زرين متناثرين.
                          //
                          // م210 — وعلى عيادةٍ قراءة-فقط: البندان معطَّلان
                          // بالكامل مع بيان السبب في نصّهما، وبندٌ ثالث
                          // يفتح التنبيه الكامل. فلا يفتح المستخدمُ حقلَ
                          // تحريرٍ ليُصدَم عند الحفظ (وهو ما كان يحدث).
                          PopupMenuButton<String>(
                            key: Key('clinic-menu-$i'),
                            tooltip: 'خيارات العيادة',
                            icon: Icon(
                              Icons.more_vert_rounded,
                              size: 17,
                              color: GlassColors.of(context).mut,
                            ),
                            onSelected: (v) {
                              if (v == 'why-readonly') {
                                _readOnlyClinicNotice();
                              } else if (v == 'rename') {
                                setState(() {
                                  editingClinicIdx = i;
                                  renameClinicCtl.text = clinics[i];
                                });
                              } else if (v == 'delete') {
                                _confirmDeleteClinic(clinics[i]);
                              }
                            },
                            itemBuilder: (_) {
                              final ro = ref
                                  .read(readonlyClinicsProvider)
                                  .contains(clinics[i].trim());
                              return [
                                if (ro)
                                  PopupMenuItem(
                                    key: Key('clinic-readonly-$i'),
                                    value: 'why-readonly',
                                    child: Text(
                                      kReadOnlyClinicTitle,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                        color: GlassColors.of(context).red,
                                      ),
                                    ),
                                  ),
                                PopupMenuItem(
                                  key: Key('clinic-rename-$i'),
                                  value: 'rename',
                                  enabled: !ro,
                                  child: Text(
                                    ro
                                        ? 'تعديل الاسم — غير متاح'
                                        : 'تعديل الاسم',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                                PopupMenuItem(
                                  key: Key('clinic-del-$i'),
                                  value: 'delete',
                                  enabled: !ro,
                                  child: Text(
                                    ro
                                        ? 'حذف العيادة — غير متاح'
                                        : 'حذف العيادة نهائياً',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: ro
                                          ? GlassColors.of(context).mut
                                          : GlassColors.of(context).red,
                                    ),
                                  ),
                                ),
                              ];
                            },
                          ),
                        ],
                      ),
              // ══ م319 — 🔴 **العياداتُ المؤرشفةُ تظهر هنا** ══
              //
              // بلاغُ المالك: «بعد ما عملنا جدد لازم يطلعوا بالعيادات، ولا
              // كيف بدي أحذفهم أو أعدّل عليهم؟» — ولقطتاه تُظهران الفرق:
              // ثمانِ عياداتٍ في السجلات وخمسٌ في الإعدادات.
              //
              // والثلاثُ الزائدة **أسماءٌ قديمةٌ أُرشفت** بخيار «الجديدة
              // فقط» (م170). وكانت تُعرض في السجلات للاطّلاع التاريخيّ
              // **ولا مدخلَ لها في الإعدادات إطلاقاً** ⇒ لا حذفَ ولا
              // استعادة. أي أنّ الأرشفةَ كانت **طريقاً باتجاهٍ واحد**.
              // ══ م324 — قرارُ المالك (2026-09-02): قسمُ «العيادات
              // المؤرشفة» **أُلغي**.
              //
              // بلاغُه: «أحسّه تعقيداً زائداً … الغِ خيار عيادات مؤرشفة».
              // وإعادةُ التسمية صارت **فعلاً واحداً** ينقل كلَّ شيءٍ للاسم
              // الجديد، فلا يبقى اسمٌ قديمٌ يُدار أصلاً.
              //
              // 🔴 وما زال `archivedClinicsOf` مقروءاً في الخزينة وبطاقات
              // المكتب (عرضُ أشهرٍ قديمة) — تُرك عمداً: قائمةٌ فارغةٌ لا
              // تضرّ، وحذفُه يكسر عرضَ حساباتٍ قديمةٍ إن وُجدت.
              const SizedBox(height: 4),
              _inputSave(
                const Key('new-clinic-input'),
                newClinicCtl,
                'اسم عيادة جديدة',
                saveKey: const Key('add-clinic'),
                () {
                  final v = newClinicCtl.text.trim();
                  if (v.isEmpty) return;
                  // المرحلة ب — حد العيادات: لا تجاوز max_clinics (0 = بلا حدّ).
                  final max = ref
                      .read(licenseServiceProvider)
                      .cachedMaxClinics();
                  if (max > 0 && clinics.length >= max) {
                    showAppToast(
                      context,
                      'خطتك تسمح بـ$max '
                      '${max == 1 ? 'عيادة واحدة' : 'عيادات'} فقط. '
                      'رقِّ خطتك لإضافة المزيد.',
                    );
                    return;
                  }
                  _addItem(const ['clinics'], v);
                  newClinicCtl.clear();
                },
              ),
            ],
          ),
        ),

        // ── المعالجات (سعر لكل معالجة) ──
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('المعالجات'),
              for (var i = 0; i < services.length; i++)
                itemRow(
                  Text(services[i], style: const TextStyle(fontSize: 12.5)),
                  actions: [
                    // م181 — «تركيبات» بلا حقل سعر نهائياً (قرار المالك):
                    // سعرها متغيّر بطبيعته (وحدات × سعر نوع المختبر لكل
                    // حالة) فضبطُ رقمٍ ثابت لها تضليل. مكانه شارة توضيحية.
                    if (kLockedServices.contains(services[i]))
                      Container(
                        key: Key('svc-variable-${services[i]}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: GlassColors.of(
                            context,
                          ).gold.withValues(alpha: .10),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: GlassColors.of(
                              context,
                            ).gold.withValues(alpha: .35),
                            width: .8,
                          ),
                        ),
                        child: Text(
                          // م253 — شارتان لا واحدة: «تركيبات» سعرُها
                          // متغيّرٌ يُدخل مع كل حالة، و«مراجعة» صفرٌ
                          // دائمٌ لا يُدخل أبداً. توحيدُ النصِّ تضليل.
                          kVariablePriceServices.contains(services[i])
                              ? kVariablePriceLabel
                              : kZeroPriceLabel,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: GlassColors.of(context).goldDark,
                          ),
                        ),
                      )
                    else
                      SizedBox(
                        width: 74,
                        child: TextField(
                          key: Key('svc-price-${services[i]}'),
                          controller: _svcPriceCtl(
                            services[i],
                            prices[services[i]],
                          ),
                          focusNode: _svcPriceFocus(services[i]),
                          keyboardType: TextInputType.number,
                          style: const TextStyle(fontSize: 11.5),
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: 'السعر',
                          ),
                          // م55 — اللمس خارج الحقل على الهاتف لا يُفقده
                          // التركيز افتراضياً: نُفقده صراحةً فيمر الحفظ
                          // بمستمع فقد التركيز نفسه (مسار حفظ واحد).
                          onTapOutside: (_) =>
                              svcPriceFocusNodes[services[i]]?.unfocus(),
                          onSubmitted: (_) => _commitSvcPrice(services[i]),
                        ),
                      ),
                    // م253 — المثبَّتةُ لا تُحذف لكنها **تُخفى**: زرُّ عينٍ
                    // يضيفها/يزيلها من `hiddenServices`. والإخفاءُ إضافةٌ لا
                    // حذفاً لأن `services` تُدمج باتحاد المجموعات فالمحذوفُ
                    // يعود من جهازٍ لم يزامن — والمضافُ يثبت.
                    if (kLockedServices.contains(services[i]))
                      _svcVisibilityToggle(services[i]),
                    // م143 — «تركيبات» مقفولةٌ ضد الحذف (بلا زر حذف): حذفُها
                    // يبثّ شاهدَ قبرٍ لكل الأجهزة فيمحو افتراضاً لازماً.
                    // وباقي المعالجات تُحذف بحرّية.
                    if (!kLockedServices.contains(services[i]))
                      IconButton(
                        key: Key('svc-del-$i'),
                        visualDensity: VisualDensity.compact,
                        icon: Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: GlassColors.of(
                              context,
                            ).red.withValues(alpha: .10),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.close_rounded,
                            size: 13,
                            color: GlassColors.of(context).red,
                          ),
                        ),
                        // م170 — تنبيه تأكيد (قرار المالك): الحذف من
                        // قائمة الاختيار فقط والسجلات التاريخية تبقى
                        // باسم المعالجة (سلامة التاريخ المالي).
                        onPressed: () => _confirmDeleteService(services[i]),
                      ),
                  ],
                ),
              const SizedBox(height: 4),
              _inputSave(
                const Key('new-service-input'),
                newServiceCtl,
                'اسم معالجة جديدة',
                saveKey: const Key('add-service'),
                () {
                  final v = newServiceCtl.text.trim();
                  if (v.isEmpty) return;
                  _addItem(const ['services'], v);
                  newServiceCtl.clear();
                },
              ),
              Text(
                'السعر يملأ قيمة السجل تلقائياً عند اختيار المعالجة — '
                'يُحفظ تلقائياً بمجرد مغادرة الحقل',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
            ],
          ),
        ),

        // ── نظام «التحاليل» (دخل مخبري خاص بالعيادة، معزول مالياً) ──
        // بطاقةٌ بنمط المعالجات: اسم + سعر + مفتاح تفعيل + حذف لكل تحليل،
        // وحقل إضافة. كل عنصرٍ خريطةٌ بمعرّفٍ ثابت (لا قبور عند التعديل).
        _analysesCard(cfg),

        // م34 — المعالجة الافتراضية المختارة في الواجهة الرئيسية (توأم
        // SettingsGeneral.saveDefaultTreatment): الفارغ = الأولى في القائمة.
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('المعالجة الافتراضية'),
              const SizedBox(height: 4),
              Text(
                'تُعبأ تلقائياً في نموذج الزيارة بالواجهة الرئيسية.',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
              const SizedBox(height: 8),
              Builder(
                builder: (context) {
                  final cfg = ref.watch(appConfigProvider);
                  final services = _list(cfg, 'services');
                  final cur = '${cfg['defaultTreatment'] ?? ''}';
                  final value = services.contains(cur) ? cur : '';
                  return DropdownButtonFormField<String>(
                    key: const Key('default-treatment-select'),
                    initialValue: value,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: '',
                        child: Text(
                          'الأولى في القائمة (الافتراضي)',
                          style: TextStyle(fontSize: 12.5),
                        ),
                      ),
                      for (final s in services)
                        DropdownMenuItem(
                          value: s,
                          child: Text(
                            s,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      // v57 — ختم زمني متزامن + مسح «آخر اختيار» المحلي:
                      // الضبط الصريح يسري فوراً هنا وعلى كل الأجهزة
                      // (آخر الاختيار يفوز لاحقاً فقط إن كان أحدث منه).
                      final now = DateTime.now()
                          .toUtc()
                          .toIso8601String()
                          .substring(0, 19)
                          .replaceAll('T', ' ');
                      _update(
                        (c) => {
                          ...c,
                          'defaultTreatment': v ?? '',
                          'defaultTreatmentAt': now,
                        },
                      );
                      clearLastTreatment(ref.read(localDbProvider));
                      _snack('تم حفظ المعالجة الافتراضية');
                    },
                  );
                },
              ),
            ],
          ),
        ),

        // ── طرق الدفع ──
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('طرق الدفع'),
              for (var i = 0; i < payments.length; i++)
                itemRow(
                  Text(payments[i], style: const TextStyle(fontSize: 12.5)),
                  actions: [
                    // م143 — كاش/تحويل مقفولتان ضد الحذف (بلا زر حذف): حذفهما
                    // يبثّ شاهدَ قبرٍ لكل الأجهزة فيلغي طريقتَي دفعٍ افتراضيتين.
                    if (!_kLockedPayments.contains(payments[i]))
                      IconButton(
                        key: Key('pay-del-$i'),
                        visualDensity: VisualDensity.compact,
                        icon: Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: GlassColors.of(
                              context,
                            ).red.withValues(alpha: .10),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.close_rounded,
                            size: 13,
                            color: GlassColors.of(context).red,
                          ),
                        ),
                        onPressed: () =>
                            _removeItem(const ['payments'], payments[i]),
                      ),
                  ],
                ),
              // م143 — إضافة طرق الدفع موقوفةٌ حالياً: طرق الدفع محصورةٌ في
              // الافتراضين كاش/تحويل، فلا حقلَ إضافةٍ (يبقى المتحكّم للتفكيك).
              Text(
                'طرق الدفع محصورةٌ حالياً في كاش وتحويل.',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  TextEditingController _svcPriceCtl(String svc, Object? current) {
    final n = jsNumOr0(current);
    final want = n > 0 ? n.toStringAsFixed(0) : '';
    final ctl = svcPriceCtls.putIfAbsent(
      svc,
      () => TextEditingController(text: want),
    );
    // م55 — سعر وصل من الجهاز الآخر (مزامنة) يظهر في الحقل فوراً — كان
    // putIfAbsent يجمّد أول نص للأبد. التركيز يحمي مسودة المستخدم من
    // الدهس أثناء الكتابة.
    final focused = svcPriceFocusNodes[svc]?.hasFocus ?? false;
    if (!focused && ctl.text.trim() != want) ctl.text = want;
    return ctl;
  }

  /// م55 — عقدة تركيز الحقل: فقد التركيز (لمسة خارج الحقل، تنقل لحقل
  /// آخر، إخفاء لوحة المفاتيح) يمرّ على [_commitSvcPrice] فيُحفظ ما
  /// تغيّر فعلاً — الحفظ لم يعد رهين ضغطة Enter.
  FocusNode _svcPriceFocus(String svc) =>
      svcPriceFocusNodes.putIfAbsent(svc, () {
        final node = FocusNode(debugLabel: 'svc-price-$svc');
        node.addListener(() {
          if (!node.hasFocus) _commitSvcPrice(svc);
        });
        return node;
      });

  /// م55 — الالتزام الفعلي: يقارن نص الحقل بالمخزون ويكتب **فقط عند
  /// تغيّر حقيقي** — فلا إشعارات ولا صفوف مزامنة عبثية عند كل فقد تركيز.
  /// ui=false لمسار dispose (لا setState ولا إشعار بعد فك الشاشة).
  /// قراءة الإعدادات المركّبة عبر المرجع المحفوظ (آمن في dispose).
  Map<String, Object?> _readConfig() {
    final repos = _repos;
    if (repos == null) return const {};
    final v = repos.settings.get('app.config');
    return v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
  }

  void _commitSvcPrice(String svc, {bool ui = true}) {
    final ctl = svcPriceCtls[svc];
    if (ctl == null) return;
    final prices = _readConfig()['servicePrices'];
    final stored = jsNumOr0(prices is Map ? prices[svc] : null);
    if (jsNumOr0(ctl.text) == stored) return;
    _setSvcPrice(svc, ctl.text, ui: ui);
  }

  /// م253 — زرُّ إظهار/إخفاء معالجةٍ مثبَّتة.
  ///
  /// الإخفاءُ يمسّ **قائمةَ الاختيار** وحدَها: السجلاتُ الماضيةُ تبقى
  /// ظاهرةً بمسمّاها في ملف المريض وإدخال اليوم — وإلا فقد التاريخُ أسماءَه.
  Widget _svcVisibilityToggle(String svc) {
    final hidden = isServiceHidden(_readConfig(), svc);
    return IconButton(
      key: Key('svc-vis-\$svc'),
      visualDensity: VisualDensity.compact,
      tooltip: hidden ? 'إظهار \$svc' : 'إخفاء \$svc',
      icon: Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          color:
              (hidden
                      ? GlassColors.of(context).mut
                      : GlassColors.of(context).goldDark)
                  .withValues(alpha: .12),
          shape: BoxShape.circle,
        ),
        child: Icon(
          hidden ? Icons.visibility_off_rounded : Icons.visibility_rounded,
          size: 13,
          color: hidden
              ? GlassColors.of(context).mut
              : GlassColors.of(context).goldDark,
        ),
      ),
      onPressed: () {
        if (hidden) {
          _removeItem(const ['hiddenServices'], svc);
          _snack('أُظهرت «\$svc»');
        } else {
          _addItem(const ['hiddenServices'], svc);
          _snack('أُخفيت «\$svc» من قائمة الاختيار — سجلاتُها تبقى كما هي');
        }
      },
    );
  }

  void _setSvcPrice(String svc, String val, {bool ui = true}) {
    // م181 — صمام أمان: المعالجات المقفلة بلا سعر إطلاقاً (لا حقل لها في
    // الواجهة أصلاً، وهذا يمنع أي مسار مستقبلي من كتابة سعرٍ لها).
    if (kLockedServices.contains(svc)) return;
    final repos = _repos;
    if (repos == null) return;
    final cfg = _readConfig();
    final prices = cfg['servicePrices'] is Map
        ? Map<String, Object?>.from(cfg['servicePrices'] as Map)
        : <String, Object?>{};
    final n = jsNumOr0(val);
    if (n > 0) {
      prices[svc] = n;
    } else {
      prices.remove(svc);
    }
    // v30 — نمرّر اللقطة الأساس (كما في _update): يُكتب صف السعر المتغيّر
    // فقط، فلا تُدهس أسعار عدّلها جهاز آخر بين القراءة والحفظ.
    repos.settings.set('app.config', {
      ...cfg,
      'servicePrices': prices,
    }, configBase: cfg);
    _configRev?.state++;
    if (!ui || !mounted) return;
    setState(() {});
    _snack(n > 0 ? 'حُفظ سعر «$svc»' : 'أُزيل سعر «$svc»');
  }

  // ── نظام «التحاليل الثلاثية» — بطاقة الإعدادات ────────────────────────────

  /// يُبذر متحكمَي السعر والمدة من المخزون ويتحدّثان بالمزامنة إلا أثناء
  /// الكتابة (بنمط _svcPriceCtl تماماً).
  ///
  /// م179 — تحصينان ضد بلاغ المالك «أخرج من الإعدادات وأعود فأجد حقل سعر
  /// التحاليل فارغاً والقيمة محفوظة»:
  ///  ١) **القراءة طازجةٌ من المخزن** ([_readConfig]) لا من لقطة البناء:
  ///     أي لقطةٍ متأخرة (نبضة إعادة قراءة لم تُطلق بعد، أو كتابةٌ من
  ///     مزامنةٍ لحظتها) كانت تعطي سعراً صفراً فيُفرَّغ الحقل.
  ///  ٢) **لا تفريغ لحقلٍ ممتلئ**: القيمة الغائبة/الصفر لا تمحو ما يعرضه
  ///     الحقل — التفريغ قرار المستخدم وحده (ويلتزم به [_commitTriAnalPrice]).
  /// فصار الثابت: ما دامت قيمةٌ محفوظةً موجودة، الحقل يعرضها ولا يفرغ.
  void _seedTriAnalPrice(JMap cfg) {
    final fresh = _readConfig();
    final nn = triAnalysesPrice(fresh.isEmpty ? cfg : fresh);
    final want = nn > 0 ? nn.toStringAsFixed(0) : '';
    if (!triAnalPriceFocus.hasFocus &&
        want.isNotEmpty &&
        triAnalPriceCtl.text.trim() != want) {
      triAnalPriceCtl.text = want;
    }
    // م149 — المدة بالأشهر (الافتراضي 6؛ 0 = القاعدة معطّلة).
    final wantR = triRepeatMonths(
      fresh.isEmpty ? cfg : fresh,
    ).toInt().toString();
    if (!triAnalRepeatFocus.hasFocus && triAnalRepeatCtl.text.trim() != wantR) {
      triAnalRepeatCtl.text = wantR;
    }
  }

  /// يُسجّل مستمعَي تركيز «التحاليل الثلاثية» مرةً واحدةً في الجلسة —
  /// يُستدعى من build أول مرة تُبنى فيها الحقول (لا putIfAbsent هنا
  /// فالعقد ثابتة لا خريطة).
  bool _triAnalFocusListened = false;
  void _ensureTriAnalFocusListener() {
    if (_triAnalFocusListened) return;
    _triAnalFocusListened = true;
    // مغادرة الحقل = التزام القيمة تلقائياً (توأم svc-price).
    triAnalPriceFocus.addListener(() {
      if (!triAnalPriceFocus.hasFocus) _commitTriAnalPrice();
    });
    triAnalRepeatFocus.addListener(() {
      if (!triAnalRepeatFocus.hasFocus) _commitTriAnalRepeat();
    });
  }

  /// يكتب خريطة التحاليل الثلاثية {'price','enabled','repeatMonths'} تحت
  /// kTriAnalysesCfgKey عبر آلية _update نفسها لمفاتيح config البسيطة —
  /// الحقول الثلاثة تُكتب معاً دوماً فلا يُسقط كاتبٌ حقلَ الآخر.
  /// م168 — البناء عبر triCfgWrite المركزية: تختم disabledOn بتاريخ اليوم
  /// عند الانتقال مفعّل→متوقف وتمحوه عند التفعيل (قاعدة الاختفاء الشامل).
  void _writeTriAnal({
    required num price,
    required bool enabled,
    required num repeatMonths,
  }) {
    _update(
      (c) => {
        ...c,
        kTriAnalysesCfgKey: triCfgWrite(
          c,
          price: price,
          enabled: enabled,
          repeatMonths: repeatMonths,
          today: getCurrentDate(),
        ),
      },
    );
  }

  /// يلتزم بسعر التحاليل الثلاثية عند تغيّرٍ حقيقي فقط (توأم _commitSvcPrice).
  void _commitTriAnalPrice({bool ui = true}) {
    // م179 — لا كتابة من حقلٍ لم يلمسه المستخدم (يحمي السعر المحفوظ).
    if (!_triAnalPriceTouched) return;
    final cfg = _readConfig();
    final stored = triAnalysesPrice(cfg);
    final now = jsNumOr0(triAnalPriceCtl.text);
    _triAnalPriceTouched = false;
    if (now == stored) return;
    final repos = _repos;
    if (repos == null) return;
    repos.settings.set('app.config', {
      ...cfg,
      // م168 — عبر triCfgWrite: كتابة السعر تحافظ على disabledOn كما هو.
      kTriAnalysesCfgKey: triCfgWrite(
        cfg,
        price: now,
        enabled: triAnalysesEnabled(cfg),
        repeatMonths: triRepeatMonths(cfg),
        today: getCurrentDate(),
      ),
    }, configBase: cfg);
    _configRev?.state++;
    if (!ui || !mounted) return;
    setState(() {});
    _snack('حُفظ سعر «$kTriAnalysesName»');
  }

  /// م149 — يلتزم بمدة إعادة التحليل (بالأشهر) عند تغيّرٍ حقيقي فقط.
  /// السالب يُقصّ إلى صفر (صفر = القاعدة معطّلة صراحةً).
  void _commitTriAnalRepeat({bool ui = true}) {
    // م179 — نفس حارس السعر (تناظرٌ يمنع كتابة مدةٍ من حقلٍ غير مبنيّ).
    if (!_triAnalRepeatTouched) return;
    final cfg = _readConfig();
    final stored = triRepeatMonths(cfg).toInt();
    var now = jsNumOr0(triAnalRepeatCtl.text).toInt();
    if (now < 0) now = 0;
    _triAnalRepeatTouched = false;
    if (now == stored) return;
    final repos = _repos;
    if (repos == null) return;
    repos.settings.set('app.config', {
      ...cfg,
      // م168 — عبر triCfgWrite: كتابة المدة تحافظ على disabledOn كما هو.
      kTriAnalysesCfgKey: triCfgWrite(
        cfg,
        price: triAnalysesPrice(cfg),
        enabled: triAnalysesEnabled(cfg),
        repeatMonths: now,
        today: getCurrentDate(),
      ),
    }, configBase: cfg);
    _configRev?.state++;
    if (!ui || !mounted) return;
    setState(() {});
    _snack(
      now > 0
          ? 'حُفظت مدة إعادة التحليل: $now أشهر'
          : 'أُلغيت قاعدة مدة إعادة التحليل',
    );
  }

  /// بطاقة «التحاليل الثلاثية» — تحليلٌ واحدٌ ثابتُ الاسم بسعرٍ ومفتاح تفعيل.
  Widget _analysesCard(JMap cfg) {
    _ensureTriAnalFocusListener();
    _seedTriAnalPrice(cfg);
    final enabled = triAnalysesEnabled(cfg);
    final storedPrice = triAnalysesPrice(cfg);

    return _glass(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // عنوان بطاقة التحاليل الثلاثية.
          _secH(kTriAnalysesName),
          const SizedBox(height: 8),
          // سطر السعر ومفتاح التفعيل في صف واحد.
          Row(
            children: [
              // حقل السعر الرقمي — يلتزم عند الإرسال وفقدان التركيز.
              SizedBox(
                width: 110,
                child: TextField(
                  key: const Key('tri-anal-price'),
                  controller: triAnalPriceCtl,
                  focusNode: triAnalPriceFocus,
                  keyboardType: TextInputType.number,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'السعر',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                  // م179 — أي تعديلٍ يرفع علم اللمس فيصير الالتزام مسموحاً.
                  onChanged: (_) => _triAnalPriceTouched = true,
                  // اللمس خارج الحقل يُفقده التركيز فيمر مستمع الالتزام.
                  onTapOutside: (_) => triAnalPriceFocus.unfocus(),
                  onSubmitted: (_) => _commitTriAnalPrice(),
                ),
              ),
              const SizedBox(width: 12),
              // اسم التحليل الثابت (للعرض فقط — لا يُعدَّل).
              Expanded(
                child: Text(
                  kTriAnalysesName,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              // مفتاح التفعيل — يكتب الحقول الثلاثة معاً عبر _writeTriAnal.
              Switch(
                key: const Key('tri-anal-enabled'),
                value: enabled,
                activeTrackColor: GlassColors.of(context).brand600,
                onChanged: (v) => _writeTriAnal(
                  price: storedPrice,
                  enabled: v,
                  repeatMonths: triRepeatMonths(cfg),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // م149 — سطر مدة إعادة التحليل (بالأشهر) — الافتراضي 6، 0 يعطّل.
          Row(
            children: [
              SizedBox(
                width: 110,
                child: TextField(
                  key: const Key('tri-anal-repeat'),
                  controller: triAnalRepeatCtl,
                  focusNode: triAnalRepeatFocus,
                  keyboardType: TextInputType.number,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'أشهر',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                  onChanged: (_) => _triAnalRepeatTouched = true,
                  onTapOutside: (_) => triAnalRepeatFocus.unfocus(),
                  onSubmitted: (_) => _commitTriAnalRepeat(),
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'المدة المسموح بها لإعادة التحليل (بالأشهر)',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // سطر توضيحي بنص المواصفة حرفياً.
          Text(
            'دخلٌ مخبري خاص بالعيادة — معزولٌ مالياً عن الأرباح والخزينة. '
            'تفعيلُ الزر يُظهر خيار التحاليل الثلاثية في شاشة الإضافة وملف '
            'المريض، وإيقافه يخفيه. المدة بالأشهر تمنع تكرار التحليل لنفس '
            'المريض قبل انقضائها (الافتراضي 6 — والقيمة 0 تُلغي القاعدة).',
            style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut2),
          ),
        ],
      ),
    );
  }

  /// م170 — تنبيه تأكيد حذف معالجة: تُحذف من قائمة الاختيار نهائياً،
  /// والسجلات التاريخية التي تحملها تبقى كما هي (قرار المالك — لا مساس
  /// بالدخل التاريخي في الخزينة والأرباح).
  void _confirmDeleteService(String service) {
    showDialog<void>(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: Text(
          'حذف معالجة «$service»؟',
          style: const TextStyle(fontSize: 14),
        ),
        content: const Text(
          'ستُحذف المعالجة نهائياً من قائمة الاختيار في نماذج الإدخال '
          '(على هذا الجهاز وكل الأجهزة).\n\n'
          'السجلات القديمة التي تحمل اسمها تبقى محفوظة كما هي — '
          'لا يُمس الدخل التاريخي في الخزينة والأرباح.',
          style: TextStyle(fontSize: 12.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('svc-del-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: GlassColors.of(context).red,
              foregroundColor: GlassColors.active(context)
                  ? GlassColors.of(context).inkInverse
                  : Colors.white,
            ),
            onPressed: () {
              Navigator.pop(dCtx);
              _removeItem(const ['services'], service);
              _snack(
                'حُذفت معالجة «$service» من قائمة الاختيار — '
                'السجلات القديمة باقية',
              );
            },
            child: const Text('حذف'),
          ),
        ],
      ),
    );
  }

  void _confirmRenameClinic(int idx, List<String> clinics) {
    final newName = renameClinicCtl.text.trim();
    final oldName = clinics[idx];
    if (newName.isEmpty || newName == oldName.trim()) {
      setState(() => editingClinicIdx = null);
      return;
    }
    // م204 — المطابقة بالتشذيب: «عيادة» و«عيادة » اسمٌ واحد لا اثنان.
    if (clinics.any((c) => c.trim() == newName)) {
      _snack('هذا الاسم موجود بالفعل');
      return;
    }
    // م210 — عيادةٌ قراءة-فقط لا تُعاد تسميتُها إطلاقاً (قرار المالك).
    //
    //  ما كان (م204): يُعطَّل «كامل السجل» ويبقى «الجديدة فقط» حيّاً —
    //  فالمستخدمُ يكتب في عيادةٍ محميّة (أرشفةُ اسمٍ وإضافةُ آخر)، وهو
    //  نقضُ معنى «قراءة فقط». والآن: إخبارٌ بزرٍّ واحد، والرفضُ الحقيقي
    //  في طبقة المنطق لا في هذا الزر — انظر `clinic_write_guard.dart`.
    if (ref.read(readonlyClinicsProvider).contains(oldName.trim())) {
      setState(() => editingClinicIdx = null);
      _readOnlyClinicNotice();
      return;
    }
    // م170 — خياران حقيقيان (قرار المالك): كامل السجل، أو الجديدة فقط
    // (أرشفة الاسم القديم — يبقى عرضاً تاريخياً ويختفي من الإدخال).
    showDialog<void>(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: const Text('تأكيد تعديل الاسم', style: TextStyle(fontSize: 14)),
        // ══ م324 — قرارُ المالك (2026-09-02): **خيارٌ واحدٌ لا خياران** ══
        //
        // بلاغُه: «إعادةُ التسمية تبقى المواعيدُ وكلُّ شيءٍ على حاله، لكن
        // تنتقل السجلاتُ القديمة للاسم الجديد … الغِ خيار عيادات مؤرشفة».
        // ومرحلتُه الآن **تجريبيةٌ بلا بياناتٍ حقيقية** (نصُّه)، فلا معنى
        // لتقسيمِ التاريخ.
        //
        // ⇒ الحوارُ صار **تأكيداً** لا اختياراً، والفعلُ واحد: كلُّ شيءٍ
        // ينتقل. ولا اسمَ قديماً يُؤرشَف ⇒ لا قسمَ يُدار ⇒ اختفى «التعقيدُ
        // الزائد» من جذره لا من واجهته.
        //
        // 🔴 **ومسارُ المستقبل مبنيٌّ ومُختبَرٌ وجاهز**: مفتاحُ
        // `renameMonthAligned` (م324) يقلب السلوكَ إلى «الأشهرُ السابقة
        // تبقى باسمها» — وهو ما قاله المالك حرفياً: «مستقبلاً رح تضلّ
        // بالاسم القديم». فيومَ تدخل بياناتٌ حقيقيةٌ يُشغَّل المفتاح، بلا
        // كتابةِ سطرٍ جديد.
        content: Text(
          _monthAligned
              ? '«$oldName» ← «$newName»\n\n'
                    'سجلاتُ هذا الشهر تنتقل للاسم الجديد، والأشهرُ السابقة '
                    'تبقى باسم «$oldName» في التقارير.\n'
                    'والمواعيدُ القادمةُ وقائمةُ الدور تنتقل كلُّها.'
              : '«$oldName» ← «$newName»\n\n'
                    'كلُّ شيءٍ ينتقل للاسم الجديد: السجلاتُ والتركيباتُ '
                    'والديونُ والمواعيدُ والأشعةُ وقائمةُ الدور.\n\n'
                    '⚠️ وتقاريرُ الأشهر والسنوات السابقة ستُظهر الاسمَ '
                    'الجديد أيضاً — لا رجعةَ إلا بتسميةٍ معاكسة.',
          style: const TextStyle(fontSize: 12.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            // المفتاحان محفوظان: حرّاسٌ قائمةٌ تشير إليهما، والفعلُ واحدٌ
            // الآن يقرّره المفتاحُ لا زرّان.
            key: const Key('clinic-rename-all'),
            onPressed: () {
              Navigator.pop(dCtx);
              if (_monthAligned) {
                _applyRenameNewOnly(oldName, newName);
              } else {
                _applyRenameAll(oldName, newName);
              }
            },
            child: const Text('تأكيد التعديل'),
          ),
        ],
      ),
    );
  }

  /// م210 — تنبيهُ العيادة المحميّة: إخبارٌ لا خيار، وزرُّه الوحيد «إغلاق».
  ///
  ///  يُعرض من كل مدخلٍ يقود إلى كتابةٍ على عيادةٍ قراءة-فقط: بندُ تعديل
  ///  الاسم، وبندُ الحذف، وحفظُ التسمية إن وصل إليه المستخدم.
  ///  م212 — الودجةُ نفسُها خرجت إلى `readonly_notice.dart` حين احتاجتها
  ///  مداخلُ الحجز أيضاً — مفردةٌ واحدة لكل الشاشات والمنصّتين.
  void _readOnlyClinicNotice() => showReadOnlyClinicNotice(context);

  /// م170 — «كامل السجل»: الكنس القائم + نسخ نسب الطبيب للاسم الجديد.

  /// م324 — هل محاذاةُ الشهر مُشغَّلة؟ يُقرأ من الإعدادات المُركَّبة، فنصُّ
  /// الحوار يصف **ما سيحدث فعلاً** لا ما قد يحدث. (الغيابُ إطفاءٌ — انظر
  /// `renameMonthAlignedEnabled`.)
  bool get _monthAligned =>
      renameMonthAlignedEnabled(ref.read(appConfigProvider));

  /// م318 — إعادةُ التسمية تحمل معها **اختيارَ العيادات النشطة**.
  ///
  /// بلاغُ المالك: «لو حوّلتها لاسمٍ ثانٍ بصير عيادتين نشطات بدل وحدة».
  /// السببُ أنّ `active_clinics` تبقى على الاسم القديم فيبطل الاختيار.
  ///
  ///   ١) تُعاد التسميةُ في التخبئة فوراً — فتعمل أوفلاين ويبقى اختيارُ
  ///      المالك كما هو (لم يغيّر اختياره، غيّر اسماً).
  ///   ٢) ويُبلَّغ الخادمُ **أفضلَ جهد**: فشلُه لا يفتح شيئاً — الفشلُ
  ///      الآمن في `clinic_access` يُبقي ما زاد عن الحدِّ محميّاً، ونافذةُ
  ///      الاختيار تُعرض. وحارسُ الخادم يبقى على قائمته حتى تصل.
  void _carryActiveClinicRename(String oldName, String newName) {
    final lic = ref.read(licenseServiceProvider);
    if (!lic.renameActiveClinic(oldName, newName)) return;
    ref.read(clinicAccessRevProvider.notifier).state++;
    unawaited(() async {
      try {
        await lic.setActiveClinics(lic.cachedActiveClinics());
        if (!mounted) return;
        ref.read(clinicAccessRevProvider.notifier).state++;
      } catch (_) {
        // أوفلاين أو رفضٌ — لا شيءَ يُفتح، والاختيارُ المحليُّ قائم.
      }
    }());
  }

  void _applyRenameAll(String oldName, String newName) {
    final repos = ref.read(reposProvider);
    renameClinicCascade(repos, oldName, newName);
    _carryActiveClinicRename(oldName, newName); // م318
    // م204 — النِّسَب ورقةً واحدة بالنية الصريحة (كانت لقطةً كاملة بلا
    // configBase — نفسُ فئة العطل الذي أسقط إعادة التسمية بصمت).
    final v = repos.settings.get('app.config');
    final cfg = v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
    final ratesV = cfg['clinicRates'];
    if (ratesV is Map) {
      final rc = ratesV['clinics'];
      if (rc is Map && rc[oldName] is Map) {
        repos.settings.configSetLeaf([
          'clinicRates',
          'clinics',
          newName.trim(),
        ], jsonDeepCopy(rc[oldName]));
      }
    }
    copyClinicRatePeriods(repos, cfg, oldName, newName);
    ref.read(configRevProvider.notifier).state++;
    ref.read(patientsRevProvider.notifier).state++;
    setState(() => editingClinicIdx = null);
    _snack('تم تغيير الاسم لكامل السجل: $oldName ← $newName');
  }

  /// م170 — «الجديدة فقط»: أرشفة الاسم القديم (عرضٌ تاريخي) والجديد نشط.
  void _applyRenameNewOnly(String oldName, String newName) {
    final ok = renameClinicNewOnly(ref.read(reposProvider), oldName, newName);
    if (!ok) {
      _snack('تعذر التعديل — تحقق من الاسم');
      return;
    }
    _carryActiveClinicRename(oldName, newName); // م318
    ref.read(configRevProvider.notifier).state++;
    ref.read(patientsRevProvider.notifier).state++;
    setState(() => editingClinicIdx = null);
    _snack('الجديد على «$newName» — وسجل «$oldName» القديم محفوظ للعرض');
  }

  /// م170 — حوار الحذف الخطير: جردٌ فعلي بالأرقام + كتابة اسم العيادة
  /// شرطاً + توضيح بقاء السجل المالي التاريخي (قرار المالك).
  void _confirmDeleteClinic(String clinic) {
    // م210 — حارسٌ ثانٍ على المدخل: البندُ معطَّلٌ في القائمة، وهذا يمنع
    // أي مسارٍ آخر يصل إلى الحوار الخطير على عيادةٍ محميّة.
    if (ref.read(readonlyClinicsProvider).contains(clinic.trim())) {
      _readOnlyClinicNotice();
      return;
    }
    final repos = ref.read(reposProvider);
    final inv = clinicDeleteInventory(repos, _readConfig(), clinic);
    final confirmCtl = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setD) => AlertDialog(
          title: Text(
            'حذف عيادة «$clinic» نهائياً؟',
            style: TextStyle(fontSize: 14, color: GlassColors.of(context).red),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'سيُحذف نهائياً من هذا الجهاز والسحابة وكل الأجهزة:\n'
                  '• ${inv.records} سجل مريض'
                  '${inv.analyses > 0 ? ' (+ ${inv.analyses} تحليلاً ثلاثياً)' : ''}\n'
                  '• ${inv.pros} تركيبة\n'
                  '• ${inv.debts} دين\n'
                  '• ${inv.appts} موعد حجز\n'
                  '• ${inv.xrays} صورة أشعة (تُحذف من التخزين السحابي فعلياً)\n'
                  '• بيانات ${inv.patients} مريض وخططهم العلاجية وإعداداتهم\n\n'
                  '✅ السجل المالي التاريخي (الخزينة والأرباح الشهرية) '
                  'سيبقى محفوظاً كما هو.\n\n'
                  '⛔ لا يمكن التراجع عن هذا الحذف إطلاقاً.',
                  style: const TextStyle(fontSize: 12.5),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('clinic-del-confirm-input'),
                  controller: confirmCtl,
                  autofocus: true,
                  style: const TextStyle(fontSize: 12.5),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: 'اكتب اسم العيادة للتأكيد',
                    hintText: clinic,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => setD(() {}),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dCtx),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('clinic-del-confirm-btn'),
              style: FilledButton.styleFrom(
                backgroundColor: GlassColors.of(context).red,
                foregroundColor: GlassColors.active(context)
                    ? GlassColors.of(context).inkInverse
                    : Colors.white,
              ),
              onPressed: confirmCtl.text.trim() == clinic
                  ? () {
                      Navigator.pop(dCtx);
                      _executeDeleteClinic(clinic);
                    }
                  : null,
              child: const Text('حذف نهائي'),
            ),
          ],
        ),
      ),
    );
  }

  /// تنفيذ الحذف: تجميد اللقطة المالية ثم الكنس الشامل + تصريف طابور R2.
  void _executeDeleteClinic(String clinic) {
    final repos = ref.read(reposProvider);
    final meter = ref.read(storageMeterProvider);
    final touched = deleteClinicCascade(
      repos,
      clinic: clinic,
      db: ref.read(localDbProvider),
      meter: meter,
    );
    ref.read(configRevProvider.notifier).state++;
    ref.read(patientsRevProvider.notifier).state++;
    // متصل ⇒ تصريف طابور حذف R2 فوراً وتبليغ الخادم بالقياس الجديد.
    if (ref.read(syncContextProvider).isOnline()) {
      unawaited(
        ref.read(xrayUploadQueueProvider)?.drainNow() ?? Future.value(),
      );
    }
    unawaited(meter.reportUp());
    setState(() {});
    _snack(
      'حُذفت عيادة «$clinic» نهائياً ($touched صفاً) — '
      'السجل المالي التاريخي محفوظ',
    );
  }

  String _nextMonthPrefix(String ym) {
    final parts = ym.split('-');
    final y = int.parse(parts[0]);
    final m = int.parse(parts[1]);
    final ny = m == 12 ? y + 1 : y;
    final nm = m == 12 ? 1 : m + 1;
    return '${ny.toString().padLeft(4, '0')}-${nm.toString().padLeft(2, '0')}';
  }

  bool _hasActiveMonthEntries(Repositories repos, String monthPrefix) {
    final oc = repos.db.ownerClause();
    final upper = _nextMonthPrefix(monthPrefix);
    for (final table in const ['records', 'prosthetics', 'expenses']) {
      final hit = repos.db.queryFirst(
        'SELECT 1 FROM $table WHERE _deleted = 0 AND date >= ? AND date < ?${oc.sql} LIMIT 1',
        [monthPrefix, upper, ...oc.params],
      );
      if (hit != null) return true;
    }
    final debtHit = repos.db.queryFirst(
      "SELECT 1 FROM debts WHERE _deleted = 0 AND json_extract(data, '\$.date') >= ? "
      "AND json_extract(data, '\$.date') < ?${oc.sql} LIMIT 1",
      [monthPrefix, upper, ...oc.params],
    );
    return debtHit != null;
  }

  Future<void> _saveCurrencyWithGuard() async {
    final nextCur = currencyCtl.text.trim();
    final cfg = ref.read(appConfigProvider);
    final oldCur = '${cfg['currency'] ?? ''}'.trim();
    final repos = ref.read(reposProvider);
    final now = DateTime.now();
    final todayYmd =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final curMonth = todayYmd.substring(0, 7);

    if (nextCur.isEmpty ||
        nextCur == oldCur ||
        !_hasActiveMonthEntries(repos, curMonth)) {
      _update((c) => {...c, 'currency': nextCur});
      _snack('تم الحفظ');
      return;
    }

    final choice = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('تحذير تغيير العملة في منتصف الشهر'),
        content: Text(
          'توجد قيود مالية مسجلة بالفعل في الشهر الحالي ($curMonth).\n'
          'لا يُنصح بتغيير العملة بأثر رجعي على أيامٍ سابقة في الشهر نفسه.\n'
          'اختر متى يبدأ سريان العملة الجديدة «$nextCur»:',
        ),
        actions: [
          TextButton(
            key: const Key('currency-cancel'),
            onPressed: () => Navigator.pop(dctx, 'cancel'),
            child: const Text('إلغاء'),
          ),
          OutlinedButton(
            key: const Key('currency-apply-next-month'),
            onPressed: () => Navigator.pop(dctx, 'nextMonth'),
            child: const Text('بداية من الشهر القادم'),
          ),
          FilledButton(
            key: const Key('currency-apply-today'),
            onPressed: () => Navigator.pop(dctx, 'today'),
            child: const Text('بداية من اليوم'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'today') {
      final stampCur = oldCur.isEmpty ? 'د.ل' : oldCur;
      final upper = _nextMonthPrefix(curMonth);
      final oc = repos.db.ownerClause();
      repos.db.transaction(() {
        for (final repo in [repos.records, repos.prosthetics, repos.expenses]) {
          for (final row in repo.getForMonth(curMonth)) {
            if ('${row['currency'] ?? ''}'.trim().isEmpty) {
              repo.upsertLocal({...row, 'currency': stampCur}, base: row);
            }
          }
        }
        final debtIds = <String>{
          for (final d in repos.db.query(
            "SELECT id FROM debts WHERE _deleted = 0 AND json_extract(data, '\$.date') >= ? "
            "AND json_extract(data, '\$.date') < ?${oc.sql}",
            [curMonth, upper, ...oc.params],
          ))
            '${d['id']}',
        };
        if (debtIds.isNotEmpty) {
          for (final row in repos.debts.getByIds(debtIds)) {
            if ('${row['currency'] ?? ''}'.trim().isEmpty) {
              repos.debts.upsertLocal({
                ...row,
                'currency': stampCur,
              }, base: row);
            }
          }
        }
      });
      _update(
        (c) => {...c, 'currency': nextCur, 'currencyEffectiveFrom': todayYmd},
      );
      _snack('تم حفظ العملة بداية من اليوم');
    } else if (choice == 'nextMonth') {
      final firstOfNext = '${_nextMonthPrefix(curMonth)}-01';
      _update(
        (c) => {
          ...c,
          'pendingCurrency': {
            'currency': nextCur,
            'effectiveFrom': firstOfNext,
          },
        },
      );
      _snack('سيبدأ سريان العملة الجديدة من الشهر القادم');
    }
  }

  // ═══ 3) نسب الطبيب لكل عيادة ═══

  Future<_RateWindow?> _chooseRatesWindow() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final curMonth =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
    final hasMonthEntries = _hasActiveMonthEntries(
      ref.read(reposProvider),
      curMonth,
    );
    var mode = 'month';
    var customFrom = today;
    var customThrough = today;
    return showDialog<_RateWindow>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setLocal) {
          Widget option(String value, String label) => RadioListTile<String>(
            key: Key('rates-window-$value'),
            value: value,
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(label, style: const TextStyle(fontSize: 12.5)),
          );
          final invalid =
              mode == 'custom' && customThrough.isBefore(customFrom);
          return AlertDialog(
            title: const Text('متى تسري النسبة؟'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RadioGroup<String>(
                    groupValue: mode,
                    onChanged: (value) => setLocal(() => mode = value ?? mode),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        option('month', 'من بداية هذا الشهر'),
                        option('today', 'من بداية هذا اليوم'),
                        option('nextMonth', 'من بداية الشهر القادم'),
                        option('custom', 'من تاريخ إلى تاريخ'),
                      ],
                    ),
                  ),
                  if (hasMonthEntries && mode == 'month')
                    Container(
                      key: const Key('rates-midmonth-warning'),
                      margin: const EdgeInsets.only(top: 6, bottom: 4),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: GlassColors.of(
                          dialogContext,
                        ).orange.withValues(alpha: .10),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: GlassColors.of(
                            dialogContext,
                          ).orange.withValues(alpha: .4),
                        ),
                      ),
                      child: Text(
                        'تنبيه: الشهر الحالي يحتوي قيوداً مسجلة؛ التطبيق من بداية الشهر يغيّر الأيام السابقة بأثر رجعي. يُنصح باختيار «بداية من اليوم» أو «بداية من الشهر القادم».',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: GlassColors.of(dialogContext).orange,
                        ),
                      ),
                    ),
                  if (mode == 'custom')
                    Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            key: const Key('rates-window-from'),
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: dialogContext,
                                initialDate: customFrom,
                                firstDate: DateTime(2000),
                                lastDate: DateTime(2100),
                              );
                              if (picked != null) {
                                setLocal(
                                  () => customFrom = DateTime(
                                    picked.year,
                                    picked.month,
                                    picked.day,
                                  ),
                                );
                              }
                            },
                            child: Text('من ${_rateYmd(customFrom)}'),
                          ),
                        ),
                        Expanded(
                          child: TextButton(
                            key: const Key('rates-window-through'),
                            onPressed: () async {
                              final picked = await showDatePicker(
                                context: dialogContext,
                                initialDate: customThrough,
                                firstDate: DateTime(2000),
                                lastDate: DateTime(2100),
                              );
                              if (picked != null) {
                                setLocal(
                                  () => customThrough = DateTime(
                                    picked.year,
                                    picked.month,
                                    picked.day,
                                  ),
                                );
                              }
                            },
                            child: Text('إلى ${_rateYmd(customThrough)}'),
                          ),
                        ),
                      ],
                    ),
                  if (invalid)
                    const Text(
                      'تاريخ النهاية يجب أن يساوي البداية أو يأتي بعدها.',
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                key: const Key('rates-window-confirm'),
                onPressed: invalid
                    ? null
                    : () {
                        late DateTime from;
                        var through = '';
                        switch (mode) {
                          case 'today':
                            from = today;
                            break;
                          case 'nextMonth':
                            from = DateTime(now.year, now.month + 1, 1);
                            break;
                          case 'custom':
                            from = customFrom;
                            through = _rateYmd(customThrough);
                            break;
                          default:
                            from = DateTime(now.year, now.month, 1);
                        }
                        Navigator.pop(dialogContext, (
                          from: _rateYmd(from),
                          through: through,
                        ));
                      },
                child: const Text('متابعة'),
              ),
            ],
          );
        },
      ),
    );
  }

  Map<String, Object?> _ratePeriodRule({
    required String clinic,
    required String treatmentId,
    required bool isPros,
    required num doctorPct,
    required _RateWindow window,
  }) => {
    'id': genId(),
    'clinic': clinic,
    'treatmentId': treatmentId,
    'isPros': isPros,
    'doctorPct': doctorPct.clamp(0, 100),
    'from': window.from,
    'through': window.through,
  };

  double _configuredRate(
    JMap cfg, {
    required String clinic,
    required String? service,
    required bool isPros,
    required String effectiveDate,
  }) => resolveDoctorPct(
    {...cfg, 'ratesEnabled': true},
    clinic: clinic,
    service: service,
    isPros: isPros,
    effectiveDate: effectiveDate,
  );

  List<Map<String, Object?>> _rulesForAllClinicTreatments({
    required JMap current,
    required String clinic,
    required _RateWindow window,
    Map<String, double> edited = const {},
  }) {
    final activeConfig = {...current, 'ratesEnabled': true};
    final out = <Map<String, Object?>>[];
    for (final service in _list(current, 'services')) {
      if (isProsthetic(service)) continue;
      out.add(
        _ratePeriodRule(
          clinic: clinic,
          treatmentId: service,
          isPros: false,
          doctorPct:
              edited[service] ??
              _configuredRate(
                activeConfig,
                clinic: clinic,
                service: service,
                isPros: false,
                effectiveDate: window.from,
              ),
          window: window,
        ),
      );
    }
    out.add(
      _ratePeriodRule(
        clinic: clinic,
        treatmentId: '__prosthetics__',
        isPros: true,
        doctorPct:
            edited['__prosthetics__'] ??
            _configuredRate(
              activeConfig,
              clinic: clinic,
              service: null,
              isPros: true,
              effectiveDate: window.from,
            ),
        window: window,
      ),
    );
    return out;
  }

  int _commitRatePeriodRules(
    JMap current,
    List<Map<String, Object?>> rules, {
    required bool enableRates,
  }) {
    final raw = current[clinicRatePeriodsKey];
    var merged = raw is List
        ? [
            for (final e in raw)
              if (e is Map) Map<String, Object?>.from(e),
          ]
        : <Map<String, Object?>>[];
    for (final rule in rules) {
      merged = replaceRatePeriodRule(merged, rule);
    }
    final next = <String, Object?>{
      ...current,
      'ratesEnabled': enableRates,
      clinicRatePeriodsKey: merged,
    };
    final repos = ref.read(reposProvider);
    var changed = 0;
    repos.db.transaction(() {
      changed = applyRateRulesToSavedRows(repos, rules);
      repos.settings.set('app.config', next, configBase: current);
    });
    ref.read(configRevProvider.notifier).state++;
    ref.read(financeRevProvider.notifier).state++;
    ref.read(patientsRevProvider.notifier).state++;
    setState(() {});
    return changed;
  }

  Future<void> _toggleRates(bool enabled) async {
    if (!enabled) {
      if (blockedByReadOnly(context, ref)) return;
      _update((c) => {...c, 'ratesEnabled': false});
      _snack('أُوقفت النسب للعمليات الجديدة؛ السجلات تبقى كما هي');
      return;
    }
    if (blockedByReadOnly(context, ref)) return;
    final window = await _chooseRatesWindow();
    if (window == null || !mounted) return;
    final current = Map<String, Object?>.from(ref.read(appConfigProvider));
    final rules = [
      for (final clinic in _list(current, 'clinics'))
        ..._rulesForAllClinicTreatments(
          current: current,
          clinic: clinic,
          window: window,
        ),
    ];
    try {
      final changed = _commitRatePeriodRules(current, rules, enableRates: true);
      _snack(
        'فُعّلت النسب من ${window.from}${window.through.isEmpty ? '' : ' إلى ${window.through}'} وأعيد حساب $changed عملية محفوظة ضمن الفترة',
      );
    } on SubscriptionReadOnlyException {
      blockedByReadOnly(context, ref);
    }
  }

  Future<bool?> _askApplyClinicRatesToAll(String clinic) => showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('تعميم النطاق — $clinic'),
      content: const Text(
        'هل تطبق فترة السريان نفسها على جميع معالجات هذه العيادة؟ '
        'ستبقى نسبة كل معالجة كما أدخلتها، ولن يتكرر هذا السؤال لهذه العيادة في هذه الجلسة.',
      ),
      actions: [
        TextButton(
          key: const Key('rates-scope-this-treatment'),
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('هذه المعالجة فقط'),
        ),
        FilledButton(
          key: const Key('rates-scope-all-treatments'),
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('كل معالجات العيادة'),
        ),
      ],
    ),
  );

  Widget _ratesBody(JMap cfg) {
    final clinics = _list(cfg, 'clinics');
    final services = _list(cfg, 'services');
    // م180 — مفتاح الميزة (مطفأة افتراضياً — قرار المالك): طبيبٌ وحده
    // لا يحتاج النسب، فالإجمالي كله للعيادة وتختفي حصة الطبيب من كل
    // الشاشات والطباعة. التفعيل يسري من يومه (لقطات الماضي محفوظة).
    final ratesOn = ratesFeatureEnabled(cfg);
    return _glass(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _secH('ميزة نسبة المعالجات')),
              Switch(
                key: const Key('set-rates-enabled'),
                value: ratesOn,
                activeTrackColor: GlassColors.of(context).brand600,
                onChanged: _toggleRates,
              ),
            ],
          ),
          Text(
            ratesOn
                ? 'مفعّلة: نسب المعالجات تُحفظ بتاريخ السريان؛ عند تعديلها '
                      'يمكن تحديد فترة وإعادة حساب العمليات المحفوظة داخلها. '
                      'إيقافها لا يمحو السجلات ولا لقطاتها.'
                : 'مطفأة: الإجمالي كله للعيادة ولا تظهر حصة طبيبٍ في أي '
                      'شاشة أو طباعة. فعّلها إن كان يعمل معك أطباء بنسبة '
                      'من المعالجات، ثم حدد فترة السريان.',
            style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut2),
          ),
          if (ratesOn) ...[
            const SizedBox(height: 10),
            const Divider(height: 1),
            const SizedBox(height: 10),
            _secH('نسب الطبيب لكل عيادة'),
            Text(
              'اختر عيادة لضبط نسبة الطبيب لكل معالجة على حِدة — تشمل '
              'المعالجات الافتراضية والمضافة والتركيبات. القيمة 0% مسموحة.',
              style: TextStyle(
                fontSize: 11,
                color: GlassColors.of(context).mut,
              ),
            ),
            const SizedBox(height: 8),
            if (clinics.isEmpty)
              Text(
                'لا توجد عيادات بعد — أضِف عيادة من قسم «العيادات والمعالجات».',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              )
            else
              for (final cli in clinics)
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 3),
                  child: Material(
                    color: GlassColors.of(context).surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: GlassColors.of(context).line),
                    ),
                    child: ListTile(
                      key: Key('rates-card-$cli'),
                      dense: true,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      leading: Icon(
                        Icons.local_hospital_rounded,
                        size: 18,
                        color: GlassColors.of(context).brandIcon,
                      ),
                      title: Text(
                        cli,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(
                        '${services.where((s) => !isProsthetic(s)).length} معالجة + التركيبات',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: GlassColors.of(context).mut2,
                        ),
                      ),
                      trailing: const Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                      ),
                      onTap: () => _openClinicRatesSheet(cli),
                    ),
                  ),
                ),
          ],
        ],
      ),
    );
  }

  /// اللوحة السفلية — نسبة لكل معالجة غير تركيبية + صف تركيبات مستقل.
  Future<void> _openClinicRatesSheet(String clinic) async {
    final cfg = ref.read(appConfigProvider);
    final services = [
      for (final s in _list(cfg, 'services'))
        if (!isProsthetic(s)) s,
    ];
    final ctls = {
      for (final s in services)
        s: TextEditingController(
          text: resolveDoctorPct(
            cfg,
            clinic: clinic,
            service: s,
            effectiveDate: getCurrentDate(),
          ).toStringAsFixed(0),
        ),
    };
    final prosCtl = TextEditingController(
      text: resolveDoctorPct(
        cfg,
        clinic: clinic,
        isPros: true,
        effectiveDate: getCurrentDate(),
      ).toStringAsFixed(0),
    );
    var rateControllersDisposed = false;
    void disposeRateControllers() {
      if (rateControllersDisposed) return;
      rateControllersDisposed = true;
      for (final controller in ctls.values) {
        controller.dispose();
      }
      prosCtl.dispose();
    }

    bool validPct(String v) {
      final n = num.tryParse(v);
      return n != null && n >= 0 && n <= 100;
    }

    // نسخة الكمبيوتر: محرر النسب حوار مركزي بدل الورقة السفلية.
    Widget ratesBody(BuildContext context) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: GlassColors.of(context).faint2,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'نسب الطبيب — $clinic',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context, false),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      if (services.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(10),
                          child: Text(
                            'لا توجد معالجات — أضِفها من قسم «العيادات والمعالجات».',
                            style: TextStyle(
                              fontSize: 11,
                              color: GlassColors.of(context).mut2,
                            ),
                          ),
                        ),
                      for (final s in services)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  s,
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                              ),
                              SizedBox(
                                width: 92,
                                child: TextField(
                                  key: Key('rate-input-$s'),
                                  controller: ctls[s],
                                  keyboardType: TextInputType.number,
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    suffixText: '%',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'تركيبات',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 92,
                              child: TextField(
                                key: const Key('rate-input-pros'),
                                controller: prosCtl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  isDense: true,
                                  suffixText: '%',
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('إلغاء'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton(
                      key: const Key('rates-save'),
                      style: FilledButton.styleFrom(
                        backgroundColor: GlassColors.of(context).gold,
                        foregroundColor: GlassColors.of(context).brand900,
                      ),
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('حفظ النسب'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    final ok = isDesktopUi(context)
        ? await showDesktopDialog<bool>(context, width: 480, builder: ratesBody)
        : await showModalBottomSheet<bool>(
            context: context,
            isScrollControlled: true,
            backgroundColor: GlassColors.of(context).surface,
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
            builder: ratesBody,
          );
    if (ok != true) {
      disposeRateControllers();
      return;
    }

    for (final s in services) {
      if (!validPct(ctls[s]!.text)) {
        _snack('النسبة يجب أن تكون بين 0 و 100');
        disposeRateControllers();
        return;
      }
    }
    if (!validPct(prosCtl.text)) {
      _snack('النسبة يجب أن تكون بين 0 و 100');
      disposeRateControllers();
      return;
    }
    final current = Map<String, Object?>.from(ref.read(appConfigProvider));
    final effectiveDate = getCurrentDate();
    final edited = <String, double>{};
    for (final service in services) {
      final value = jsNumOr0(ctls[service]!.text).clamp(0, 100).toDouble();
      final previous = _configuredRate(
        current,
        clinic: clinic,
        service: service,
        isPros: false,
        effectiveDate: effectiveDate,
      );
      if ((value - previous).abs() > .000001) edited[service] = value;
    }
    final prosValue = jsNumOr0(prosCtl.text).clamp(0, 100).toDouble();
    final oldPros = _configuredRate(
      current,
      clinic: clinic,
      service: null,
      isPros: true,
      effectiveDate: effectiveDate,
    );
    if ((prosValue - oldPros).abs() > .000001) {
      edited['__prosthetics__'] = prosValue;
    }
    if (edited.isEmpty) {
      _snack('لم تتغير أي نسبة');
      disposeRateControllers();
      return;
    }

    final window = await _chooseRatesWindow();
    if (window == null || !mounted) {
      disposeRateControllers();
      return;
    }
    var applyAll = _rateScopeAllClinics.contains(clinic);
    if (!applyAll) {
      final choice = await _askApplyClinicRatesToAll(clinic);
      if (choice == null || !mounted) {
        disposeRateControllers();
        return;
      }
      applyAll = choice;
    }
    final latest = Map<String, Object?>.from(ref.read(appConfigProvider));
    final rules = applyAll
        ? _rulesForAllClinicTreatments(
            current: latest,
            clinic: clinic,
            window: window,
            edited: edited,
          )
        : [
            for (final entry in edited.entries)
              _ratePeriodRule(
                clinic: clinic,
                treatmentId: entry.key,
                isPros: entry.key == '__prosthetics__',
                doctorPct: entry.value,
                window: window,
              ),
          ];
    try {
      final changed = _commitRatePeriodRules(latest, rules, enableRates: true);
      if (applyAll) _rateScopeAllClinics.add(clinic);
      _snack(
        'حُفظ نطاق النسبة (${window.from}${window.through.isEmpty ? '' : ' إلى ${window.through}'}) وأُعيد حساب $changed عملية محفوظة',
      );
    } on SubscriptionReadOnlyException {
      if (mounted) blockedByReadOnly(context, ref);
    } finally {
      disposeRateControllers();
    }
  }

  // ═══ 4) نظام الحجز ═══

  Widget _bookingBody(JMap cfg) {
    final system = cfg['bookingSystem'] == 'queue' ? 'queue' : 'traditional';
    return Column(
      children: [
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('نوع نظام الحجز'),
              SegmentedButton<String>(
                key: const Key('booking-system'),
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: const [
                  ButtonSegment(
                    value: 'traditional',
                    label: Text('النظام التقليدي'),
                  ),
                  ButtonSegment(value: 'queue', label: Text('نظام الدور')),
                ],
                selected: {system},
                onSelectionChanged: (v) =>
                    _update((c) => {...c, 'bookingSystem': v.first}),
              ),
              const SizedBox(height: 4),
              Text(
                'يمكن التبديل في أي وقت دون فقدان أي بيانات — كل نظام يحتفظ بسجلاته.',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
            ],
          ),
        ),
        _glass(
          child: Text(
            '🗑 تُحذف سجلات الأيام السابقة تلقائياً من الجهاز والسحابة في نهاية كل يوم — دون أي إعداد أو إذن.',
            style: TextStyle(
              fontSize: 11,
              color: GlassColors.of(context).mut,
              height: 1.6,
            ),
          ),
        ),
        // ═══ ساعات الدوام (النظام التقليدي) — تحكم مدى جدول المواعيد ═══
        // تظهر على المنصتين وتعبر app.config المتزامن؛ الافتراضي 09:00–21:00.
        // تستعملها الجدولة الأسبوعية المكتبية لرسم مدى الساعات، والهاتف
        // يقرؤها كمرجعٍ لأوقات العمل. مفتاحان نصّيان HH:MM.
        if (system == 'traditional')
          _glass(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _secH('ساعات الدوام'),
                Text(
                  'مدى ساعات العمل الذي يعرضه جدول المواعيد؛ وقت نهاية الدوام '
                  'يظهر تلقائياً كآخر خيار للحجز ويمكن تعديله هنا.',
                  style: TextStyle(
                    fontSize: 11,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('workday-start'),
                        controller: workdayStartCtl,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'بداية الدوام (HH:MM)',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        key: const Key('workday-end'),
                        controller: workdayEndCtl,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'نهاية الدوام (HH:MM)',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const Key('save-workday'),
                    style: FilledButton.styleFrom(
                      backgroundColor: GlassColors.of(context).gold,
                      foregroundColor: GlassColors.of(context).brand900,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () {
                      final s = _normHHMM(workdayStartCtl.text, '09:00');
                      final e = _normHHMM(workdayEndCtl.text, '21:00');
                      workdayStartCtl.text = s;
                      workdayEndCtl.text = e;
                      _update(
                        (c) => {...c, 'workdayStart': s, 'workdayEnd': e},
                      );
                      _snack('تم حفظ ساعات الدوام');
                    },
                    child: const Text(
                      'حفظ ساعات الدوام',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ),
              ],
            ),
          ),
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('حساب الوقت المتوقع'),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('q-morning'),
                      controller: qMorningCtl,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'بداية الصباحي (HH:MM)',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: const Key('q-evening'),
                      controller: qEveningCtl,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'بداية المسائي (HH:MM)',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('q-slot'),
                controller: qSlotCtl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'المدة لكل مريض (دقائق)',
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  key: const Key('save-queue-timing'),
                  style: FilledButton.styleFrom(
                    backgroundColor: GlassColors.of(context).gold,
                    foregroundColor: GlassColors.of(context).brand900,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () {
                    _update(
                      (c) => {
                        ...c,
                        'queueMorningStart': qMorningCtl.text.trim(),
                        'queueEveningStart': qEveningCtl.text.trim(),
                        'queueSlotMin': jsNumOr0(qSlotCtl.text) > 0
                            ? jsNumOr0(qSlotCtl.text)
                            : 15,
                      },
                    );
                    _snack('تم حفظ إعدادات الوقت');
                  },
                  child: const Text(
                    'حفظ إعدادات الوقت',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
        ),
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('رسالة الدور الجاهزة (واتساب / SMS)'),
              TextField(
                key: const Key('q-watpl'),
                controller: qWaCtl,
                maxLines: 3,
                style: const TextStyle(fontSize: 12),
                decoration: const InputDecoration(isDense: true),
              ),
              const SizedBox(height: 4),
              Text(
                'المتغيرات: {name} الاسم · {center} المركز · {clinic} العيادة · {time} الوقت المتوقع',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  key: const Key('save-queue-tpl'),
                  style: FilledButton.styleFrom(
                    backgroundColor: GlassColors.of(context).gold,
                    foregroundColor: GlassColors.of(context).brand900,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () {
                    _update((c) => {...c, 'queueWaTemplate': qWaCtl.text});
                    _snack('تم حفظ الرسالة');
                  },
                  child: const Text(
                    'حفظ الرسالة',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// خيارُ المسح المتكرر بالكاميرا — مُطفأ افتراضياً للمحافظة على السلوك
  /// الحالي والبطارية. عند تفعيله يلتقط التطبيق إطارات متباعدة، ويفتح الملف
  /// عند أول قراءة صحيحة؛ الالتقاط اليدوي يبقى بديلاً على شاشة الكاميرا.
  Widget _cameraScanBody(JMap cfg) {
    final enabled = cfg['fileCodeCameraAutoRead'] != false;
    return Column(
      children: [
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('القراءة التلقائية بالكاميرا'),
              Material(
                color: Colors.transparent,
                child: SwitchListTile(
                  key: const Key('camera-qr-auto-read'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'فتح الملف عند قراءة الرمز',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: Text(
                    enabled
                        ? 'عند ظهور رمز بطاقة المريض داخل الإطار، يقرأه التطبيق ويفتح الملف تلقائياً.'
                        : 'متوقف حالياً؛ تبقى الكاميرا على الالتقاط اليدوي.',
                    style: TextStyle(
                      fontSize: 11,
                      color: GlassColors.of(context).mut2,
                    ),
                  ),
                  value: enabled,
                  onChanged: (value) =>
                      _update((c) => {...c, 'fileCodeCameraAutoRead': value}),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'يمكن إيقاف القراءة من هذا الخيار. لن يفتح أي ملف إلا بعد قراءة رقم ملف صحيح؛ والرموز الأخرى لا تُفتح.',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.5,
                  color: GlassColors.of(context).mut2,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ═══ م425 — قسم «الطابعة»: اختيار البلوتوث الحرارية + اختبار طباعة ═══
  // ═══ م426 — قسم «الطابعة»: اختيار البلوتوث المقترنة + اختبار طباعة ═══
  Widget _printerBody(JMap _) {
    // م471 — الإذن والطابعة المختارة تفضيلان محليان لهذا الجهاز والحساب.
    // أي اختيارٍ قديمٍ متزامن في app.config لا يُفعّل الطباعة تلقائياً.
    final printerPrefs = readThermalPrinterPreferences(
      ref.read(localDbProvider),
    );
    final enabled = printerPrefs.enabled;
    final saved = printerPrefs.device;
    return Column(
      children: [
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('طابعة البلوتوث الحرارية'),
              // مفتاح التشغيل — نفس أسلوب التطبيق المرجعي.
              SwitchListTile(
                key: const Key('printer-enabled'),
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'استخدام طابعة بلوتوث',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  'عند التفعيل سيطلب التطبيق إذن الأجهزة القريبة، ثم يعرض الطابعات المقترنة لتختار منها.',
                  style: TextStyle(
                    fontSize: 11,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
                value: enabled,
                onChanged: _printerBusy
                    ? null
                    : (v) {
                        if (v) {
                          unawaited(_pickBondedPrinter(enableAfterPick: true));
                        } else {
                          saveThermalPrinterPreferences(
                            ref.read(localDbProvider),
                            enabled: false,
                          );
                          setState(() {});
                        }
                      },
              ),
              if (enabled) ...[
                const SizedBox(height: 8),
                Text(
                  'الطابعة المختارة',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: GlassColors.of(context).mut,
                  ),
                ),
                const SizedBox(height: 6),
                // قائمة الأجهزة المقترنة (لا كل أجهزة البلوتوث القريبة).
                InkWell(
                  key: const Key('printer-pick'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: _printerBusy
                      ? null
                      : () => _pickBondedPrinter(enableAfterPick: true),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: GlassColors.of(
                        context,
                      ).ink.withValues(alpha: .045),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: GlassColors.of(
                          context,
                        ).line.withValues(alpha: .7),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            saved != null
                                ? '${saved['name']}'
                                : 'اختر الطابعة المقترنة…',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: saved != null
                                  ? null
                                  : GlassColors.of(context).faint,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.bluetooth_searching_rounded,
                          size: 18,
                          color: GlassColors.of(context).mut2,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'تُعرض الأجهزة المقترنة بهاتفك فقط — قرّب الطابعة وأقرنها '
                  'من إعدادات البلوتوث أولاً إن لم تظهر.',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: GlassColors.of(context).faint,
                    height: 1.6,
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('printer-test'),
                    style: FilledButton.styleFrom(
                      backgroundColor: GlassColors.of(context).brand600,
                    ),
                    icon: const Icon(Icons.qr_code_rounded, size: 18),
                    label: const Text('اختبار الطباعة'),
                    onPressed: saved == null
                        ? null
                        : () => printOnSavedPrinter(
                            context,
                            renderFileCodeThermal('TEST1'),
                            deviceId: '${saved['id']}',
                            deviceName: '${saved['name']}',
                            familyId: saved['family']?.toString(),
                          ),
                  ),
                ),
              ],
            ],
          ),
        ),
        _glass(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 17,
                color: GlassColors.of(context).brandIcon,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'بعد اختيار الطابعة هنا، زر «طباعة مباشرة على الطابعة» في '
                  'بطاقة ملف المريض يطبع الـQR فوراً عليها بلا أن يسألك كل مرة — '
                  'لتلصقه على بطاقة المريض الورقية.',
                  style: TextStyle(
                    fontSize: 11,
                    color: GlassColors.of(context).mut,
                    height: 1.6,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// م471 — طلبُ صلاحية الأجهزة القريبة عند تفعيل الطباعة فقط، ثم عرضُ
  /// الأجهزة المقترنة داخل التطبيق. لا يُفعَّل المفتاح ولا يُحفظ جهازٌ قبل
  /// أن يمنح المستخدم الإذن ويختار طابعةً صراحةً.
  Future<void> _pickBondedPrinter({required bool enableAfterPick}) async {
    if (_printerBusy) return;
    setState(() => _printerBusy = true);
    try {
      final requestPermission = ref.read(
        thermalPrinterPermissionRequestProvider,
      );
      if (!await requestPermission()) {
        if (mounted) {
          showAppToast(
            context,
            'لم يُمنح إذن الأجهزة القريبة؛ بقيت الطباعة متوقفة.',
          );
        }
        return;
      }
      if (!mounted) return;
      final transport = thermalTransportFactory();
      final bonded = await transport.bondedDevices();
      if (!mounted) return;
      if (bonded.isEmpty) {
        showAppToast(
          context,
          'لا أجهزة بلوتوث مقترنة. أقرن الطابعة من إعدادات هاتفك أولاً '
          '(البلوتوث ← إقران جهاز) ثم عد هنا.',
        );
        return;
      }
      final chosen = await showModalBottomSheet<ThermalDevice>(
        context: context,
        backgroundColor: GlassColors.of(context).surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (sheetCtx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
                child: Text(
                  'اختر الطابعة المقترنة',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final d in bonded)
                      ListTile(
                        key: Key('bonded-${d.id}'),
                        dense: true,
                        leading: Icon(
                          d.family == PrinterFamily.unknown
                              ? Icons.bluetooth_rounded
                              : Icons.print_rounded,
                          size: 18,
                          color: GlassColors.of(context).brandIcon,
                        ),
                        title: Text(
                          d.name,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          printerFamilyMessage(d.family, d.name),
                          style: TextStyle(
                            fontSize: 10.5,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                        onTap: () => Navigator.pop(sheetCtx, d),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
      if (chosen == null || !mounted) return;

      // إن لم يُكشف النوع من الاسم نسأل يدوياً ونحفظه — فلا يُسأل ثانيةً.
      final String familyId;
      if (chosen.family == PrinterFamily.unknown) {
        final family = await showDialog<PrinterFamily>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text(
              'حدّد نوع الطابعة',
              style: TextStyle(fontSize: 14),
            ),
            content: const Text(
              'لم أتعرّف على النوع من الاسم. جرّب «الشائع» أولاً — فهو الأشيع. '
              'وإن خرج ورق فارغ أو أسود فأوقف الطابعة وبدّل النوع من هنا.',
              style: TextStyle(fontSize: 12.5, height: 1.7),
            ),
            actions: [
              TextButton(
                onPressed: () =>
                    Navigator.pop(dialogContext, PrinterFamily.escPos),
                child: const Text('الشائع (ESC/POS)'),
              ),
              TextButton(
                onPressed: () =>
                    Navigator.pop(dialogContext, PrinterFamily.catBle),
                child: const Text('طابعة صغيرة خاصة'),
              ),
            ],
          ),
        );
        if (family == null) return;
        familyId = family.name;
      } else {
        familyId = chosen.family.name;
      }
      saveThermalPrinterPreferences(
        ref.read(localDbProvider),
        enabled: enableAfterPick,
        device: {'id': chosen.id, 'name': chosen.name, 'family': familyId},
      );
      if (!mounted) return;
      setState(() {});
      showAppToast(context, 'حُفظت الطابعة: ${chosen.name} على هذا الجهاز');
    } on PlatformException catch (_) {
      if (mounted) {
        showAppToast(
          context,
          'لم يمنح النظام إذن الأجهزة القريبة؛ بقيت الطباعة متوقفة.',
        );
      }
    } catch (error, stack) {
      recordError(error, stack, context: 'settings:select_thermal_printer');
      if (mounted) {
        showAppToast(
          context,
          'تعذّر قراءة الطابعات المقترنة. تحقق من البلوتوث وحاول ثانيةً.',
        );
      }
    } finally {
      if (mounted) setState(() => _printerBusy = false);
    }
  }

  // ═══ 5) الحماية والتأكيدات ═══

  /// م97 — البوابة الموحّدة للمفتاحين (القفل عند الفتح + البصمة):
  /// كلاهما مطفأٌ افتراضاً، وتشغيلُ أيٍّ منهما يستلزم «رمز قفل التطبيق»
  /// معيَّناً — إن لم يوجد يُفتح حوار تعيينٍ إجباري (الإلغاء = يبقى
  /// المفتاح مطفأً). ينطبق على الجميع: كلمةُ المرور مفتاحُ **الحساب**،
  /// والرمزُ مفتاحُ **الشاشة** — كالتطبيقات المعتادة. فلا يصل أحدٌ إلى
  /// قفلٍ أو بصمةٍ بلا رمزٍ يفتح بهما.
  ///
  /// يعيد `true` حين يجوز التفعيل (رمزٌ موجود أو عُيّن الآن).
  Future<bool> _requirePinForToggle(String featureLabel) async {
    final db = ref.read(localDbProvider);
    if (hasPinVerifier(db)) return true;
    final saved = await showPinSetupDialog(
      context,
      db: db,
      reason: PinSetupReason.settings,
    );
    if (!mounted) return false;
    if (!saved) {
      _snack('تعيين رمز القفل شرطُ تفعيل «$featureLabel»');
    }
    return saved;
  }

  Future<void> _setLockOnStartGated(bool enable) async {
    final db = ref.read(localDbProvider);
    if (!enable) {
      setState(() {
        _lockOnStart = false;
        _biometric = false;
        setLockOnStart(db, false);
        // البصمة شرطها قفل البدء، فلا تترك مفتاحاً مفعلاً وحده.
        setBiometricEnabled(db, false);
      });
      return;
    }
    final ok = await _requirePinForToggle('القفل عند فتح التطبيق');
    if (!mounted) return;
    setState(() {
      _lockOnStart = ok;
      if (ok) setLockOnStart(db, true);
    });
  }

  Future<void> _setBiometricGated(bool enable) async {
    final db = ref.read(localDbProvider);
    if (!enable) {
      setState(() {
        _biometric = false;
        setBiometricEnabled(db, false);
      });
      return;
    }
    if (!_lockOnStart) {
      _snack(
        'فعّل القفل عند فتح التطبيق أولاً، ثم يمكنك تفعيل الدخول بالبصمة.',
      );
      return;
    }
    final ok = await _requirePinForToggle('الدخول بالبصمة');
    if (!mounted) return;
    setState(() {
      _biometric = ok;
      if (ok) setBiometricEnabled(db, true);
    });
  }

  Widget _protectBody(JMap cfg) {
    final dc = _dc(cfg);
    final db = ref.read(localDbProvider);
    return _glass(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // م87 — قفل الدخول والبصمة (تفضيلات محليّة لكل جهاز، لا تُزامَن).
          _secH('قفل الدخول'),
          _toggleRow(
            'القفل عند فتح التطبيق',
            'يطلب رمز الفتح عند كل فتحٍ للتطبيق (يُنصح به بشدّة). '
                'إطفاؤه يجعل الفتح مباشراً بلا رمزٍ على هذا الجهاز.',
            _lockOnStart,
            (v) => _setLockOnStartGated(v),
            key: const Key('set-lock-on-start'),
          ),
          // م206 — البصمة على الهاتف وحده (قرار المالك): والحكمُ يأتي من
          // `biometricPlatformSupported` نفسِها التي تُبطل المفتاحَ في
          // المنطق، فلا يفترق ما يُعرَض عمّا يَنفُذ.
          if (biometricPlatformSupported())
            _toggleRow(
              'الدخول بالبصمة',
              'فتحٌ أسرع ببصمة الجهاز. يتطلّب تفعيل القفل عند فتح التطبيق '
                  'وتعيين رمز PIN أولاً؛ ويبقى الرمز متاحاً دائماً كبديل.',
              _biometric,
              (v) => _setBiometricGated(v),
              key: const Key('set-biometric'),
            ),
          // م91/٤ — «رمز قفل التطبيق»: بندٌ لمن دخل بلا كلمة مرور (Google)
          // أو من عيّن رمزاً سابقاً. صاحبُ كلمة المرور لا يراه إطلاقاً —
          // كلمتُه هي مفتاح القفل كما كانت (انظر pinSettingsEntryVisible).
          if (pinSettingsEntryVisible(db))
            _glass(
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          hasPinVerifier(db)
                              ? 'تغيير رمز القفل'
                              : 'تعيين رمز القفل',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'رمزٌ رقمي يفتح قفل الشاشة على هذا الجهاز — '
                          'دخولُ Google لا يترك كلمةَ مرورٍ محلية تفتحه. '
                          'محليٌّ لا يُزامَن، ويُمسح عند الخروج.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const Key('set-pin-btn'),
                    onPressed: () async {
                      await showPinSetupDialog(
                        context,
                        db: db,
                        reason: PinSetupReason.settings,
                      );
                      if (mounted) {
                        setState(() {
                          /* حال الرمز تغيّر */
                        });
                      }
                    },
                    child: Text(hasPinVerifier(db) ? 'تغيير' : 'تعيين'),
                  ),
                ],
              ),
            ),
          // م91/٥ — التنبيه الصادق: القفل مفعَّل ولا وسيلةَ فتحٍ إطلاقاً ⇒
          // شاشةُ القفل القادمة خيارُها الوحيد الخروج. يُصارَح المالك هنا
          // قبل أن يقابلها، وبجواره زرُّ الخلاص الفوري.
          if (lockTrapWarningDue(db))
            Container(
              key: const Key('set-lock-warning'),
              width: double.infinity,
              margin: const EdgeInsets.symmetric(vertical: 5),
              padding: const EdgeInsets.all(13),
              decoration: BoxDecoration(
                color: const Color.fromRGBO(245, 158, 11, .08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: const Color.fromRGBO(245, 158, 11, .35),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 20,
                    color: (GlassColors.active(context)
                        ? GlassColors.of(context).orange
                        : const Color(0xFFB45309)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'القفل مفعَّل لكن لا وسيلةَ فتحٍ على هذا الجهاز — '
                      'عند القفل لن يتاح إلا تسجيل الخروج. عيِّن رمزَ '
                      'قفلٍ الآن أو فعِّل البصمة.',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.5,
                        color: (GlassColors.active(context)
                            ? GlassColors.of(context).orange
                            : const Color(0xFF92400E)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const Key('set-lock-warning-btn'),
                    onPressed: () async {
                      await showPinSetupDialog(
                        context,
                        db: db,
                        reason: PinSetupReason.settings,
                      );
                      if (mounted) {
                        setState(() {
                          /* التنبيه قد زال */
                        });
                      }
                    },
                    child: const Text('تعيين رمز الآن'),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 14),
          _secH('تأكيد مزدوج قبل الحذف'),
          Text(
            'تحكم في عرض نافذة التأكيد مع العداد لكل نوع سجل — '
            'اضغط Enter بعد تعديل المدة',
            style: TextStyle(
              fontSize: 11.5,
              color: GlassColors.of(context).mut2,
            ),
          ),
          const SizedBox(height: 6),
          for (final (key, label, sub) in dcItems)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          sub,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: 56,
                    child: TextField(
                      key: Key('dc-dur-$key'),
                      controller: _dcDurCtl(key, dc['${key}Dur']),
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 11.5),
                      decoration: const InputDecoration(isDense: true),
                      onSubmitted: (v) => _saveDc(key, dur: jsNumOr0(v)),
                    ),
                  ),
                  Text(
                    ' ثانية',
                    style: TextStyle(
                      fontSize: 11,
                      color: GlassColors.of(context).mut2,
                    ),
                  ),
                  Switch(
                    key: Key('dc-on-$key'),
                    value: dc['${key}On'] == true,
                    onChanged: (v) => _saveDc(key, on: v),
                  ),
                ],
              ),
            ),
          // م143 — مهلة التراجع عن حذف الأشعة (تفضيلٌ محليّ لكل جهاز):
          // بعد الحذف يظهر شريطٌ فيه «تراجع» لهذه المدة قبل الحذف النهائي.
          // «إيقاف المؤقّت» (0) يجعل الحذف فورياً بلا مهلة تراجع.
          const SizedBox(height: 14),
          _secH('مهلة التراجع عن الحذف'),
          Text(
            'بعد حذف صورة أشعة يظهر شريطٌ يتيح التراجع خلال هذه المدة قبل '
            'الحذف النهائي. «إيقاف المؤقّت» يجعل الحذف فورياً.',
            style: TextStyle(
              fontSize: 11.5,
              color: GlassColors.of(context).mut2,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'المدة قبل تثبيت الحذف',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 150,
                child: DropdownButtonFormField<int>(
                  key: const Key('pref-delete-undo'),
                  initialValue:
                      _kXrayDeleteUndoChoices.contains(_deleteUndoSecs)
                      ? _deleteUndoSecs
                      : _kXrayDeleteUndoDefault,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final s in _kXrayDeleteUndoChoices)
                      DropdownMenuItem(
                        value: s,
                        child: Text(
                          s == 0 ? 'إيقاف المؤقّت' : '$s ثوانٍ',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    final db = ref.read(localDbProvider);
                    setXrayDeleteUndoSecs(db, v);
                    setState(() => _deleteUndoSecs = v);
                    // نفس نبض التحديث الذي تستعمله بقية المفاتيح.
                    ref.read(configRevProvider.notifier).state++;
                    _snack(
                      v == 0
                          ? 'تم إيقاف مؤقّت التراجع — الحذف فوري'
                          : 'مهلة التراجع: $v ثوانٍ',
                    );
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  TextEditingController _dcDurCtl(String key, Object? current) {
    return dcDurCtls.putIfAbsent(
      key,
      () => TextEditingController(text: jsNumOr0(current).toStringAsFixed(0)),
    );
  }

  void _saveDc(String key, {bool? on, num? dur}) {
    _update((c) {
      final dc = _dc(c);
      if (on != null) dc['${key}On'] = on;
      if (dur != null) dc['${key}Dur'] = dur.clamp(0, 30);
      return {...c, 'dcConfirm': dc};
    });
  }

  // ═══ 6) الإشعارات ═══

  // ═══ المصروفات والرواتب ═══
  Widget _expensesBody(JMap cfg) {
    return Column(
      children: [
        _toggleRow(
          'ترحيل المتبقّي من الرواتب',
          'عند التفعيل: المتبقّي غير المسحوب يُرحَّل للشهر التالي ويتراكم منذ شهر '
              'انضمام الموظف. عند الإطفاء: يصفّر المتبقّي مطلع كل شهر (الوضع الحالي).',
          cfg['salaryCarryover'] == true,
          (v) => _update((c) => {...c, 'salaryCarryover': v}),
          key: const Key('set-salary-carryover'),
        ),
      ],
    );
  }

  Widget _notifBody(JMap cfg) {
    return Column(
      children: [
        _toggleRow(
          'تذكير المواعيد القادمة',
          'إشعار عند فتح التطبيق بمواعيد اليوم والغد',
          cfg['apptNotif'] != false,
          (v) => _update((c) => {...c, 'apptNotif': v}),
          key: const Key('set-apptnotif'),
        ),
        // م179 — خيارا «العودة التلقائية لتبويب الإضافة» و«حفظ حالة
        // التبويب» أُلغيا نهائياً (قرار المالك). السلوك مُثبَّت على
        // الافتراضي الذي كان سارياً: لا عودة تلقائية بعد موعد المتابعة،
        // ومغادرة السجلات/المالية تعيد القسم إلى بدايته.
        // م275 — مفتاحُ «إظهار زر تحميل التحديث» **انتقل** إلى بطاقة
        // «تحديثات التطبيق» في «حول التطبيق» (طلبُ المالك): موضعُه
        // الطبيعيُّ بجانب التحديث لا بين تذكيرات المواعيد.
      ],
    );
  }

  // ═══ 7) المظهر والعرض ═══

  // ═══ م-تكافؤ — «الموظفون والصلاحيات» قسمٌ رئيسي مستقل (قرار المالك) ═══
  // البطاقتان انتقلتا من _themeBody حيث كانتا مدفونتين تحت إعدادات
  // المظهر: تفعيل النظام (بالوضع الفردي) + إدارة المستخدمين والسجل
  // (للإدارة) + الإيقاف الآمن.
  Widget _staffBody(JMap cfg) {
    // م196 — **تفاعلية**: كانت تُقرأ عبر watch(reposProvider) وحده،
    // والمستودعُ كائنٌ لا يتغيّر عند كتابة الإعدادات ولا عند سحب
    // المزامنة ⇒ القيمة تبقى بائتة، فيظهر «تفعيل نظام الموظفين» بينما
    // النظام مفعَّل فعلاً (أو العكس بعد إيقافه من جهازٍ آخر) — وهو
    // التناقض الذي رآه المالك على الكمبيوتر. مراقبةُ نبضة الإعدادات
    // تجعلها تُحسم من الحقيقة الحالية دائماً.
    ref.watch(configRevProvider);
    final hasUsers = StaffStore(ref.watch(reposProvider).settings).hasAnyUser;
    final isAdmin = staffIsAdmin(ref.watch(currentStaffProvider));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // الوضع الفردي: تفعيل نظام الموظفين (اختياري — قرار المالك).
        if (!hasUsers)
          _glass(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _secH('نظام الموظفين والصلاحيات'),
                Text(
                  'الوضع الحالي: فردي — بلا تسجيل دخولٍ ولا كلمة مرور. '
                  'فعّل النظام إن كان يعمل معك موظفون، لتمنح كلَّ واحدٍ '
                  'حساباً بصلاحياتٍ محدودة.',
                  style: TextStyle(
                    fontSize: 11,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const Key('enable-staff-system'),
                    style: FilledButton.styleFrom(
                      backgroundColor: GlassColors.of(context).brand600,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () async {
                      final nav = Navigator.of(context);
                      final done = await showEnableStaffSystemDialog(
                        context,
                        ref,
                      );
                      if (done && mounted) nav.maybePop();
                    },
                    icon: const Icon(
                      Icons.admin_panel_settings_rounded,
                      size: 18,
                    ),
                    label: const Text('تفعيل نظام الموظفين'),
                  ),
                ),
              ],
            ),
          ),
        // م118 — المستخدمون والصلاحيات (للإدارة حصراً).
        // م180 — بشرط hasUsers أيضاً: بعد إيقاف النظام من جهازٍ آخر كانت
        // جلسة الإدارة العالقة تُظهر هذه البطاقة **مع** بطاقة التفعيل معاً
        // (علة «الخيارين» التي أبلغ عنها المالك) — الشرطان متنافيان الآن.
        if (hasUsers && isAdmin)
          _glass(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _secH('المستخدمون والصلاحيات'),
                Text(
                  'حسابات موظفي الاستعلامات وصلاحياتهم وكلمات مرورهم',
                  style: TextStyle(
                    fontSize: 11,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('open-staff-users'),
                        style: FilledButton.styleFrom(
                          backgroundColor: GlassColors.of(context).brand600,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const StaffUsersScreen(),
                          ),
                        ),
                        icon: const Icon(
                          Icons.manage_accounts_rounded,
                          size: 18,
                        ),
                        label: const Text('إدارة المستخدمين'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // م120 — سجل التدقيق: من فعل ماذا ومتى (للإدارة فقط).
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('open-activity-log'),
                        style: FilledButton.styleFrom(
                          backgroundColor: GlassColors.of(context).goldDark,
                          foregroundColor: GlassColors.active(context)
                              ? GlassColors.of(context).inkInverse
                              : Colors.white,
                        ),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const ActivityLogScreen(),
                          ),
                        ),
                        icon: const Icon(Icons.history_rounded, size: 18),
                        label: const Text('سجل النشاط'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const Divider(height: 1),
                const SizedBox(height: 10),
                // إيقاف النظام والعودة للوضع الفردي (آمنٌ للبيانات تماماً).
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    key: const Key('disable-staff-system'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: GlassColors.of(context).red,
                      side: BorderSide(color: GlassColors.of(context).red),
                    ),
                    onPressed: () async {
                      final nav = Navigator.of(context);
                      final done = await showDisableStaffSystemDialog(
                        context,
                        ref,
                      );
                      if (done && mounted) nav.maybePop();
                    },
                    icon: const Icon(Icons.person_off_rounded, size: 18),
                    label: const Text('إيقاف النظام — العودة للاستخدام الفردي'),
                  ),
                ),
              ],
            ),
          ),
        // موظفٌ غير إداري والنظام مفعّل: توضيحٌ بدل قسمٍ فارغ.
        if (hasUsers && !isAdmin)
          _glass(
            child: Row(
              children: [
                Icon(
                  Icons.lock_person_rounded,
                  size: 18,
                  color: GlassColors.of(context).mut2,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'إدارة الموظفين والصلاحيات متاحة لحساب الإدارة فقط.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: GlassColors.of(context).mut,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _themeBody(JMap cfg) {
    final scale = ref.watch(fontScaleProvider);
    final themeMode = ref.watch(themeModeProvider);
    // م40 — قيم Vue الحرفية (fs-small/medium/large/xlarge).
    const sizes = [
      ('صغير', 0.85),
      ('عادي', 1.0),
      ('كبير', 1.2),
      ('أكبر', 1.45),
    ];
    final tabBottom = cfg['tabBarPosition'] == 'bottom';

    Widget segBtn(String label, bool on, VoidCallback onTap, {Key? key}) =>
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: on
                ? FilledButton(
                    key: key,
                    style: FilledButton.styleFrom(
                      backgroundColor: GlassColors.of(context).gold,
                      foregroundColor: GlassColors.of(context).brand900,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: onTap,
                    child: Text(label, style: const TextStyle(fontSize: 11.5)),
                  )
                : OutlinedButton(
                    key: key,
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: onTap,
                    child: Text(label, style: const TextStyle(fontSize: 11.5)),
                  ),
          ),
        );

    void metaSet(String key, String value) => ref.read(localDbProvider).execute(
      'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
      "VALUES (?, ?, datetime('now'))",
      [key, value],
    );

    return Column(
      children: [
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('حجم الخط'),
              Row(
                children: [
                  for (final (label, v) in sizes)
                    segBtn(label, (scale - v).abs() < 0.01, () {
                      metaSet('dental_font_size', '$v');
                      ref.read(fontScaleProvider.notifier).state = v;
                    }, key: Key('font-$label')),
                ],
              ),
            ],
          ),
        ),
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('المظهر'),
              Row(
                children: [
                  segBtn('فاتح', themeMode == 'light', () {
                    metaSet('dental_theme', 'light');
                    ref.read(themeModeProvider.notifier).state = 'light';
                  }, key: const Key('theme-light')),
                  segBtn('داكن', themeMode == 'dark', () {
                    metaSet('dental_theme', 'dark');
                    ref.read(themeModeProvider.notifier).state = 'dark';
                  }, key: const Key('theme-dark')),
                ],
              ),
            ],
          ),
        ),
        if (phoneGlassAllowed)
          _toggleRow(
            'الثيم الزجاجي (الهاتف)',
            'أزرق زجاجي؛ أوقفه للعودة إلى الثيم الحالي.',
            ref.watch(phoneGlassProvider),
            (value) {
              // Local only: never overwrite the user's classic dental_theme.
              try {
                metaSet('dental_phone_glass', value ? 'true' : 'false');
              } catch (_) {
                /* Preference writes are best effort. */
              }
              ref.read(phoneGlassProvider.notifier).state = value;
            },
            key: const Key('set-phone-glass-theme'),
          ),
        // (قرار المالك — نسخة الكمبيوتر): خيار «تبويبات أعلى/أسفل» خاص
        // بالهاتف — يُحذف من إعدادات الكمبيوتر فقط (الشريط الجانبي بديله)
        // ويبقى في الهاتف كما هو حرفياً.
        if (!isDesktopUi(context))
          _glass(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _secH('موقع شريط التبويبات'),
                Text(
                  'تحديد مكان شريط التبويبات (الرئيسية ← الحجوزات): في الأعلى أو في الأسفل',
                  style: TextStyle(
                    fontSize: 11,
                    color: GlassColors.of(context).mut2,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    segBtn(
                      'أعلى',
                      !tabBottom,
                      () => _update((c) => {...c, 'tabBarPosition': 'top'}),
                      key: const Key('tabbar-top'),
                    ),
                    segBtn(
                      'أسفل',
                      tabBottom,
                      () => _update((c) => {...c, 'tabBarPosition': 'bottom'}),
                      key: const Key('tabbar-bottom'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        if (!isDesktopUi(context))
          _toggleRow(
            'الجدول المختصر لإدخال اليوم (الهاتف)',
            'فعّله لتقليل الأعمدة؛ الجدول القديم هو الافتراضي.',
            cfg['mobileDailyCompactTable'] == true,
            (v) => _update((c) => {...c, 'mobileDailyCompactTable': v}),
            key: const Key('set-mobile-daily-compact-table'),
          ),
        // م100 — نظام ترقيم الأسنان (Palmer/FDI): تفضيل عرضٍ مُزامَن لا يمسّ
        // تخزين الأسنان المحايد. الغياب = FDI (ISO 3950، الأوسع عالمياً).
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('نظام ترقيم الأسنان'),
              Text(
                'طريقة عرض رقم السن في المخطط والتقارير — Palmer '
                '(رقم داخل زاوية الربع) أو FDI (رقمان حسب ISO 3950). '
                'لا يغيّر أي بيانات محفوظة، ويُطبَّق على أجهزة العيادة كلها.',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  segBtn(
                    'FDI',
                    '${cfg['toothNotation'] ?? 'palmer'}' != 'palmer',
                    () => _update((c) => {...c, 'toothNotation': 'fdi'}),
                    key: const Key('notation-fdi'),
                  ),
                  segBtn(
                    'Palmer',
                    '${cfg['toothNotation'] ?? 'palmer'}' == 'palmer',
                    () => _update((c) => {...c, 'toothNotation': 'palmer'}),
                    key: const Key('notation-palmer'),
                  ),
                ],
              ),
            ],
          ),
        ),
        // م196 — بطاقة «الزر العائم (+)» أُزيلت كلياً (قرار المالك):
        // الزر ظاهرٌ دائماً بموضعه الافتراضي، ولا إعدادَ لموقعه بعد اليوم.
        // قرّاء `fabPosition` القدامى يسقطون للوسط، فالبيانات القديمة
        // لا تُكسر ولا تحتاج ترحيلاً.
        // م-تكافؤ — بطاقتا «نظام الموظفين» و«المستخدمون والصلاحيات»
        // انتقلتا من هنا إلى قسمٍ رئيسي مستقل «الموظفون والصلاحيات»
        // (_staffBody) — كانتا مدفونتين تحت إعدادات المظهر (قرار المالك).

        // ═══ م116 — العرض والتوقيت (قرار المالك) ═══
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('العرض والتوقيت'),
              Text(
                'نظام الوقت والأرقام وفاصل الفترة — تسري على كل التطبيق',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'نظام الوقت',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: GlassColors.of(context).brandText,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  segBtn(
                    '12 ساعة (ص/م)',
                    cfg['timeFormat'] != '24',
                    () => _update((c) => {...c, 'timeFormat': '12'}),
                    key: const Key('time-12'),
                  ),
                  segBtn(
                    '24 ساعة',
                    cfg['timeFormat'] == '24',
                    () => _update((c) => {...c, 'timeFormat': '24'}),
                    key: const Key('time-24'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'نظام الأرقام',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: GlassColors.of(context).brandText,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  segBtn(
                    'غربي 123',
                    cfg['digitStyle'] != 'arabic',
                    () => _update((c) => {...c, 'digitStyle': 'western'}),
                    key: const Key('digits-western'),
                  ),
                  segBtn(
                    'هندي ١٢٣',
                    cfg['digitStyle'] == 'arabic',
                    () => _update((c) => {...c, 'digitStyle': 'arabic'}),
                    key: const Key('digits-arabic'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'بداية الفترة المسائية (دخل اليوم)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: GlassColors.of(context).brandText,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      key: const Key('period-cutoff'),
                      isExpanded: true,
                      initialValue: () {
                        final c = cfg['periodCutoffHour'];
                        final h = c is num ? c.toInt() : 12;
                        return (h >= 1 && h <= 23) ? h : 12;
                      }(),
                      decoration: const InputDecoration(isDense: true),
                      items: [
                        for (var h = 1; h <= 23; h++)
                          DropdownMenuItem(
                            value: h,
                            child: Text(
                              h < 12
                                  ? 'الساعة $h صباحاً'
                                  : h == 12
                                  ? 'الساعة 12 ظهراً'
                                  : 'الساعة ${h - 12} مساءً',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                      ],
                      onChanged: (v) =>
                          _update((c) => {...c, 'periodCutoffHour': v ?? 12}),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                'ما قبلها «صباحي» وما بعدها «مسائي» في جدول دخل اليوم.',
                style: TextStyle(
                  fontSize: 10.5,
                  color: GlassColors.of(context).mut2,
                ),
              ),
            ],
          ),
        ),
        // م125 — ميزة شارة عدد الديون أُلغيت نهائياً (قرار المالك)؛
        // حُذف مفتاحها من هنا وحُذفت الشارة من بطاقة الديون.
      ],
    );
  }

  // ═══ 8) التخزين والنسخ الاحتياطي ═══

  /// م179 — بطاقة الأرشفة الباردة صارت **معلوماتية + استرجاع فقط** (قرار
  /// المالك): زال مفتاح التفعيل ومنتقي النافذة وزر «أرشفة الآن» — الأرشفة
  /// مفعّلة دائماً بنافذة ستة أشهر وتعمل في الخلفية بلا تدخّل. ويبقى
  /// الاسترجاع لأنه حاجة الجهاز الجديد (يملأ الناقص ولا يمسّ الأحدث).
  Widget _archiveGlass() {
    ref.watch(_archiveRev); // إعادة البناء بعد الاسترجاع
    final arch = ref.read(coldArchiveProvider);
    if (arch == null) return const SizedBox.shrink();
    final last = arch.lastRunMs;
    final lastTxt = last == 0
        ? 'لم تعمل بعد'
        : 'آخر أرشفة: ${DateTime.fromMillisecondsSinceEpoch(last).toString().split(' ').first}';
    return _glass(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _secH('الأرشفة الباردة'),
          // م94 — بلا أسماء بنيةٍ تحتية في نصوص الواجهة (تفضيل المالك).
          Text(
            'تعمل تلقائياً في الخلفية كل ستة أشهر: ما يتجاوز النافذة يُحزَم '
            'إلى التخزين السحابي ثم يُزال من قاعدة المزامنة — أجهزتك تحتفظ '
            'بنسخها كاملةً، ولا حذف قبل التأكد من وصول الحزمة ومن أن كل '
            'أجهزتك استلمت الصفوف.',
            style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut2),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                Icons.schedule_rounded,
                size: 14,
                color: GlassColors.of(context).brandIcon,
              ),
              const SizedBox(width: 5),
              Text(
                lastTxt,
                key: const Key('archive-last-run'),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: GlassColors.of(context).strong,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const Key('archive-restore'),
              onPressed: _restoreArchive,
              icon: const Icon(Icons.unarchive_rounded, size: 15),
              label: const Text(
                'استرجاع الأرشيف',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'الاسترجاع للجهاز الجديد: يملأ الناقص من الأرشيف ولا يمسّ '
            'الأحدث محلياً.',
            style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut2),
          ),
        ],
      ),
    );
  }

  Widget _storageBody(JMap cfg) {
    return Column(
      children: [
        // م134 — بطاقة حصة تخزين صور الأشعة (المرحلة ٣): شريط الاستهلاك
        // وتحذيرات 80/90/100٪. تُعرض في الوضع السحابي فقط (الحصة تُدار سحابياً).
        // م352 — وتختفي كلياً حين تُوقَف الأشعةُ للحساب (من الخطة أو اللوحة):
        // لا حصةَ تُعرض لميزةٍ لا يملكها (لقطة المالك).
        if (ref.read(cloudConfigProvider) != null &&
            ref.watch(xrayAllowedProvider))
          _StorageQuotaCard(),
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('المزامنة'),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'مزامنة تلقائية',
                      style: TextStyle(
                        fontSize: 12,
                        color: GlassColors.of(context).mut,
                      ),
                    ),
                  ),
                  Switch(
                    key: const Key('set-autosync'),
                    value: cfg['autoSync'] != false,
                    onChanged: (v) {
                      _update((c) => {...c, 'autoSync': v});
                      WidgetsBinding.instance.addPostFrameCallback(
                        (_) => applyAutoSync(ref),
                      );
                    },
                  ),
                ],
              ),
              Row(
                children: [
                  Text(
                    'كل: ',
                    style: TextStyle(
                      fontSize: 12,
                      color: GlassColors.of(context).mut,
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      key: const Key('syncmin-input'),
                      controller: syncMinCtl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: '30',
                      ),
                    ),
                  ),
                  Text(
                    ' دقيقة ',
                    style: TextStyle(
                      fontSize: 12,
                      color: GlassColors.of(context).mut,
                    ),
                  ),
                  FilledButton(
                    key: const Key('syncmin-save'),
                    style: FilledButton.styleFrom(
                      backgroundColor: GlassColors.of(context).gold,
                      foregroundColor: GlassColors.of(context).brand900,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () {
                      final v = jsNumOr0(syncMinCtl.text);
                      _update((c) => {...c, 'syncMin': v < 5 ? 5 : v});
                      _snack('تم الحفظ');
                    },
                    child: const Text('حفظ', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // م475 — مدةُ «المريض النشط» (تمهيدُ أولِ مزامنةٍ يحمّل النشطين
              // وسجلاتهم الحديثة فقط). القيمُ المسموحة 3 أو 6 — الافتراضي 6.
              Row(
                children: [
                  Text(
                    'المريض النشط: زيارة خلال ',
                    style: TextStyle(
                      fontSize: 12,
                      color: GlassColors.of(context).mut,
                    ),
                  ),
                  const SizedBox(width: 6),
                  DropdownButton<int>(
                    key: const Key('active-months-select'),
                    isDense: true,
                    value: activePatientMonths(_readConfig()),
                    items: const [
                      DropdownMenuItem(value: 3, child: Text('3 أشهر')),
                      DropdownMenuItem(value: 6, child: Text('6 أشهر')),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      _update((c) => {...c, 'activePatientMonths': v});
                    },
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const SizedBox(height: 4),
              // م54 — المعنى الصحيح للفاصل: سقف الخمول. النشاط (كتابة
              // محلية/تغيير وارد/فتح التطبيق) يزامن خلال ثوانٍ دائماً.
              Text(
                'أقصى فاصل بين مزامنتين في الخمول — أي نشاط أو فتح '
                'للتطبيق يزامن فوراً خلال ثوانٍ',
                style: TextStyle(
                  fontSize: 11,
                  color: GlassColors.of(context).mut2,
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const Key('sync-now'),
                  onPressed: ref.watch(syncUiProvider.select((s) => s.syncing))
                      ? null
                      : () async {
                          final result = await ref.read(syncUiProvider.notifier).manualSync();
                          if (!mounted || result.status == 'stopped') return;
                          _snack(syncUiText(
                            ref.read(syncUiProvider),
                            ref.read(netPhaseProvider),
                          ));
                        },
                  icon: const Icon(Icons.sync_rounded, size: 15),
                  label: const Text(
                    'مزامنة الآن',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
              Text(
                syncUiText(ref.watch(syncUiProvider), ref.watch(netPhaseProvider)),
                key: const Key('sync-now-status'),
                style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut),
              ),
            ],
          ),
        ),
        // م472/P2 — توفيرُ المساحة: إخلاءٌ آمنٌ + استرجاعٌ (لا يمسّ المال).
        _glass(child: const SpaceMaintenanceCard()),
        // م70 — الأرشفة الباردة: تُعرض بالوضع السحابي مع R2 فقط (خارجه
        // يكون coldArchive = null فلا بطاقة — لا مفاتيح ميتة في الواجهة).
        if (ref.watch(coldArchiveProvider) != null) _archiveGlass(),
        // م272/و-2 — **تصديرُ البيانات عاد** ببندٍ صريحٍ في خطة الـSaaS:
        // حقُّ نقلِ البيانات شرطُ بيعٍ للعيادات. (م179 ألغى البطاقةَ كلَّها
        // ومنطقُها بقي؛ العائدُ هنا **التصديرُ وحدَه** — والاستعادةُ لا
        // تُعرض: زرٌّ يدهس كلَّ شيءٍ لا يوضع بجانب زرٍّ بريء.)
        _glass(child: const DataExportCard()),
      ],
    );
  }

  // م179 — دوال النسخ الاحتياطي (_exportsDir / _exportExcel / _exportJson /
  // _importJson) حُذفت مع بطاقتها: لم يبق لها مستدعٍ في الواجهة.

  // ═══ 9) قوالب واتساب ═══

  Widget _waBody(JMap cfg) {
    return _glass(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'استخدم {name} لاسم المريض و {center} لاسم العيادة',
            style: TextStyle(
              fontSize: 11.5,
              color: GlassColors.of(context).mut2,
            ),
          ),
          const SizedBox(height: 6),
          for (var i = 0; i < waTpls.length; i++)
            Container(
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: GlassColors.of(context).surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: GlassColors.of(context).line),
              ),
              child: Column(
                children: [
                  TextField(
                    key: Key('watpl-lbl-$i'),
                    controller: waTpls[i]['lbl'],
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: 'اسم القالب',
                    ),
                  ),
                  TextField(
                    key: Key('watpl-msg-$i'),
                    controller: waTpls[i]['msg'],
                    maxLines: 3,
                    style: const TextStyle(fontSize: 11.5),
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: 'نص الرسالة...',
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      key: Key('watpl-del-$i'),
                      style: TextButton.styleFrom(
                        foregroundColor: GlassColors.of(context).red,
                      ),
                      onPressed: () => setState(() {
                        waTpls[i]['lbl']!.dispose();
                        waTpls[i]['msg']!.dispose();
                        waTpls.removeAt(i);
                      }),
                      child: const Text(
                        '✕ حذف القالب',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              key: const Key('add-watpl'),
              onPressed: () => setState(
                () => waTpls.add({
                  'lbl': TextEditingController(),
                  'msg': TextEditingController(),
                }),
              ),
              child: const Text(
                '+ إضافة قالب جديد',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const Key('save-watpls'),
              style: FilledButton.styleFrom(
                backgroundColor: GlassColors.of(context).gold,
                foregroundColor: GlassColors.of(context).brand900,
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () {
                _update(
                  (c) => {
                    ...c,
                    'waTemplates': [
                      for (final t in waTpls)
                        if (t['lbl']!.text.trim().isNotEmpty ||
                            t['msg']!.text.trim().isNotEmpty)
                          {
                            'lbl': t['lbl']!.text.trim(),
                            'msg': t['msg']!.text.trim(),
                          },
                    ],
                  },
                );
                _snack('تم حفظ القوالب');
              },
              icon: const Icon(Icons.check_rounded, size: 15),
              label: const Text('حفظ القوالب', style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }

  // ═══ 10) إعدادات المختبرات ═══

  Widget _labsBody(JMap cfg) {
    return Column(
      children: [
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('قائمة المختبرات'),
              for (var i = 0; i < labCtls.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: Key('lab-name-$i'),
                          controller: labCtls[i],
                          style: const TextStyle(fontSize: 12),
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: 'اسم المختبر',
                          ),
                        ),
                      ),
                      IconButton(
                        key: Key('lab-del-$i'),
                        visualDensity: VisualDensity.compact,
                        icon: Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: GlassColors.of(
                              context,
                            ).red.withValues(alpha: .10),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.close_rounded,
                            size: 13,
                            color: GlassColors.of(context).red,
                          ),
                        ),
                        onPressed: () => setState(() {
                          labCtls[i].dispose();
                          labCtls.removeAt(i);
                        }),
                      ),
                    ],
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('new-lab-input'),
                      controller: newLabCtl,
                      style: const TextStyle(fontSize: 12),
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'مختبر جديد...',
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton(
                    key: const Key('add-lab'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () {
                      final v = newLabCtl.text.trim();
                      if (v.isEmpty) return;
                      setState(() {
                        labCtls.add(TextEditingController(text: v));
                        newLabCtl.clear();
                      });
                    },
                    child: const Text(
                      '+ إضافة',
                      style: TextStyle(fontSize: 11.5),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  key: const Key('save-labs'),
                  style: FilledButton.styleFrom(
                    backgroundColor: GlassColors.of(context).gold,
                    foregroundColor: GlassColors.of(context).brand900,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () {
                    _update(
                      (c) => {
                        ...c,
                        'labs': [
                          for (final ctl in labCtls)
                            if (ctl.text.trim().isNotEmpty) ctl.text.trim(),
                        ],
                      },
                    );
                    _snack('تم حفظ المختبرات');
                  },
                  child: const Text(
                    'حفظ المختبرات',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
        ),
        _glass(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _secH('أنواع التركيبات وأسعارها — لكل مختبر'),
              // م162 — اختيار المختبر الذي تُحرَّر أنواعه + نسخ من آخر.
              Builder(
                builder: (context) {
                  final labNames = [
                    for (final c in labCtls)
                      if (c.text.trim().isNotEmpty) c.text.trim(),
                  ];
                  if (labNames.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        'أضف مختبراً أولاً من القائمة أعلاه',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: GlassColors.of(context).mut2,
                        ),
                      ),
                    );
                  }
                  if (labTypesEditLab.isEmpty ||
                      !labNames.contains(labTypesEditLab)) {
                    // م430/ب — يفتح على المختبر الافتراضي المحفوظ (الذي يقرأه
                    // زر +) إن وُجد — فالموضعان يُظهران نفس القائمة دائماً.
                    final def =
                        '${ref.read(appConfigProvider)['defaultLab'] ?? ''}'
                            .trim();
                    labTypesEditLab = def.isNotEmpty && labNames.contains(def)
                        ? def
                        : labNames.first;
                  }
                  // م430/ج — 🔴 **الأنواع تظهر فوراً عند فتح القسم** (بلاغ
                  // المالك: «لازم تظهر أنواعها فوراً بدون ما أضغط على اسم
                  // العيادة»). كانت تُحمَّل فقط عند **تغيير** المختبر
                  // (onChanged) فتبقى القائمةُ فارغةً عند الفتح حتى تضغط.
                  // فنحمّلها فوراً إن كانت فارغةً — أول فتحٍ يملؤها.
                  if (labTypeCtls.isEmpty) {
                    _loadLabTypeCtls(
                      ref.read(appConfigProvider),
                      labTypesEditLab,
                    );
                  }
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            key: const Key('labtypes-lab'),
                            isExpanded: true,
                            initialValue: labTypesEditLab,
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: 'المختبر',
                            ),
                            items: [
                              for (final l in labNames)
                                DropdownMenuItem(
                                  value: l,
                                  child: Text(
                                    l,
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                            ],
                            onChanged: (v) => setState(() {
                              labTypesEditLab = v ?? labNames.first;
                              _loadLabTypeCtls(
                                ref.read(appConfigProvider),
                                labTypesEditLab,
                              );
                              // م430/ب — 🔴 **نفس المختبر دائماً** (قرار المالك):
                              // المختبرُ المختارُ هنا يُحفظ «المختبرَ الافتراضيَّ»
                              // فيقرأه زر + في «زيارة جديدة» — فالإعداداتُ وزرُ +
                              // يُظهران نفسَ الأنواع دائماً، مهما كان مختبرُ
                              // النموذج. بلا هذا كانا يقرآن مختبرَين مختلفين
                              // فيظهر النوعُ نفسُه بشكلٍ مختلف.
                              _update(
                                (c) => {...c, 'defaultLab': labTypesEditLab},
                              );
                            }),
                          ),
                        ),
                        const SizedBox(width: 6),
                        // م162 — اقتراح المساعد: نسخ أنواع مختبرٍ آخر.
                        PopupMenuButton<String>(
                          key: const Key('labtypes-copy'),
                          tooltip: 'نسخ الأنواع من مختبر آخر',
                          icon: Icon(
                            Icons.copy_all_rounded,
                            size: 17,
                            color: GlassColors.of(context).goldDark,
                          ),
                          onSelected: (from) => setState(() {
                            final cfg0 = ref.read(appConfigProvider);
                            final byLab = cfg0['labTypesByLab'];
                            List src = const [];
                            if (byLab is Map && byLab[from] is List) {
                              src = byLab[from] as List;
                            } else if (cfg0['labTypes'] is List) {
                              src = cfg0['labTypes'] as List;
                            }
                            for (final (a, b) in labTypeCtls) {
                              a.dispose();
                              b.dispose();
                            }
                            labTypeCtls = [
                              for (final t in src)
                                if (t is Map)
                                  (
                                    TextEditingController(
                                      text: '${t['name'] ?? ''}',
                                    ),
                                    TextEditingController(
                                      text: jsNumOr0(
                                        t['defaultPrice'],
                                      ).toStringAsFixed(0),
                                    ),
                                  ),
                            ];
                          }),
                          itemBuilder: (context) => [
                            for (final l in labNames)
                              if (l != labTypesEditLab)
                                PopupMenuItem(
                                  value: l,
                                  child: Text(
                                    'نسخ من: $l',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
              for (var i = 0; i < labTypeCtls.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: Key('labtype-name-$i'),
                          controller: labTypeCtls[i].$1,
                          style: const TextStyle(fontSize: 12),
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: 'اسم النوع',
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      SizedBox(
                        width: 80,
                        child: TextField(
                          key: Key('labtype-price-$i'),
                          controller: labTypeCtls[i].$2,
                          keyboardType: TextInputType.number,
                          style: const TextStyle(fontSize: 12),
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: 'السعر',
                          ),
                        ),
                      ),
                      IconButton(
                        key: Key('labtype-del-$i'),
                        visualDensity: VisualDensity.compact,
                        icon: Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: GlassColors.of(
                              context,
                            ).red.withValues(alpha: .10),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.close_rounded,
                            size: 13,
                            color: GlassColors.of(context).red,
                          ),
                        ),
                        onPressed: () => _deleteLabType(i),
                      ),
                    ],
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('new-labtype-name'),
                      controller: newLabTypeNameCtl,
                      style: const TextStyle(fontSize: 12),
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'نوع جديد...',
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  SizedBox(
                    width: 80,
                    child: TextField(
                      key: const Key('new-labtype-price'),
                      controller: newLabTypePriceCtl,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(fontSize: 12),
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'السعر',
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton(
                    key: const Key('add-labtype'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () {
                      final v = newLabTypeNameCtl.text.trim();
                      if (v.isEmpty) return;
                      setState(() {
                        labTypeCtls.add((
                          TextEditingController(text: v),
                          TextEditingController(
                            text: newLabTypePriceCtl.text.trim(),
                          ),
                        ));
                        newLabTypeNameCtl.clear();
                        newLabTypePriceCtl.clear();
                      });
                    },
                    child: const Text('+', style: TextStyle(fontSize: 13)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  key: const Key('save-labtypes'),
                  style: FilledButton.styleFrom(
                    backgroundColor: GlassColors.of(context).gold,
                    foregroundColor: GlassColors.of(context).brand900,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () {
                    // م162 — الحفظ لقائمة المختبر المحدد وحده
                    // (labTypesByLab) — يتزامن عبر app.config كالمعتاد.
                    if (labTypesEditLab.isEmpty) {
                      _snack('اختر مختبراً أولاً');
                      return;
                    }
                    _update(
                      (c) => {
                        ...c,
                        'labTypesByLab': {
                          ...(c['labTypesByLab'] is Map
                              ? Map<String, Object?>.from(
                                  c['labTypesByLab'] as Map,
                                )
                              : <String, Object?>{}),
                          labTypesEditLab: [
                            for (final (nameCtl, priceCtl) in labTypeCtls)
                              if (nameCtl.text.trim().isNotEmpty)
                                {
                                  'name': nameCtl.text.trim(),
                                  'defaultPrice': jsNumOr0(priceCtl.text),
                                },
                          ],
                        },
                      },
                    );
                    _snack('تم حفظ أنواع $labTypesEditLab');
                  },
                  child: const Text(
                    'حفظ الأنواع',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ═══ تسجيل الخروج ═══

  /// منظومة الخروج الآمن — توأم SettingsModal + LogoutDialog حرفياً:
  ///   ١) الوضع السحابي وأوفلاين ⇒ منع الخروج (لا تُفقد بيانات غير متزامنة).
  ///   ٢) صور معلقة ⇒ حوار: رفع ثم خروج / حذف وخروج / إلغاء.
  ///   ٣) مزامنة قبل الخروج بشاشة حجب وسقف 12ث — فشلها يلغي الخروج.
  Future<void> _confirmLogout() async {
    final cloud = ref.read(cloudConfigProvider) != null;
    final online = ref.read(onlineProvider);
    final pending = ref.read(pendingXrayUploadsProvider);

    // ١) حارس الأوفلاين (الوضع السحابي فقط).
    if (cloud && !online) {
      _snack(
        'لا يوجد اتصال بالإنترنت — لن يتم تسجيل الخروج حتى لا تفقد بياناتك '
        'غير المتزامنة. اتصل بالإنترنت ثم أعد المحاولة',
      );
      return;
    }

    // ٢) صور معلقة ⇒ حوار الخيارات (توأم LogoutDialog).
    String action = 'confirm'; // confirm | upload | delete | cancel
    if (cloud && pending > 0) {
      action = await _pendingUploadsLogoutDialog(pending) ?? 'cancel';
      if (action == 'cancel' || !mounted) return;
    } else {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('تسجيل الخروج'),
          content: const Text(
            'هل أنت متأكد من تسجيل الخروج؟ سيتم مزامنة بياناتك قبل الخروج.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('logout-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: GlassColors.of(context).red,
                foregroundColor: GlassColors.active(context)
                    ? GlassColors.of(context).inkInverse
                    : null,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('تسجيل الخروج'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }

    // نسخة الكمبيوتر (قرار المالك §ثالثاً): الخروج = إعادة ضبط مصنعي —
    // مسحٌ كامل لا رجعة فيه. في الوضع المحلي (بلا سحابة) لا نسخة تحفظ
    // البيانات، فالمسح فقدانٌ نهائي ⇒ تأكيدٌ مكتوب صريح قبله. الوضع
    // السحابي يمسح بعد المزامنة الموثقة (تجري داخل _runLogout).
    final factoryReset = isDesktopUi(context);
    if (factoryReset && !cloud) {
      final confirmed = await _confirmDestructiveWipe();
      if (confirmed != true || !mounted) return;
    }

    // ٣) تنفيذ الخروج بشاشة حجب (رفع/حذف الصور ثم مزامنة ثم خروج).
    await _runLogout(action, cloud: cloud, factoryReset: factoryReset);
  }

  /// نسخة الكمبيوتر — الوضع المحلي: تأكيد مكتوب صريح قبل المسح النهائي.
  /// يجب كتابة «احذف نهائياً» حرفياً كي يُفعَّل زرّ الحذف (توأم أنماط
  /// التأكيد المدمّر في الأنظمة الحرجة — لا نقرة واحدة تمحو عيادة).
  Future<bool?> _confirmDestructiveWipe() {
    final ctl = TextEditingController();
    const phrase = 'احذف نهائياً';
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dctx) => StatefulBuilder(
        builder: (dctx, setSt) => AlertDialog(
          title: Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                color: GlassColors.of(context).red,
                size: 22,
              ),
              SizedBox(width: 8),
              Expanded(child: Text('خروج نهائي — مسح كل البيانات')),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'هذا الجهاز في الوضع المحلي — لا نسخة سحابية لبياناته. '
                'تسجيل الخروج هنا يمحو نهائياً: كل المرضى والسجلات والديون '
                'والمواعيد والصور والمصروفات والرواتب ومفتاح التشفير — '
                'بلا أي إمكانية للاستعادة.\n\nاكتب «$phrase» للتأكيد:',
                style: TextStyle(fontSize: 13, height: 1.7),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('wipe-confirm-field'),
                controller: ctl,
                autofocus: true,
                onChanged: (_) => setSt(() {}),
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                  hintText: phrase,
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
              key: const Key('wipe-confirm-btn'),
              style: FilledButton.styleFrom(
                backgroundColor: GlassColors.of(context).red,
                foregroundColor: GlassColors.active(context)
                    ? GlassColors.of(context).inkInverse
                    : null,
              ),
              onPressed: ctl.text.trim() == phrase
                  ? () => Navigator.pop(dctx, true)
                  : null,
              child: const Text('امحُ واخرج'),
            ),
          ],
        ),
      ),
    );
  }

  /// م193 — عدّ الصور المعلقة لعيادات قراءة-فقط (لا تُرفع أبداً؛ تُحذف
  /// أو تبقى حتى ترقية الخطة).
  int _readonlyPendingCount() {
    final repos = ref.read(reposProvider);
    final access = clinicAccessOf(ref.read(localDbProvider));
    if (access.readonlyClinics.isEmpty) return 0;
    var n = 0;
    for (final r in repos.xrays.getPendingUploads()) {
      final c = '${r['clinic'] ?? r['clinic_id'] ?? ''}'.trim();
      if (c.isNotEmpty && access.isReadonly(c)) n++;
    }
    return n;
  }

  /// م193 — حذف الصور المعلقة لعيادات القراءة-فقط وحدها (تطهير محلي —
  /// لم تصل الخادم قط). يعيد عدد المحذوف.
  int _deleteReadonlyPending() {
    final repos = ref.read(reposProvider);
    final store = ref.read(xrayStoreProvider);
    final access = clinicAccessOf(ref.read(localDbProvider));
    var n = 0;
    for (final r in repos.xrays.getPendingUploads()) {
      final c = '${r['clinic'] ?? r['clinic_id'] ?? ''}'.trim();
      if (c.isNotEmpty && access.isReadonly(c)) {
        store.deleteXray('${r['id']}');
        n++;
      }
    }
    if (n > 0) ref.read(xrayVersionProvider.notifier).state++;
    return n;
  }

  /// حوار الصور المعلقة عند الخروج — رفع ثم خروج / حذف وخروج / إلغاء.
  /// م193 — يفصّل صور عيادات القراءة-فقط: لا تُرفع، فخيار الرفع يرفع
  /// الممكن ويعرض حسم الباقي، وخيار الحذف يطهّر الكل.
  Future<String?> _pendingUploadsLogoutDialog(int count) {
    final ro = _readonlyPendingCount();
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تسجيل الخروج'),
        content: Text(
          ro == 0
              ? 'لديك $count ${count == 1 ? 'صورة' : 'صور'} بانتظار الرفع.'
              : ro == count
              ? 'لديك $count ${count == 1 ? 'صورة' : 'صور'} بانتظار الرفع '
                    'كلها لعيادات قراءة فقط — لا يمكن رفعها ضمن خطتك، '
                    'ويمكن حذفها والخروج (بياناتك الأخرى محفوظة).'
              : 'لديك $count صور بانتظار الرفع، منها $ro لعيادات قراءة '
                    'فقط لا يمكن رفعها — سيُرفع الممكن ويُعرض حسم الباقي.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'cancel'),
            child: const Text('إلغاء'),
          ),
          TextButton(
            key: const Key('logout-delete-imgs'),
            onPressed: () => Navigator.pop(context, 'delete'),
            child: Text(
              'حذف وخروج',
              style: TextStyle(color: GlassColors.of(context).red),
            ),
          ),
          FilledButton(
            key: const Key('logout-upload-imgs'),
            onPressed: () => Navigator.pop(context, 'upload'),
            child: const Text('رفع ثم خروج'),
          ),
        ],
      ),
    );
  }

  Future<void> _runLogout(
    String action, {
    required bool cloud,
    bool factoryReset = false,
  }) async {
    final navigator = Navigator.of(context);
    // شاشة حجب أثناء المعالجة (لا يمكن الإلغاء).
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            SizedBox(width: 16),
            Expanded(child: Text('جارٍ تجهيز الخروج...')),
          ],
        ),
      ),
    );
    var abort = false;
    // م-خروج آمن — ما بقي غير مرفوع بعد المزامنة (للرسالة وللبوابة).
    var pendingAfter = const PendingCounts();
    try {
      final queue = ref.read(xrayUploadQueueProvider);
      if (action == 'delete') {
        // حذف الصور المعلقة محلياً ثم خروج مباشر.
        final store = ref.read(xrayStoreProvider);
        for (final x in ref.read(reposProvider).xrays.getPendingUploads()) {
          store.deleteXray('${x['id']}');
        }
        ref.read(xrayVersionProvider.notifier).state++;
      } else if (action == 'upload') {
        // م211 — سقفٌ على التصريف: كان بلا مهلةٍ إطلاقاً، فشبكةٌ متجمدة
        // تُبقي «جارٍ تجهيز الخروج...» معلقاً للأبد على الكمبيوتر
        // (الحوار barrierDismissible: false ولا مخرجَ آخر).
        await queue?.drainNow().timeout(
          const Duration(seconds: 90),
          onTimeout: () => throw Exception('drain timeout'),
        );
        var remaining = ref.read(pendingXrayUploadsProvider);
        // م193 — بقايا الرفع كلها لعيادات قراءة-فقط (لا تُرفع أبداً):
        // اعرض حسمها بدل خروجٍ فاشلٍ غامض — حذفٌ محلي (لم تصل الخادم
        // قط) ثم متابعة الخروج، أو إلغاء.
        if (remaining > 0 && mounted) {
          final ro = _readonlyPendingCount();
          if (ro >= remaining) {
            final del = await showDialog<bool>(
              context: context,
              builder: (dctx) => AlertDialog(
                title: const Text('صور لعيادات قراءة فقط'),
                content: Text(
                  'رُفع الممكن. بقيت $ro ${ro == 1 ? 'صورة' : 'صور'} '
                  'لعيادات قراءة فقط لا يمكن رفعها ضمن خطتك الحالية. '
                  'حذفها والمتابعة للخروج؟',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dctx, false),
                    child: const Text('إلغاء'),
                  ),
                  FilledButton(
                    key: const Key('logout-delete-ro'),
                    style: FilledButton.styleFrom(
                      backgroundColor: GlassColors.of(context).red,
                      foregroundColor: GlassColors.active(context)
                          ? GlassColors.of(context).inkInverse
                          : null,
                    ),
                    onPressed: () => Navigator.pop(dctx, true),
                    child: const Text('حذف وخروج'),
                  ),
                ],
              ),
            );
            if (del == true) {
              _deleteReadonlyPending();
              remaining = ref.read(pendingXrayUploadsProvider);
            }
          }
        }
        if (remaining > 0 && ref.read(pendingXrayUploadsProvider) > 0) {
          abort = true;
        }
      }
      // مزامنة قبل الخروج (سحابي فقط) — فشلها يلغي الخروج.
      //
      // م211 — الميزانية كانت **12 ثانية** بينما الدورةُ الواحدة تملك
      // شرعياً 20ث سحباً + 20ث دفعاً (engine.cycleTimeoutMs)، والدورةُ
      // القسرية تنتظر دورةً جاريةً قبلها — فكان فشلُ الخروج **حتمياً
      // حسابياً** كلما تصادف مع دورةٍ بطيئة، برسالةٍ لا تفسّر شيئاً.
      // الآن: 50 ثانية تسع دورةً قسريةً كاملة.
      //
      // م-خروج آمن (قرار المالك) — الحكمُ للعدّ الصادق بعد المزامنة لا لنجاح
      // الدورة وحده: أيّ تعديلٍ متسخ أو محجور أو صورةٍ غير مرفوعة ⇒ يُمنع
      // الخروج (هاتفاً وسطح مكتب، قبل المسح المصنعي) ولا يُحذف شيء. المسار
      // واحد للمنصّتين: `syncThenCountPending` (مزامنة قسرية بسقف 50ث ثم عدّ).
      if (!abort && cloud) {
        pendingAfter = await ref
            .read(authProvider.notifier)
            .syncThenCountPending(timeout: const Duration(seconds: 50));
        if (!pendingAfter.isClean) abort = true;
      }
    } catch (_) {
      abort = true;
    }
    if (abort) {
      // م211 — الإغلاقُ عبر navigator الملتقط (لا context): يعمل حتى لو
      // فُكّت الشاشة، فلا يبقى حوارُ الحجب معلقاً للأبد.
      navigator.pop();
      if (mounted) _logoutAbortNotice(pendingAfter);
      return;
    }
    // م211 — الخروجُ (تصفيرُ المصادقة وإسقاطُ الجلسة) صار **قبل** المسح
    // المصنعي لا بعده: كان `logout()` يُنادى بعد `runFactoryReset` فيقرأ
    // `localDbProvider` المُبطل — والقراءةُ تعيد إنشاءه، فتُخلق قاعدةٌ
    // مشفرةٌ **جديدة** بمفتاحٍ حُذف من مخزن النظام للتو ⇒ الإقلاعُ التالي
    // يجد ملفاً مشفراً بلا مفتاح ⇒ شاشةُ «تعذّر فتح قاعدة البيانات»
    // الخضراء في **كل** خروجٍ مكتبي. الآن: الخروجُ والقاعدةُ حية، ثم
    // المسح، ثم **إغلاقُ التطبيق فوراً** فلا إطارَ يُبنى بعد حذف المفتاح.
    // (م95 — على الهاتف يبقى الخروجُ قبل الإغلاق فيهبط على شاشة الدخول
    // مباشرةً بلا وميض، كما كان.)
    if (factoryReset) {
      // سطح المكتب: البوابة أعلاه عبرت (لا معلّق في الوضع السحابي، أو
      // تأكيدٌ مكتوب في المحلي) ⇒ الخروج ثم المسح المصنعي كما كان حرفياً.
      await ref.read(authProvider.notifier).logout();
      try {
        await runFactoryReset(ref);
      } catch (e) {
        // المسح أفضل جهد: عطلٌ فيه لا يمنع الخروج (البيانات على الأقل
        // مشفَّرة، والمفتاح قد يبقى — يُبلَّغ في السجل عبر منقّي PHI).
        recordError(e, StackTrace.current, context: 'logout:factory-reset');
      }
      // لا popUntil هنا: أيُّ بناءٍ بعد المسح قد يقرأ localDbProvider
      // فيُنشئ قاعدةً بمفتاحٍ محذوف. الإغلاقُ الفوري هو الضمانة.
      exit(0);
    }
    if (cloud) {
      // م-خروج آمن — الهاتف السحابي: لا معلّق ⇒ مسحٌ كامل لبيانات الحساب من
      // الجهاز ثم خروج (الخادم يحمل كلّ شيء ويعيده عند العودة). البوابة
      // تُفحص مجدداً لحظة المسح: تعديلٌ وقع بعد المزامنة يمنعه.
      final left = await ref.read(authProvider.notifier).logoutAndWipe();
      if (!left.isClean) {
        navigator.pop();
        if (mounted) _logoutAbortNotice(left);
        return;
      }
    } else {
      // الوضع المحلي (بلا سحابة): الجهاز هو النسخة الوحيدة — لا مسح.
      await ref.read(authProvider.notifier).logout();
    }
    navigator.popUntil((r) => r.isFirst);
  }

  /// م211 — رسالةُ فشل الخروج: تقول **السبب والعدد** وتعرض الفعل، بدل
  /// «تعذّر إكمال المزامنة/الرفع» العمياء التي تركت المالك يعيد التنصيب
  /// أربع مرات في ثماني دقائق (مقيسة من سجل الأجهزة) بحثاً عن مخرج.
  ///
  /// م-خروج آمن — الأعداد من العدّ الصادق نفسه الذي يحكم البوابة
  /// ([countAccountPending]: متسخة · محجورة · صور غير مرفوعة)، والفعلُ
  /// «إعادة المزامنة» متاحٌ **دائماً** (لا عند الحجر وحده): يعيد المحجور
  /// ويُصرّف الصور ثم يقول بصدق ما بقي.
  void _logoutAbortNotice([PendingCounts? counts]) {
    var p = counts;
    if (p == null || p.isClean) {
      try {
        p = countAccountPending(ref.read(localDbProvider));
      } catch (_) {
        p = null; // قاعدةٌ غير جاهزة — رسالةٌ عامة
      }
    }
    final quarantined = p?.quarantined ?? 0;
    final msg = (p != null && !p.isClean)
        ? logoutBlockedMessageAr(p)
        : 'لم يتم تسجيل الخروج: تعذّر إكمال المزامنة. تحقق من الاتصال ثم '
              'حاول مجدداً — بياناتك محفوظة على الجهاز ولم يُحذف شيء.';
    // م239 — فوقَ حوار تسجيل الخروج لا خلفَه.
    showAppToast(
      context,
      msg,
      duration: const Duration(seconds: 10),
      actionLabel: 'إعادة المزامنة',
      onAction: () async {
        try {
          final engine = ref.read(syncEngineProvider);
          final r = quarantined > 0
              ? await engine.retryFailedAndSync()
              : await engine.syncNow();
          try {
            await ref.read(xrayUploadQueueProvider)?.drainNow();
          } catch (_) {
            /* أفضل جهد */
          }
          final left = countAccountPending(ref.read(localDbProvider));
          if (mounted) {
            _snack(
              left.isClean
                  ? 'تم رفع كل التغييرات — أعد تسجيل الخروج الآن'
                  : r.ok
                  ? 'ما زال هناك ما لم يُرفع: ${left.describeAr()}'
                  : 'ما زال الإرسال متعذراً — تحقق من الاتصال',
            );
          }
        } catch (_) {
          if (mounted) _snack('ما زال الإرسال متعذراً');
        }
      },
    );
  }
}

/// م134 — بطاقة حصة تخزين صور الأشعة (المرحلة ٣).
///
///  تعرض شريط الاستهلاك (المستهلك/الحصة) بتلوين العتبات 80/90/100٪ ورسالة
///  حالة صريحة. تجلب الحصة الحيّة من الخادم عند الفتح (أفضل جهد)، وتعمل من
///  المخبَّأ بلا اتصال. القياس من عدّاد الجهاز (storage_meter) لا من مسح
///  ملفات (تُحذف النسخة الكاملة بعد الرفع).
class _StorageQuotaCard extends ConsumerStatefulWidget {
  @override
  ConsumerState<_StorageQuotaCard> createState() => _StorageQuotaCardState();
}

class _StorageQuotaCardState extends ConsumerState<_StorageQuotaCard> {
  @override
  void initState() {
    super.initState();
    // تحديث الحصة من الخادم عند الفتح — ثم إعادة بناء لعرض الرقم الحيّ.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final meter = ref.read(storageMeterProvider);
      await meter.refreshQuota();
      if (mounted) setState(() {});
    });
  }

  (Color, String, IconData) _levelStyle(StorageLevel lvl) => switch (lvl) {
    StorageLevel.full => (
      GlassColors.of(context).red,
      'التخزين ممتلئ — احذف صوراً قديمة أو رقِّ الاشتراك لرفع صور جديدة.',
      Icons.error_rounded,
    ),
    StorageLevel.warn90 => (
      GlassColors.of(context).red,
      'اقترب التخزين من الامتلاء (فوق ٩٠٪).',
      Icons.warning_amber_rounded,
    ),
    StorageLevel.warn80 => (
      (GlassColors.active(context)
          ? GlassColors.of(context).orange
          : const Color(0xFFD97706)),
      'التخزين تجاوز ٨٠٪ — يُنصح بحذف صور قديمة قريباً.',
      Icons.warning_amber_rounded,
    ),
    StorageLevel.ok => (
      GlassColors.of(context).brand600,
      'المساحة كافية.',
      Icons.check_circle_rounded,
    ),
  };

  /// م198 — عددُ الصور المحذوفة التي لم يُحذف كائنها من R2 بعد.
  int _pendingRootDeletes() {
    try {
      return pendingDeletes(ref.read(localDbProvider)).length;
    } catch (_) {
      return 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    // نُعيد القراءة عند كل نبضة نسخة أشعة (رفع/حذف) فيتحدّث الشريط حيّاً.
    ref.watch(xrayVersionProvider);
    final StorageMeter meter = ref.read(storageMeterProvider);
    final used = meter.usedBytes;
    final quota = meter.quotaBytes;
    final ratio = meter.ratio;
    final (color, msg, icon) = _levelStyle(meter.level);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 5),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface2,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: GlassColors.of(context).line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ترويسة القسم بنمط _secH (بطاقة مستقلة لا تصل دواله الخاصة).
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 14,
                  decoration: BoxDecoration(
                    color: GlassColors.of(context).gold,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                const SizedBox(width: 6),
                const Text(
                  'حصة تخزين صور الأشعة',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                ),
              ],
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${humanBytesAr(used)} من ${humanBytesAr(quota)}',
                  key: const Key('storage-quota-used'),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '${(ratio * 100).toStringAsFixed(1)}٪',
                key: const Key('storage-quota-pct'),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: color,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              key: const Key('storage-quota-bar'),
              value: ratio,
              minHeight: 10,
              backgroundColor: GlassColors.of(context).line,
              color: color,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  msg,
                  key: const Key('storage-quota-msg'),
                  style: TextStyle(fontSize: 11.5, color: color, height: 1.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'المتبقّي ${humanBytesAr((quota - used).clamp(0, quota))} · '
            '${meter.fileCount} صورة',
            style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut),
          ),
          // م352 — مستكشفُ الأشعة: كلُّ صور الحساب مجلداتٍ بأسماء المرضى،
          // بعرضِ قائمةٍ أو مصغّرات، وحذفٍ حقيقيٍّ ومشاركةٍ zip (هاتف ومكتب).
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const Key('storage-open-explorer'),
              onPressed: () => openXrayExplorer(context),
              icon: const Icon(Icons.folder_copy_rounded, size: 18),
              label: const Text('استعراض كل صور الأشعة'),
            ),
          ),
          // م198 — حذفٌ لم يبلغ الجذر بعد. الطابور يعاود في كل دورة (كل
          // 30ث · عودة الاتصال · مزامنة يدوية)، لكن فشلاً دائماً كان
          // **صامتاً تماماً**: الصورة اختفت من التطبيق والكائن باقٍ في R2
          // يستهلك الحصة بلا أن يعرف أحد. نُظهر العدد ونتيح إعادة المحاولة.
          if (_pendingRootDeletes() > 0) ...[
            const SizedBox(height: 4),
            InkWell(
              key: const Key('storage-pending-root-deletes'),
              onTap: () async {
                await ref.read(xrayUploadQueueProvider)?.drainNow();
                if (context.mounted) setState(() {});
              },
              child: Text(
                '${_pendingRootDeletes()} صورة محذوفة لم يُحذف ملفها من '
                'السحابة بعد — تُعاد المحاولة تلقائياً. اضغط للمحاولة الآن.',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.6,
                  fontWeight: FontWeight.w700,
                  color: (GlassColors.active(context)
                      ? GlassColors.of(context).orange
                      : const Color(0xFFB8860B)),
                ),
              ),
            ),
          ],
          // م197 — شفافيةُ التقدير: صفوفٌ قديمة لا تحمل حجماً مسجَّلاً
          // تُقدَّر بمتوسط صور الحساب (نفس منطق الخادم). نقولها للمستخدم
          // بدل أن يظن الرقم قياساً تاماً — ويتقلّص وحده مع كل رفعٍ جديد.
          if (meter.unsizedFiles > 0) ...[
            const SizedBox(height: 2),
            Text(
              key: const Key('storage-card-estimated'),
              '${meter.unsizedFiles} صورة قديمة محسوبة بالتقدير '
              '(متوسط صور حسابك) — تتحول إلى قياسٍ دقيق تدريجياً.',
              style: TextStyle(
                fontSize: 11,
                color: GlassColors.of(context).mut,
              ),
            ),
          ],
          // م192/ج — تفصيل الحصة حين توجد مساحة إضافية من مزوّد الخدمة:
          // «الأساسية + الإضافية = الإجمالي» فيعرف المستخدم ما له بالضبط.
          if (meter.extraMb > 0) ...[
            const SizedBox(height: 2),
            Text(
              key: const Key('storage-card-breakdown'),
              'الأساسية ${humanBytesAr(meter.baseMb * 1048576)} + إضافية '
              '${humanBytesAr(meter.extraMb * 1048576)} = ${humanBytesAr(quota)}',
              style: TextStyle(
                fontSize: 11,
                color: GlassColors.of(context).mut,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
