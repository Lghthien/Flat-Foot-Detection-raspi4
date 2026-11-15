import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Small rounded badge showing whether the Pi camera is ready.
class StatusPill extends StatelessWidget {
  final bool isConnected;
  final String? label;

  const StatusPill({super.key, required this.isConnected, this.label});

  @override
  Widget build(BuildContext context) {
    final color = isConnected ? AppColors.greenDark : AppColors.danger;
    final background = isConnected ? AppColors.mint : AppColors.dangerBg;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label ?? (isConnected ? 'Camera ready' : 'Offline'),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
