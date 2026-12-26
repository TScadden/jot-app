import 'package:flutter/material.dart';

import '../../theme/notel_colors.dart';
import '../connections/tracker_setup_button.dart';

/// Connected Apps tile grid (Dec 26, 2026 — founder direction: "change
/// it to tiles and icons").
///
/// The page used to be a stack of full-width text cards: every state's
/// copy, body and button sat inline, so the screen read as a wall of
/// paragraphs and the onboarding health sources were nowhere on it.
/// The tiles are the new chrome ONLY — each one shows an icon, a name
/// and a one-line status, and tapping it opens a sheet holding the
/// SAME copy and the SAME action buttons (and the same widget keys)
/// the page carried before. No ruling-governed string is reworded
/// here; it is moved behind a tap.
enum ConnectedTileState { neutral, good, warn, bad }

Color _statusColor(ConnectedTileState state) => switch (state) {
  ConnectedTileState.good => NotelColors.success,
  ConnectedTileState.warn => NotelColors.warning,
  ConnectedTileState.bad => NotelColors.error,
  ConnectedTileState.neutral => NotelColors.textSecondary,
};

/// One square tile: icon, name, status line with its dot.
class ConnectedAppTile extends StatelessWidget {
  const ConnectedAppTile({
    super.key,
    required this.icon,
    required this.name,
    required this.status,
    this.state = ConnectedTileState.neutral,
    this.onTap,
    this.busy = false,
  });

  final Widget icon;
  final String name;
  final String status;
  final ConnectedTileState state;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(state);
    return Material(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          constraints: const BoxConstraints(minHeight: 104),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: NotelColors.cardBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  ConnectedAppIcon(child: icon),
                  const Spacer(),
                  if (busy)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: NotelColors.primary,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: TextStyle(
                      color: NotelColors.textPrimary,
                      fontSize: 13.5,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          status,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: color, fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A full-width tile for entries that carry a longer line (the
/// background-sync row, the AI row, Sharing).
class ConnectedAppWideTile extends StatelessWidget {
  const ConnectedAppWideTile({
    super.key,
    required this.icon,
    required this.name,
    required this.status,
    this.state = ConnectedTileState.neutral,
    this.onTap,
  });

  final Widget icon;
  final String name;
  final String status;
  final ConnectedTileState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final color = _statusColor(state);
    return Material(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: NotelColors.cardBorder),
          ),
          child: Row(
            children: [
              icon,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status,
                      style: TextStyle(color: color, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                color: NotelColors.textSecondary,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The rounded 38px icon plate every tile uses.
class ConnectedAppIcon extends StatelessWidget {
  const ConnectedAppIcon({super.key, required this.child, this.background});

  final Widget child;
  final Color? background;

  @override
  Widget build(BuildContext context) => Container(
    width: 38,
    height: 38,
    decoration: BoxDecoration(
      color: background ?? NotelColors.surfaceHigh,
      borderRadius: BorderRadius.circular(11),
    ),
    clipBehavior: Clip.antiAlias,
    alignment: Alignment.center,
    child: child,
  );
}

/// Brand artwork for a health source, falling back to a glyph where
/// the repo carries no authorized artwork for that provider.
Widget healthSourceIcon(HealthPickerSource source, {required bool isIOS}) {
  final asset = switch (source) {
    HealthPickerSource.phone => isIOS ? 'apple_health' : 'health_connect',
    HealthPickerSource.oura => 'oura',
    HealthPickerSource.googleHealth => 'google_health',
    HealthPickerSource.garmin => 'garmin_connect',
    HealthPickerSource.galaxy => 'samsung_health',
    HealthPickerSource.withings => null,
  };
  if (asset == null) {
    return Icon(
      Icons.monitor_weight_outlined,
      size: 22,
      color: NotelColors.textSecondary,
    );
  }
  return Image.asset(
    'assets/health_providers/$asset.png',
    width: 38,
    height: 38,
    excludeFromSemantics: true,
    errorBuilder: (_, _, _) => Icon(
      Icons.monitor_heart_outlined,
      size: 22,
      color: NotelColors.textSecondary,
    ),
  );
}

/// The three AI marks, overlapped, for the AI Apps tile (founder
/// direction, Dec 26, 2026: "show 3 AIs. Chat, Claude, and muse icons
/// stacked"). Muse has no brand artwork in the repo yet, so it renders
/// as its lettermark on the Tabs purple until artwork lands.
class AiAppsStack extends StatelessWidget {
  const AiAppsStack({super.key});

  @override
  Widget build(BuildContext context) {
    Widget avatar(Widget child, Color background) => Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: background,
        shape: BoxShape.circle,
        border: Border.all(color: NotelColors.surface, width: 2),
      ),
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      child: child,
    );
    Widget mark(String asset, Color background) => avatar(
      Image.asset(
        'assets/ai_providers/$asset.png',
        width: 34,
        height: 34,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      ),
      background,
    );
    return SizedBox(
      width: 34 + 24 + 24,
      height: 34,
      child: Stack(
        children: [
          Positioned(left: 0, child: mark('chatgpt', Colors.black)),
          Positioned(left: 24, child: mark('claude', const Color(0xFFD97757))),
          Positioned(
            left: 48,
            child: avatar(
              const Text(
                'M',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              NotelColors.primary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Two-column tile grid. Rows size to their tallest tile.
class ConnectedAppGrid extends StatelessWidget {
  const ConnectedAppGrid({super.key, required this.tiles});

  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < tiles.length; i += 2) {
      final left = tiles[i];
      final right = i + 1 < tiles.length ? tiles[i + 1] : null;
      rows.add(
        Padding(
          padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: left),
                const SizedBox(width: 10),
                Expanded(child: right ?? const SizedBox.shrink()),
              ],
            ),
          ),
        ),
      );
    }
    return Column(children: rows);
  }
}
