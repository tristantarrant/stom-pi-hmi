import 'package:flutter/material.dart';

import 'backgrounds.dart';

/// Settings page. For now it only picks the pedalboard background; the page is
/// the natural home for future options.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.backgroundId,
    required this.onBackgroundSelected,
  });

  /// Id of the background currently in use (from [appBackgrounds]).
  final String backgroundId;

  /// Called when a background is tapped; the parent persists the choice.
  final ValueChanged<AppBackground> onBackgroundSelected;

  @override
  Widget build(BuildContext context) {
    final selected = backgroundForId(backgroundId);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Background', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Shown behind the pedalboards on Home and on the full page.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          Expanded(
            child: GridView.extent(
              maxCrossAxisExtent: 220,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 1.45,
              children: [
                for (final background in appBackgrounds)
                  _BackgroundCard(
                    background: background,
                    selected: background.id == selected.id,
                    onTap: () => onBackgroundSelected(background),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BackgroundCard extends StatelessWidget {
  const _BackgroundCard({
    required this.background,
    required this.selected,
    required this.onTap,
  });

  final AppBackground background;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black45,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('background-${background.id}'),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? Colors.orange : Colors.white24,
              width: selected ? 3 : 1,
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.asset(background.asset, fit: BoxFit.cover),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black87],
                    ),
                  ),
                  child: Text(
                    background.label,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
              ),
              if (selected)
                Positioned(
                  top: 8,
                  right: 8,
                  child: Icon(
                    Icons.check_circle,
                    key: ValueKey('background-selected-${background.id}'),
                    color: Colors.orange,
                    size: 22,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
