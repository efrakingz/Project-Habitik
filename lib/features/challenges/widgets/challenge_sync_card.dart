import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:habitik/core/services/session_service.dart';
import 'package:habitik/shared/widgets/icons/game_icons.dart';
import '../services/challenge_sync_service.dart';

/// Componente visual reutilizable para mostrar los estados de sincronización
/// de minijuegos con manejo seguro de desconexión y resultados inciertos.
class ChallengeSyncCard extends StatefulWidget {
  final ChallengeSyncResult syncResult;
  final bool isSubmitting;
  final VoidCallback onRetry;
  final VoidCallback onSafeExit;
  final VoidCallback? onExitWithoutSaving;
  final String? uncertainMessage;

  const ChallengeSyncCard({
    super.key,
    required this.syncResult,
    required this.isSubmitting,
    required this.onRetry,
    required this.onSafeExit,
    this.onExitWithoutSaving,
    this.uncertainMessage,
  });

  @override
  State<ChallengeSyncCard> createState() => _ChallengeSyncCardState();
}

class _ChallengeSyncCardState extends State<ChallengeSyncCard> {
  bool _isCheckingProfile = false;
  String? _profileCheckFeedback;

  Future<void> _checkProfile() async {
    if (_isCheckingProfile) return;
    setState(() {
      _isCheckingProfile = true;
      _profileCheckFeedback = null;
    });

    try {
      final updatedUser = await SessionService().refreshUserProfile();
      if (!mounted) return;
      setState(() {
        if (updatedUser != null) {
          _profileCheckFeedback =
              'Saldos oficiales del servidor sincronizados:\n'
              '${updatedUser.xp} XP · ${updatedUser.monedas} Monedas (Nivel ${updatedUser.nivel})\n\n'
              'Nota: Esta consulta refleja los saldos vigentes en tu cuenta, pero no garantiza '
              'por sí sola el registro de esta partida en particular.';
        } else {
          _profileCheckFeedback =
              'No fue posible obtener el perfil actualizado en este momento. '
              'Tus saldos se sincronizarán en tu próxima conexión.';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _profileCheckFeedback =
            'Error al consultar el perfil. Intenta nuevamente más tarde.';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isCheckingProfile = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isSubmitting || widget.syncResult.isSubmitting) {
      return Semantics(liveRegion: true, child: _buildSubmittingBox());
    }

    switch (widget.syncResult.status) {
      case ChallengeSyncStatus.confirmed:
        return Semantics(liveRegion: true, child: _buildConfirmedRewardsBox());
      case ChallengeSyncStatus.notSent:
        return _buildNotSentBox();
      case ChallengeSyncStatus.uncertain:
        return _buildUncertainBox();
      case ChallengeSyncStatus.sessionChanged:
        return Semantics(
          liveRegion: true,
          child: _buildUncertainBox(sessionChanged: true),
        );
      case ChallengeSyncStatus.submitting:
        return Semantics(liveRegion: true, child: _buildSubmittingBox());
    }
  }

  Widget _buildSubmittingBox() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      decoration: BoxDecoration(
        color: const Color(0xFFF0FDF4),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF86EFAC), width: 1.5),
      ),
      child: Column(
        children: [
          const SizedBox(
            width: 32,
            height: 32,
            child: CircularProgressIndicator(
              strokeWidth: 3.0,
              color: Color(0xFF059669),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            "Registrando tu logro ambiental...",
            textAlign: TextAlign.center,
            style: GoogleFonts.outfit(
              color: const Color(0xFF065F46),
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            "Conectando de forma segura con el servidor",
            textAlign: TextAlign.center,
            style: GoogleFonts.outfit(
              color: const Color(0xFF047857),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConfirmedRewardsBox() {
    final xp = widget.syncResult.xpGanada ?? 0;
    final monedas = widget.syncResult.monedasGanadas ?? 0;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFFFFBEB), Color(0xFFFEF3C7)],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: const Color(0xFFF59E0B).withValues(alpha: 0.35),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFFF59E0B).withValues(alpha: 0.12),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Text(
            "RECOMPENSAS CONFIRMADAS ✨",
            style: GoogleFonts.outfit(
              color: const Color(0xFFB45309),
              fontSize: 11,
              fontWeight: FontWeight.w900,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 20,
            runSpacing: 8,
            children: [
              _rewardAmount(
                const GameStarIcon(size: 20),
                '+$xp XP',
                const Color(0xFF047857),
              ),
              _rewardAmount(
                const GameCoinIcon(size: 20),
                '+$monedas Monedas',
                const Color(0xFF92400E),
              ),
            ],
          ),
          if (widget.syncResult.bonusConstancia) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFFDE68A)),
              ),
              child: Text(
                "🌟 Bonus Constancia: +${widget.syncResult.bonusXp} XP · +${widget.syncResult.bonusMonedas} 🪙",
                style: GoogleFonts.outfit(
                  color: const Color(0xFFB45309),
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _rewardAmount(Widget icon, String text, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        icon,
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            style: GoogleFonts.outfit(
              color: color,
              fontSize: 16,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildNotSentBox() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFF59E0B), width: 1.5),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.wifi_off_rounded,
                color: Color(0xFFD97706),
                size: 22,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  "Sin conexión a internet",
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                    color: const Color(0xFF92400E),
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            "Tus resultados se conservan en esta pantalla. No salgas de la partida para poder reintentar cuando recuperes la conexión.",
            textAlign: TextAlign.center,
            style: GoogleFonts.outfit(
              color: const Color(0xFF78350F),
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 14),

          // Botón Reintentar Envío Manual
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: widget.onRetry,
              style: _actionStyle(const Color(0xFF92400E)),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text(
                'Reintentar conexión',
                textAlign: TextAlign.center,
              ),
            ),
          ),
          if (widget.onExitWithoutSaving != null) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: widget.onExitWithoutSaving,
              style: TextButton.styleFrom(minimumSize: const Size.square(48)),
              child: Text(
                "Salir sin guardar",
                style: GoogleFonts.outfit(
                  color: const Color(0xFF475569),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  ButtonStyle _actionStyle(Color background) => FilledButton.styleFrom(
    backgroundColor: background,
    foregroundColor: Colors.white,
    minimumSize: const Size(48, 48),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    textStyle: GoogleFonts.outfit(fontWeight: FontWeight.w800),
  );

  Widget _buildUncertainBox({bool sessionChanged = false}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF94A3B8), width: 1.5),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.sync_problem_rounded,
                color: Color(0xFF0284C7),
                size: 22,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  sessionChanged ? 'La sesión cambió' : 'Sincronización pendiente',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                    color: const Color(0xFF0F172A),
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            (sessionChanged ? widget.syncResult.message : widget.uncertainMessage) ??
                "La respuesta tardó más de lo esperado o la conexión se interrumpió. "
                    "Para evitar duplicar tus recompensas de forma indebida, no se reintentará el envío automáticamente.",
            textAlign: TextAlign.center,
            style: GoogleFonts.outfit(
              color: const Color(0xFF334155),
              fontSize: 12,
              fontWeight: FontWeight.w600,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 14),

          if (!sessionChanged) ...[
            // Botón 1: Verificar mi perfil
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _isCheckingProfile ? null : _checkProfile,
                style: _actionStyle(const Color(0xFF075985)),
                icon: _isCheckingProfile
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.person_search_rounded, size: 18),
                label: Text(
                  _isCheckingProfile
                      ? 'Consultando perfil…'
                      : 'Consultar perfil en servidor',
                  textAlign: TextAlign.center,
                ),
              ),
            ),

            if (_profileCheckFeedback != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFCBD5E1)),
                ),
                child: Text(
                  _profileCheckFeedback!,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.outfit(
                    color: const Color(0xFF1E293B),
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ),
            ],

            const SizedBox(height: 10),
          ],

          // Botón 2: Salir de forma segura
          TextButton(
            onPressed: widget.onSafeExit,
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFF475569),
              minimumSize: const Size.square(48),
            ),
            child: const Text(
              'Volver al mapa de retos',
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}
