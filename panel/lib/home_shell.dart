/// صدفة اللوحة — شريط تنقّل سفلي بين أقسامها (يتسع للمراحل القادمة:
/// الأكواد، الخطط، السجل). IndexedStack يحفظ حالة كل شاشة عند التنقل.
library;

import 'dart:async';
import 'package:flutter/material.dart';
import 'login_screen.dart';

import 'admin_api.dart';
import 'audit_screen.dart';
import 'brand.dart';
import 'codes_screen.dart';
import 'dashboard_screen.dart';
import 'plans_screen.dart';
import 'settings_screen.dart';
import 'storage_screen.dart';
import 'users_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.api});
  final AdminApi api;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  bool _authorized = false;
  final _opened = <int>{0};

  StreamSubscription<String?>? _session;
  @override
  void initState() {
    super.initState();
    final api = widget.api;
    if (api is SupabaseAdminApi) {
      final original = api.actor;
      _session = api.sessionActors.listen(
        (actor) {
          if (!mounted || actor == original || api.actor == original) return;
          _setAccess(false);
          Navigator.of(context).pushAndRemoveUntil(
            MaterialPageRoute(builder: (_) => LoginScreen(api: api)),
            (_) => false,
          );
        },
        onError: (Object _) {
          // An offline refresh is not a sign-out.
        },
      );
    }
  }

  @override
  void dispose() {
    _session?.cancel();
    super.dispose();
  }

  void _setAccess(bool allowed) {
    if (!mounted || _authorized == allowed) return;
    setState(() {
      _authorized = allowed;
      if (!allowed) {
        _index = 0;
        _opened.removeWhere((i) => i != 0);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          DashboardScreen(api: widget.api, onAccess: _setAccess),
          _opened.contains(1)
              ? UsersScreen(api: widget.api)
              : const SizedBox.shrink(),
          _opened.contains(2)
              ? StorageScreen(api: widget.api)
              : const SizedBox.shrink(),
          _opened.contains(3)
              ? CodesScreen(api: widget.api)
              : const SizedBox.shrink(),
          _opened.contains(4)
              ? PlansScreen(api: widget.api)
              : const SizedBox.shrink(),
          _opened.contains(5)
              ? AuditScreen(api: widget.api)
              : const SizedBox.shrink(),
          _opened.contains(6)
              ? SettingsScreen(api: widget.api)
              : const SizedBox.shrink(),
        ],
      ),
      bottomNavigationBar: !_authorized
          ? null
          : NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: (i) => setState(() {
                _opened.add(i);
                _index = i;
              }),
              backgroundColor: Colors.white,
              indicatorColor: Brand.brand.withValues(alpha: .12),
              // ستة تبويبات: التسمية للمختار وحده كي لا تتزاحم على الشاشات الضيقة.
              labelBehavior:
                  NavigationDestinationLabelBehavior.onlyShowSelected,
              destinations: const [
                NavigationDestination(
                  key: Key('nav-dashboard'),
                  icon: Icon(Icons.dashboard_outlined),
                  selectedIcon: Icon(
                    Icons.dashboard_rounded,
                    color: Brand.brand700,
                  ),
                  label: 'اللوحة',
                ),
                NavigationDestination(
                  key: Key('nav-users'),
                  icon: Icon(Icons.people_alt_outlined),
                  selectedIcon: Icon(
                    Icons.people_alt_rounded,
                    color: Brand.brand700,
                  ),
                  label: 'المستخدمون',
                ),
                NavigationDestination(
                  key: Key('nav-storage'),
                  icon: Icon(Icons.sd_storage_outlined),
                  selectedIcon: Icon(
                    Icons.sd_storage_rounded,
                    color: Brand.brand700,
                  ),
                  label: 'التخزين',
                ),
                NavigationDestination(
                  key: Key('nav-codes'),
                  icon: Icon(Icons.vpn_key_outlined),
                  selectedIcon: Icon(
                    Icons.vpn_key_rounded,
                    color: Brand.brand700,
                  ),
                  label: 'الأكواد',
                ),
                NavigationDestination(
                  key: Key('nav-plans'),
                  icon: Icon(Icons.workspace_premium_outlined),
                  selectedIcon: Icon(
                    Icons.workspace_premium_rounded,
                    color: Brand.brand700,
                  ),
                  label: 'الخطط',
                ),
                NavigationDestination(
                  key: Key('nav-audit'),
                  icon: Icon(Icons.receipt_long_outlined),
                  selectedIcon: Icon(
                    Icons.receipt_long_rounded,
                    color: Brand.brand700,
                  ),
                  label: 'السجل',
                ),
                NavigationDestination(
                  key: Key('nav-settings'),
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(
                    Icons.settings_rounded,
                    color: Brand.brand700,
                  ),
                  label: 'الإعدادات',
                ),
              ],
            ),
    );
  }
}
