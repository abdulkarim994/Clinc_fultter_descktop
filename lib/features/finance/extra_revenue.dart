import '../../core/money.dart';
import '../../core/utils/ar_normalize.dart';
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart';
import '../settings/analyses3.dart';

typedef RevenueRow = Map<String, Object?>;
const revenueTypesKey = 'extraRevenueTypes';
const triRevenueId = 'tri';
const revenueTitle = 'الإيرادات الإضافية للعيادة';

String revenueLabel(RevenueRow row) {
  final name = '${row['analysisName'] ?? ''}'.trim();
  if (name.isNotEmpty && name != 'null') return name;
  final service = '${row['service'] ?? ''}'.trim();
  return const {'', 'null', 'تحاليل', 'تحليل'}.contains(service)
      ? kTriAnalysesName
      : service;
}

String revenueDay(RevenueRow row) {
  final day = '${row['incomeDate'] ?? ''}'.trim();
  return day.isEmpty || day == 'null' ? '${row['date'] ?? ''}' : day;
}

String revenueClinic(RevenueRow row) {
  final name = '${row['clinic'] ?? ''}'.trim();
  return name.isEmpty || name == 'null' ? '${row['clinic_id'] ?? ''}' : name;
}

String typeNameKey(String value) =>
    arNorm(value.trim()).toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

String revenueId(RevenueRow row) {
  final id = '${row['extraRevenueTypeId'] ?? ''}'.trim();
  if (id.isNotEmpty && id != 'null') return id;
  final name = revenueLabel(row);
  if (name == kTriAnalysesName || name == 'التحليل الثلاثي') {
    return triRevenueId;
  }
  return 'legacy:${typeNameKey(name)}';
}

class RevenueType {
  final String id, name;
  final num price;
  final bool enabled;
  const RevenueType(this.id, this.name, this.price, this.enabled);

  RevenueRow toJson() => {'name': name, 'price': price, 'enabled': enabled};
}

Map<String, RevenueType> revenueTypes(RevenueRow cfg) {
  final raw = cfg[revenueTypesKey];
  final out = {
    triRevenueId: RevenueType(
      triRevenueId,
      kTriAnalysesName,
      triAnalysesPrice(cfg),
      triAnalysesEnabled(cfg),
    ),
  };
  if (raw is Map) {
    for (final e in raw.entries) {
      final value = e.value;
      final id = e.key;
      if (id is! String || id == triRevenueId || id.isEmpty || value is! Map) {
        continue;
      }
      final name = '${value['name'] ?? ''}'.trim();
      if (name.isNotEmpty) {
        out[id] = RevenueType(
          id,
          name,
          jsNumOr0(value['price']),
          value['enabled'] == true,
        );
      }
    }
  }
  return out;
}

String? revenueTypeError(RevenueRow cfg, RevenueType type) {
  final key = typeNameKey(type.name);
  if (key.isEmpty || type.name.trim().length > 60) {
    return 'أدخل اسمًا من ١ إلى ٦٠ حرفًا';
  }
  if (type.id == triRevenueId ||
      key == typeNameKey('التحليل الثلاثي') ||
      revenueTypes(
        cfg,
      ).values.any((e) => e.id != type.id && typeNameKey(e.name) == key)) {
    return 'هذا الاسم مستخدم بالفعل';
  }
  if (!isLedgerAmount(type.price) || type.price < 0) return moneyInputError;
  return null;
}

RevenueRow withRevenueType(RevenueRow cfg, RevenueType type) {
  final error = revenueTypeError(cfg, type);
  if (error != null) throw ArgumentError(error);
  return {
    ...cfg,
    revenueTypesKey: {
      if (cfg[revenueTypesKey] is Map) ...(cfg[revenueTypesKey] as Map),
      type.id: type.toJson(),
    },
  };
}

// Keep the existing financial discriminator, row ID and sync envelope.
// The type name is a receipt snapshot, never joined to a mutable price list.
RevenueRow revenueRecord({
  RevenueRow? original,
  required RevenueType type,
  required num amount,
  required String day,
  required String clinic,
  required String payment,
  required String note,
  String? createdBy,
}) {
  if (amount <= 0 ||
      !isLedgerAmount(amount) ||
      clinic.trim().isEmpty ||
      !{'كاش', 'تحويل'}.contains(payment) ||
      day.length != 10 ||
      DateTime.tryParse(day)?.toIso8601String().substring(0, 10) != day) {
    throw ArgumentError('بيانات الإيراد غير صالحة');
  }
  final same = original != null && revenueId(original) == type.id;
  if ((!type.enabled && !same) ||
      (original != null &&
          jsTruthy(original['analysisOf']) &&
          (!same ||
              revenueClinic(original) != clinic ||
              day != revenueDay(original)))) {
    throw ArgumentError('لا يمكن تغيير ارتباط الإيراد بالزيارة');
  }
  final label = same ? revenueLabel(original) : type.name;
  return {
    if (original == null) ...{
      'id': genId(),
      'createdBy': ?createdBy,
      'name': '',
      'patient_name': '',
      'isDebt': 0,
      'isDebtPayment': 0,
      'isPros': 0,
      '_t': 'r',
    } else
      ...original,
    if (original == null || day != revenueDay(original)) ...{
      'date': day,
      'incomeDate': day,
    },
    if (original == null || clinic != revenueClinic(original)) ...{
      'clinic': clinic,
      'clinic_id': clinic,
    },
    'isAnalysis': 1,
    'payment': payment,
    'amount': amount,
    'analysisName': label,
    'extraRevenueTypeId': type.id,
    'extraRevenueNote': note.trim(),
    if (!same) 'service': type.id == triRevenueId ? 'تحاليل' : label,
    '_activityAt': jsNow(),
  };
}
