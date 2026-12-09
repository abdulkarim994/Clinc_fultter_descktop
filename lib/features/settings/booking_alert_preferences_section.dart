import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/theme/phone_glass_theme.dart';

/// Owner-managed automatic push delivery for newly created bookings.
class BookingAlertPreferencesSection extends ConsumerStatefulWidget {
  const BookingAlertPreferencesSection({super.key});

  @override
  ConsumerState<BookingAlertPreferencesSection> createState() =>
      _BookingAlertPreferencesSectionState();
}

class _BookingAlertPreferencesSectionState
    extends ConsumerState<BookingAlertPreferencesSection> {
  bool? _enabled;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final repository = ref.read(bookingAlertsRepositoryProvider);
    if (repository == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'خدمة التنبيهات غير متاحة حالياً';
        });
      }
      return;
    }
    try {
      final enabled = await repository.getAutoSendEnabled();
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'تعذّر تحميل إعداد التنبيه. تحقق من الاتصال ثم أعد المحاولة.';
      });
    }
  }

  Future<void> _setEnabled(bool value) async {
    final repository = ref.read(bookingAlertsRepositoryProvider);
    if (repository == null || _saving) return;
    final previous = _enabled;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await repository.setAutoSendEnabled(value);
      if (!mounted) return;
      setState(() {
        _enabled = value;
        _saving = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _enabled = previous;
        _saving = false;
        _error = 'تعذّر حفظ الإعداد. لم يتغير وضع التنبيه.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = GlassColors.of(context);
    final enabled = _enabled;
    return Container(
      key: const Key('booking-alert-preferences'),
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 5),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: colors.surface2,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.notifications_active_rounded,
                size: 19,
                color: colors.brand600,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'تنبيه حجوزات العيادات',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: colors.ink,
                  ),
                ),
              ),
              if (_loading || _saving)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (enabled != null)
                Switch.adaptive(
                  key: const Key('booking-alert-auto-send-switch'),
                  value: enabled,
                  onChanged: _setEnabled,
                ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            'إرسال تنبيه تلقائي إلى حساب العيادة عند إضافة حجز جديد.',
            style: TextStyle(fontSize: 11.5, color: colors.mut2, height: 1.45),
          ),
          if (_error != null) ...[
            const SizedBox(height: 7),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _error!,
                    style: TextStyle(fontSize: 11, color: colors.red),
                  ),
                ),
                if (!_loading && !_saving)
                  TextButton(
                    key: const Key('booking-alert-preferences-retry'),
                    onPressed: () {
                      setState(() => _loading = true);
                      _load();
                    },
                    child: const Text('إعادة'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
