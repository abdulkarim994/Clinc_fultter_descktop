import '../../core/money.dart';
import '../../core/utils/ar_normalize.dart';
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart';
import '../settings/analyses3.dart';

typedef RevenueRow = Map<String, Object?>;
const revenueTypesKey = 'extraRevenueTypes';
const triRevenueId = 'tri';
const pharmacyGroup = 'group:pharmacy';
const revenueTitle = 'الإيرادات الإضافية للمركز';

String revenueLabel(RevenueRow row) {
  final name = '${row['analysisName'] ?? ''}'.trim();
  if (name.isNotEmpty && name != 'null') return name;
  final service = '${row['service'] ?? ''}'.trim();
  return const {'', 'null', 'تحاليل', 'تحليل'}.contains(service)
      ? kTriAnalysesName
      : service;
}

bool pharmacyReceipt(RevenueRow row) => row['extraRevenueKind'] == 'pharmacy';

String receiptDescription(RevenueRow row) => pharmacyReceipt(row)
    ? "الصيدلية · ${revenueLabel(row)} × ${row['extraRevenueQuantity'] ?? 1}"
    : revenueLabel(row);

// Validate the exact cent total before multiplication, including on web.
num? saleTotal(num unitPrice, int quantity) {
  if (quantity < 1 || !isLedgerAmount(unitPrice) || unitPrice <= 0) return null;
  final cents = toCents(unitPrice);
  if (cents <= 0 || quantity > 9007199254740991 ~/ cents) return null;
  final total = fromCents(cents * quantity);
  return toCents(total) == cents * quantity ? total : null;
}

String revenueDay(RevenueRow row) {
  final day = '${row['incomeDate'] ?? ''}'.trim();
  return day.isEmpty || day == 'null' ? '${row['date'] ?? ''}' : day;
}

bool centerReceipt(RevenueRow row) => row['extraRevenueScope'] == 'center';

// A name on a centre receipt is a label, never a key to a clinical file.
String revenuePatient(RevenueRow row) {
  for (final field in ['extraRevenuePatientName', 'name', 'patient_name']) {
    final text = '${row[field] ?? ''}'.trim();
    if (text.isNotEmpty && text != 'null') return text;
  }
  return '';
}

String revenueClinic(RevenueRow row) {
  if (centerReceipt(row)) return '';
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
  final bool enabled, pharmacy, analysis, archived;
  String get group => pharmacy
      ? 'pharmacy'
      : (id == triRevenueId || analysis)
      ? 'analysis'
      : 'imaging';
  RevenueType status(bool active, {bool remove = false}) => RevenueType(
    id,
    name,
    price,
    active,
    pharmacy: pharmacy,
    analysis: analysis,
    archived: remove,
  );
  const RevenueType(
    this.id,
    this.name,
    this.price,
    this.enabled, {
    this.pharmacy = false,
    this.analysis = false,
    this.archived = false,
  });

  RevenueRow toJson() => {
    'name': name,
    'price': price,
    'enabled': enabled,
    if (pharmacy) 'kind': 'pharmacy',
    if (analysis) 'kind': 'analysis',
    if (archived) 'archived': true,
  };
}

Map<String, RevenueType> revenueTypes(RevenueRow cfg) {
  final raw = cfg[revenueTypesKey];
  final out = {
    if (!triArchived(cfg))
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
      if (value['archived'] == true) continue;
      final name = '${value['name'] ?? ''}'.trim();
      if (name.isNotEmpty) {
        out[id] = RevenueType(
          id,
          name,
          jsNumOr0(value['price']),
          value['enabled'] == true,
          pharmacy: value['kind'] == 'pharmacy',
          analysis: value['kind'] == 'analysis',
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
  if (type.pharmacy && type.price <= 0) return 'أدخل سعر بيع الوحدة';
  if (!isLedgerAmount(type.price) || type.price < 0) return moneyInputError;
  return null;
}

RevenueRow withRevenueType(RevenueRow cfg, RevenueType type) {
  if (type.id == triRevenueId) {
    return {
      ...cfg,
      kTriAnalysesCfgKey: {
        ...triCfgWrite(
          cfg,
          price: type.price,
          enabled: type.enabled && !type.archived,
          repeatMonths: triRepeatMonths(cfg),
          today: getCurrentDate(),
        ),
        'archived': type.archived,
      },
    };
  }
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
  String patientName = '',
  int quantity = 1,
  required String payment,
  required String note,
  String? createdBy,
}) {
  if (amount <= 0 ||
      !isLedgerAmount(amount) ||
      !{'كاش', 'تحويل'}.contains(payment) ||
      day.length != 10 ||
      DateTime.tryParse(day)?.toIso8601String().substring(0, 10) != day) {
    throw ArgumentError('بيانات الإيراد غير صالحة');
  }
  final total = type.pharmacy ? saleTotal(amount, quantity) : amount;
  if (total == null || (!type.pharmacy && quantity != 1)) {
    throw ArgumentError('راجع الكمية وسعر الوحدة');
  }
  final same = original != null && revenueId(original) == type.id;
  if ((original != null && pharmacyReceipt(original) != type.pharmacy) ||
      (!type.enabled && !same) ||
      (original != null &&
          jsTruthy(original['analysisOf']) &&
          (!same || day != revenueDay(original)))) {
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
    if (original == null) ...{
      'clinic': '',
      'clinic_id': '',
      'extraRevenueScope': 'center',
      'createdAt': jsNow(),
    },
    if (original == null || centerReceipt(original))
      'extraRevenuePatientName': patientName.trim(),
    'isAnalysis': 1,
    'payment': payment,
    'amount': total,
    if (!type.pharmacy && !same) 'extraRevenueKind': type.group,
    if (type.pharmacy) ...{
      'extraRevenueKind': 'pharmacy',
      'extraRevenueQuantity': quantity,
      'extraRevenueUnitPrice': amount,
    },
    'analysisName': label,
    'extraRevenueTypeId': type.id,
    'extraRevenueNote': note.trim(),
    if (!same) 'service': type.id == triRevenueId ? 'تحاليل' : label,
    '_activityAt': jsNow(),
  };
}
