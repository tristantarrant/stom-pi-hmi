import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Number of program-change slots shown in the pedalboard pane — the five
/// pedals of the MIDI footswitch.
const int programSlotCount = 5;

/// Accent colour of each slot, in number order: orange, green, blue, red,
/// silver. A selected box uses its colour for the border and background tint;
/// the box number is always drawn in it, so the five slots stay recognisable
/// even when none of them is the loaded pedalboard.
const List<Color> programSlotColors = [
  Colors.orange,
  Colors.green,
  Colors.blue,
  Colors.red,
  Color(0xFFC0C0C0), // silver
];

/// 0-based start of the block of [programSlotCount] pedalboard positions that
/// contains [index].
///
/// Blocks are aligned to multiples of five, so position 3 (1-based) shows
/// positions 1–5 and position 7 shows 6–10. That mirrors a footswitch whose
/// buttons send PC 1–5 and whose bank up/down sends 6–10, 11–15, …
int programBlockStart(int index) {
  final clamped = index < 0 ? 0 : index;
  return (clamped ~/ programSlotCount) * programSlotCount;
}

/// The pedalboard positions of the block that contains [index].
List<int> programBlockPositions(int index) {
  final start = programBlockStart(index);
  return [for (var i = 0; i < programSlotCount; i++) start + i];
}

/// The five numbered program boxes at the bottom of the pedalboard pane.
///
/// Box numbers are always 1–5; only the pedalboard names change when the
/// selected board moves to another block. An empty slot (the bank has fewer
/// boards than the block) keeps its number but shows no name.
class ProgramSlots extends StatelessWidget {
  const ProgramSlots({
    super.key,
    required this.names,
    this.selected = 0,
    this.onSelect,
  });

  /// Pedalboard names for the five slots, in number order; null (or a short
  /// list) leaves that slot empty.
  final List<String?> names;

  /// Slot (0–4) of the pedalboard that is currently loaded, or -1.
  final int selected;

  /// Called with the slot index when a box is tapped.
  final ValueChanged<int>? onSelect;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final slotWidth = constraints.maxWidth / programSlotCount;
        // Keep the boxes square-ish: the lower half of a 60% pane is much
        // taller than a slot is wide, so the side is capped by the width (with
        // 3 px of padding per side and a little slack) and the row is centred.
        final side =
            math.min(slotWidth - 6.5, constraints.maxHeight).clamp(1.0, 400.0);
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var slot = 0; slot < programSlotCount; slot++)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: SizedBox(
                  width: side,
                  height: side,
                  child: _buildSlot(slot, side),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildSlot(int slot, double side) {
    final isSelected = slot == selected;
    final name = slot < names.length ? names[slot] : null;
    final accent = programSlotColors[slot % programSlotColors.length];
    final numberSize = (side * 0.28).clamp(12.0, 32.0);
    final nameSize = (side * 0.13).clamp(7.0, 13.0);
    final nameLines = side >= 110 ? 3 : 2;
    // Tiny boxes (which do not occur in the real layouts) drop the name rather
    // than overflowing; the smaller padding/gap keeps the number centred.
    final showName = side >= 56;
    final verticalPadding = (side * 0.08).clamp(2.0, 6.0);
    final gap = (side * 0.07).clamp(2.0, 6.0);
    return GestureDetector(
      onTap: onSelect == null ? null : () => onSelect!(slot),
      child: Container(
        key: ValueKey('program-slot-$slot'),
        padding: EdgeInsets.symmetric(horizontal: 4, vertical: verticalPadding),
        decoration: BoxDecoration(
          color: isSelected
              ? accent.withValues(alpha: 0.22)
              : Colors.black.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? accent : Colors.white24,
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${slot + 1}',
                style: TextStyle(
                  color: accent,
                  fontSize: numberSize,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                  height: 1.0,
                ),
              ),
              if (showName && name != null && name.isNotEmpty) ...[
                SizedBox(height: gap),
                Text(
                  name,
                  textAlign: TextAlign.center,
                  maxLines: nameLines,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isSelected ? Colors.white : Colors.white70,
                    fontSize: nameSize,
                    height: 1.15,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
