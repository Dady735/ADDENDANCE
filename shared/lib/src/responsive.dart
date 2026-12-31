import 'package:flutter/widgets.dart';

/// Responsive layout helpers shared by the Admin and Employee apps.
///
/// Breakpoints (logical pixels):
///  - compact:  width < 600 — phones in portrait
///  - medium:   600–1023    — large phones landscape / small tablets
///  - expanded: width >= 1024 — tablets landscape, foldables, large screens
///
/// On compact screens content simply uses the full width; on larger
/// screens [ResponsiveCenter] caps the content width so forms and lists
/// stay readable instead of stretching edge-to-edge.
class Responsive {
  Responsive._();

  static const double mediumBreakpoint = 600;
  static const double expandedBreakpoint = 1024;

  static double widthOf(BuildContext context) =>
      MediaQuery.sizeOf(context).width;

  static bool isCompact(BuildContext context) =>
      widthOf(context) < mediumBreakpoint;

  static bool isMedium(BuildContext context) {
    final w = widthOf(context);
    return w >= mediumBreakpoint && w < expandedBreakpoint;
  }

  static bool isExpanded(BuildContext context) =>
      widthOf(context) >= expandedBreakpoint;

  /// Column count for dashboard stat-card grids.
  static int statColumns(BuildContext context) {
    final w = widthOf(context);
    if (w >= expandedBreakpoint) return 4;
    if (w >= mediumBreakpoint) return 3;
    return 2;
  }

  /// Max content width for centered form layouts (login, manual entry).
  static const double formMaxWidth = 520;

  /// Max content width for scrolling list/content screens.
  static const double contentMaxWidth = 980;
}

extension ResponsiveContext on BuildContext {
  bool get isCompact => Responsive.isCompact(this);
  bool get isExpanded => Responsive.isExpanded(this);
  double get screenWidth => Responsive.widthOf(this);
}

/// Centers [child] horizontally and caps its width at [maxWidth].
/// On phones (width <= maxWidth) the child keeps the full available
/// width, so nothing changes; on tablets/desktop the layout gets a
/// comfortable reading column instead of stretching edge-to-edge.
class ResponsiveCenter extends StatelessWidget {
  final Widget child;
  final double maxWidth;

  const ResponsiveCenter({
    super.key,
    required this.child,
    this.maxWidth = Responsive.contentMaxWidth,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}

/// Width-constraint wrapper for dialog content: like a fixed `SizedBox`
/// width but capped by the available screen width, so dialogs never
/// overflow on narrow phones.
class ResponsiveDialogContent extends StatelessWidget {
  final Widget child;
  final double maxWidth;

  const ResponsiveDialogContent({
    super.key,
    required this.child,
    this.maxWidth = 440,
  });

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    );
  }
}
