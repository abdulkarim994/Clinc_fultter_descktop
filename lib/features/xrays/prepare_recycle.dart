import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/widgets/app_toast.dart';
import '../staff/staff_session.dart' show currentStaffProvider;

/// A thumbnail can never stand in for a diagnostic original. Refuse a
/// destructive operation when a cloud-only original cannot be secured.
Future<bool> prepareRecycleImages(WidgetRef ref, Iterable<String> keys) async {
  final context = ref.context;
  final staff = ref.read(currentStaffProvider);
  final epoch = ref.read(accountEpochProvider);
  final store = ref.read(xrayStoreProvider);
  bool active() =>
      context.mounted &&
      ref.read(accountEpochProvider) == epoch &&
      identical(ref.read(currentStaffProvider), staff) &&
      identical(ref.read(xrayStoreProvider), store) &&
      !ref.read(subscriptionReadOnlyProvider);
  try {
    for (final key in keys.toSet()) {
      if (!active()) return false;
      final row = store.repos.xrays.getById(key);
      if (row == null) return false;
      if (store.fileBytes(key)?.isNotEmpty == true) continue;
      final remote = ref.read(r2ClientProvider);
      final bytes = await remote
          ?.fetchBytes('${row['file_key'] ?? key}', thumb: false)
          .timeout(const Duration(seconds: 25));
      if (!active() || row['_hlc'] != store.repos.xrays.getById(key)?['_hlc'])
        return false;
      if (bytes == null || bytes.isEmpty)
        throw StateError('original unavailable');
      store.writeFileBytes(key, bytes);
    }
    return active();
  } catch (_) {
    if (context.mounted)
      showAppToast(
        context,
        'لم يتم الحذف. تعذّر حفظ أصل الأشعة للاستعادة. تحقّق من الاتصال والمساحة.',
      );
    return false;
  }
}
