import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'apk_screen.dart';
import 'attendance_screen.dart';
import 'dashboard_screen.dart';
import 'employees_screen.dart';
import 'holidays_screen.dart';
import 'reports_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  int _index = 0;

  static const _titles = [
    'Dashboard',
    'Employees',
    'Attendance',
    'Holidays & Leave',
    'Reports',
    'Employee APK & Settings',
  ];

  static const _pages = [
    DashboardScreen(),
    EmployeesScreen(),
    AttendanceScreen(),
    HolidaysScreen(),
    ReportsScreen(),
    ApkSettingsScreen(),
  ];

  static const _destinations = [
    NavigationDestination(icon: Icon(Icons.dashboard), label: 'Home'),
    NavigationDestination(icon: Icon(Icons.people), label: 'Staff'),
    NavigationDestination(icon: Icon(Icons.fact_check), label: 'Attend.'),
    NavigationDestination(icon: Icon(Icons.event), label: 'Leave'),
    NavigationDestination(icon: Icon(Icons.assessment), label: 'Reports'),
    NavigationDestination(icon: Icon(Icons.android), label: 'APK'),
  ];

  static const _railDestinations = [
    NavigationRailDestination(
        icon: Icon(Icons.dashboard), label: Text('Home')),
    NavigationRailDestination(icon: Icon(Icons.people), label: Text('Staff')),
    NavigationRailDestination(
        icon: Icon(Icons.fact_check), label: Text('Attend.')),
    NavigationRailDestination(icon: Icon(Icons.event), label: Text('Leave')),
    NavigationRailDestination(
        icon: Icon(Icons.assessment), label: Text('Reports')),
    NavigationRailDestination(icon: Icon(Icons.android), label: Text('APK')),
  ];

  @override
  Widget build(BuildContext context) {
    // Responsive shell: phones use the bottom NavigationBar; tablets and
    // larger screens (width >= 840) get a side NavigationRail instead.
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 840;
        return Scaffold(
          appBar: AppBar(
            title: Text('ADDENDANCE Admin — ${_titles[_index]}'),
            actions: [
              IconButton(
                icon: const Icon(Icons.logout),
                tooltip: 'Logout',
                onPressed: () async {
                  await SupabaseService.client.auth.signOut();
                },
              ),
            ],
          ),
          body: wide
              ? Row(
                  children: [
                    NavigationRail(
                      selectedIndex: _index,
                      onDestinationSelected: (i) =>
                          setState(() => _index = i),
                      labelType: NavigationRailLabelType.all,
                      destinations: _railDestinations,
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: IndexedStack(index: _index, children: _pages),
                    ),
                  ],
                )
              : IndexedStack(index: _index, children: _pages),
          bottomNavigationBar: wide
              ? null
              : NavigationBar(
                  selectedIndex: _index,
                  onDestinationSelected: (i) => setState(() => _index = i),
                  destinations: _destinations,
                ),
        );
      },
    );
  }
}
