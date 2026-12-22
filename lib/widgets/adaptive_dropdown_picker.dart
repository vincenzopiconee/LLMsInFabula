import 'package:flutter/material.dart';

/// Compact numeric dropdown picker whose button width adapts smoothly to the
/// currently selected value:
/// - Single-digit values (e.g. `4`..`9`) stay compact (`singleDigitWidth`).
/// - Two-digit values (e.g. `10`..`30`) expand (`multiDigitWidth`) so digits
///   always remain on a single horizontal line without wrapping.
/// - The open popup menu uses `menuWidth` so all options (including 2-digit
///   numbers) stay cleanly on one line even when opened from a single-digit state.
class AdaptiveNumberPicker extends StatelessWidget {
  final int value;
  final List<int> options;
  final ValueChanged<int?> onChanged;
  final double singleDigitWidth;
  final double multiDigitWidth;
  final double menuWidth;
  final double height;
  final Duration animationDuration;
  final Color iconColor;

  const AdaptiveNumberPicker({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.singleDigitWidth = 56,
    this.multiDigitWidth = 78,
    this.menuWidth = 84,
    this.height = 44,
    this.animationDuration = const Duration(milliseconds: 150),
    this.iconColor = Colors.black,
  });

  /// Returns the target button width for [value] so single-digit selections
  /// remain compact while multi-digit numbers expand cleanly.
  static double widthForValue(
    int value, {
    double singleDigitWidth = 56,
    double multiDigitWidth = 78,
  }) {
    final int charCount = value.toString().length;
    if (charCount <= 1) return singleDigitWidth;
    return multiDigitWidth + (charCount - 2) * 14.0;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textStyle = theme.textTheme.bodyLarge?.copyWith(
      color: theme.colorScheme.onSecondary,
      fontSize: 16,
      fontWeight: FontWeight.bold,
    );

    final double targetWidth = widthForValue(
      value,
      singleDigitWidth: singleDigitWidth,
      multiDigitWidth: multiDigitWidth,
    );

    return AnimatedContainer(
      duration: animationDuration,
      curve: Curves.easeOutCubic,
      width: targetWidth,
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: value,
          isExpanded: true,
          menuWidth: menuWidth,
          icon: Icon(Icons.arrow_drop_down, color: iconColor),
          dropdownColor: theme.colorScheme.surface,
          style: textStyle,
          onChanged: onChanged,
          selectedItemBuilder: (BuildContext context) {
            return options.map<Widget>((int itemValue) {
              return Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.center,
                  child: Text(
                    itemValue.toString(),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.visible,
                    style: textStyle,
                  ),
                ),
              );
            }).toList();
          },
          items: options.map<DropdownMenuItem<int>>((int itemValue) {
            return DropdownMenuItem<int>(
              value: itemValue,
              alignment: Alignment.center,
              child: Text(
                itemValue.toString(),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.visible,
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}
