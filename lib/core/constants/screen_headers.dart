import 'package:flutter/material.dart';
import 'package:habitik/core/theme/theme.dart';

/// 3. Cabecera general de las otras pantallas (usada por ScreenShell)
Widget buildScreenHeader({
  required BuildContext context,
  required String titulo,
  String? subtitulo,
  Widget? customTitle,
  Widget? headerLeft,
  Widget? leadingWidget,
  List<Widget>? headerActions,
  bool showBackButton = false,
  EdgeInsetsGeometry padding = const EdgeInsets.fromLTRB(20, 16, 20, 12),
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final actions = headerActions ?? const <Widget>[];
  final stackActions =
      actions.isNotEmpty &&
      (MediaQuery.sizeOf(context).width < 360 ||
          MediaQuery.textScalerOf(context).scale(14) >= 21);
  final heading = Row(
    children: [
      if (headerLeft != null) ...[
        headerLeft,
        const SizedBox(width: 12),
      ] else if (showBackButton && Navigator.canPop(context)) ...[
        IconButton(
          tooltip: 'Volver',
          style: IconButton.styleFrom(
            fixedSize: const Size.square(48),
            padding: EdgeInsets.zero,
          ),
          onPressed: () => Navigator.pop(context),
          icon: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withAlpha(25)
                  : Colors.white.withAlpha(50),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.arrow_back, color: Colors.white, size: 18),
          ),
        ),
        const SizedBox(width: 12),
      ],
      if (leadingWidget != null) ...[leadingWidget, const SizedBox(width: 14)],
      Expanded(
        child:
            customTitle ??
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (subtitulo != null)
                  Text(
                    subtitulo,
                    style: TextStyle(
                      color: isDark
                          ? HabitikColors.green300
                          : const Color(0xFFE0F8EF),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                Text(
                  titulo,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
      ),
      if (!stackActions) ...actions,
    ],
  );
  return Padding(
    padding: padding,
    child: stackActions
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              heading,
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.end,
                runSpacing: 8,
                children: actions,
              ),
            ],
          )
        : heading,
  );
}
