import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin;

/// Only load the IANA catalog after an owner requests it.
class ClinicCloseZones extends ConsumerStatefulWidget {
  const ClinicCloseZones({super.key});

  @override
  ConsumerState<ClinicCloseZones> createState() => _ClinicCloseZonesState();
}

class _ClinicCloseZonesState extends ConsumerState<ClinicCloseZones> {
  late final int _epoch = ref.read(accountEpochProvider);
  String? _owner;
  List<String> _options = [];
  Map<String, String> _zones = {};
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load([String? key, String? zone]) async {
    if (_busy || !_authorized || (zone != null && ref.read(subscriptionReadOnlyProvider))) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final result = await ref
          .read(moneyCloseTransportProvider)!
          .clinicCloseSettings(clinicKey: key, zone: zone, owner: _owner);
      if (!mounted || !_authorized) return;
      _owner = result.owner;
      _options = result.options;
      _zones = result.zones;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _authorized =>
      ref.read(accountEpochProvider) == _epoch &&
      ref.read(clinicAccountsVisibleProvider) &&
      (ref.read(currentStaffProvider) == null ||
          staffIsAdmin(ref.read(currentStaffProvider)));

  Future<void> _choose(String key) async {
    final selected = await showDialog<String>(
      context: context,
      builder: (d) {
        var query = '';
        return StatefulBuilder(
          builder: (_, update) {
            final matches = _options
                .where((z) => z.toLowerCase().contains(query))
                .toList();
            return AlertDialog(
              title: Text(key == '*' ? 'توقيت المركز' : key.substring(2)),
              content: SizedBox(
                width: 400,
                height: 380,
                child: Column(
                  children: [
                    TextField(
                      decoration: const InputDecoration(
                        hintText: 'ابحث باسم المدينة مثل Tripoli',
                      ),
                      onChanged: (v) =>
                          update(() => query = v.toLowerCase().trim()),
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: matches.length + 1,
                        itemBuilder: (_, i) => ListTile(
                          title: Text(
                            i == 0
                                ? (key == '*'
                                      ? 'الافتراضي · Africa/Tripoli'
                                      : 'اتباع المركز')
                                : matches[i - 1],
                          ),
                          onTap: () =>
                              Navigator.pop(d, i == 0 ? '' : matches[i - 1]),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    if (!mounted || selected == null || !_authorized) return;
    await _load(key, selected.isEmpty ? null : selected);
  }

  @override
  Widget build(BuildContext context) {
    final allowed =
        ref.watch(accountEpochProvider) == _epoch &&
        ref.watch(clinicAccountsVisibleProvider) &&
        (ref.watch(currentStaffProvider) == null ||
            staffIsAdmin(ref.watch(currentStaffProvider)));
    final keys = {
      '*',
      if (allowed) ...ref.watch(clinicsProvider).map((s) => 'c:$s'),
      ..._zones.keys,
    };
    return AlertDialog(
      title: const Text('توقيت إغلاق العيادات'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!allowed)
                const Text('تغيّرت الجلسة')
              else ...[
                const Text(
                  'تُحفظ لقطة العيادة في اليوم الخامس من الشهر عند الثالثة صباحًا بالتوقيت المحلي. يعتمد المركز الحساب الموحّد بعد آخر موعد، بما فيه توقيت المركز. لا تتغير الأشهر المعتمدة.',
                ),
                if (_busy) const LinearProgressIndicator(),
                if (_failed)
                  TextButton(
                    onPressed: _busy ? null : () => _load(),
                    child: const Text('تعذّر التحقق · إعادة القراءة'),
                  ),
                if (_owner != null)
                  for (final key in keys)
                    ListTile(
                      title: Text(key == '*' ? 'المركز' : key.substring(2)),
                      subtitle: Text(
                        _zones[key] ?? _zones['*'] ?? 'Africa/Tripoli',
                        textDirection: TextDirection.ltr,
                      ),
                      onTap: _busy || ref.watch(subscriptionReadOnlyProvider) ? null : () => _choose(key),
                    ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إغلاق'),
        ),
      ],
    );
  }
}
