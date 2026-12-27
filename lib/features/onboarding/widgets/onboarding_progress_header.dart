import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:habitik/core/theme/theme.dart';
import 'package:habitik/core/services/session_service.dart';
import 'package:habitik/shared/widgets/modals/modals.dart';

class OnboardingProgressHeader extends StatelessWidget {
  final int currentStep;
  final int totalSteps;
  final VoidCallback onPrev;

  const OnboardingProgressHeader({
    super.key,
    required this.currentStep,
    required this.totalSteps,
    required this.onPrev,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (currentStep > 0) ...[
                IconButton(
                  tooltip: 'Volver al paso anterior',
                  style: IconButton.styleFrom(
                    fixedSize: const Size.square(48),
                    padding: EdgeInsets.zero,
                  ),
                  onPressed: onPrev,
                  icon: Container(
                    width: 26,
                    height: 26,
                    decoration: const BoxDecoration(
                      color: HabitikColors.whiteOverlay20,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.arrow_back_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ] else ...[
                Container(
                  width: 28,
                  height: 28,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.eco,
                    color: HabitikColors.green700,
                    size: 16,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              const Expanded(
                child: Text(
                  'Habitik',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () async {
                  final confirm = await HabitikConfirmDialog.show(
                    context,
                    title: 'Cerrar Sesión',
                    description:
                        '¿Estás seguro que deseas salir? Volverás a la pantalla de inicio de sesión.',
                    confirmLabel: 'SALIR',
                    cancelLabel: 'CANCELAR',
                    icon: Icons.logout_rounded,
                    isDestructive: true,
                  );
                  if (confirm == true) {
                    if (context.mounted) {
                      Navigator.of(context).popUntil((route) => route.isFirst);
                    }
                    await SessionService().clearSession();
                  }
                },
                style: TextButton.styleFrom(
                  minimumSize: const Size.square(48),
                  textStyle: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                  foregroundColor: Colors.white,
                  backgroundColor: HabitikColors.green900,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.3),
                    ),
                  ),
                ),
                icon: const Icon(Icons.logout, size: 14),
                label: const Text('Salir'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  'Paso ${currentStep + 1} de $totalSteps',
                  style: const TextStyle(
                    color: Color(0xFFE0F8EF),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${((currentStep + 1) / totalSteps * 100).round()}%',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Stack(
            children: [
              Container(
                height: 8,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: HabitikColors.green600,
                  borderRadius: HabitikRadius.xs_,
                ),
              ),
              LayoutBuilder(
                builder: (ctx, cons) => AnimatedContainer(
                  duration: 400.ms,
                  curve: Curves.easeOut,
                  height: 8,
                  width: cons.maxWidth * ((currentStep + 1) / totalSteps),
                  decoration: BoxDecoration(
                    gradient: HabitikColors.xpGold,
                    borderRadius: HabitikRadius.xs_,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
