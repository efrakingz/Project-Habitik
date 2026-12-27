import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flame/game.dart';
import 'package:habitik/core/services/api_client.dart';
import 'package:habitik/core/services/session_service.dart';
import 'package:habitik/data/models/achievement.dart';
import '../../../services/challenge_sync_service.dart';
import 'models/speedrun_state.dart';
import 'models/shower_rules.dart';
import 'components/background_component.dart';

class SpeedrunGame extends FlameGame {
  final VoidCallback? onGameClosed;
  final VoidCallback? onChallengeCompleted;
  ChallengeSubmission? _submission;
  ChallengeSubmission? get submission => _submission;
  ChallengeSyncResult? get _syncResult => _submission?.result.value;
  AchievementItem? get unlockedBadge => _syncResult?.unlockedBadge;

  // Temporizador de preparación: 30 segundos
  double prepRemainingSeconds = 30.0;
  // Cronómetro de la ducha (cuenta hacia adelante)
  double elapsedShowerSeconds = 0.0;
  double elapsedTime = 0.0;

  // Guarda el tiempo en que se resolvió para mostrarlo en la victoria
  int showerDurationSeconds = 0;
  int get earnedXp => _syncResult?.xpGanada ?? 0;
  int get earnedMonedas => _syncResult?.monedasGanadas ?? 0;

  // Datos de recompensas escalonadas y desempeño para la victoria
  bool get bonusConstancia => _syncResult?.bonusConstancia ?? false;
  int get bonusXp => _syncResult?.bonusXp ?? 0;
  int get bonusMonedas => _syncResult?.bonusMonedas ?? 0;
  String tierTitulo = "";
  String tierBadge = "";
  String tierDesempeno = "";

  // Razón de fallo en caso de no ser válida
  ShowerFailureReason failureReason = ShowerFailureReason.tooShort;

  late BackgroundComponent background;
  void Function(String)? onWarning;

  final ValueNotifier<SpeedrunState> gameStateNotifier =
      ValueNotifier(SpeedrunState.loading);

  SpeedrunGame({this.onGameClosed, this.onChallengeCompleted, this.onWarning});

  int get elapsedWholeSeconds => ShowerRules.elapsedSeconds(elapsedShowerSeconds);
  ShowerTier get currentTier => ShowerRules.classify(elapsedWholeSeconds);
  bool get canFinishShower =>
      gameState == SpeedrunState.playing && currentTier.isValid;

  static Map<String, dynamic> calculateTierRewards(int durationSeconds) {
    final tier = ShowerRules.classify(durationSeconds);
    return {
      'badge': tier.badge,
      'titulo': tier.title,
      'desempeno': tier.label,
      'xp': tier.xp,
      'monedas': tier.coins,
      'valido': tier.isValid,
    };
  }

  SpeedrunState get gameState => gameStateNotifier.value;

  set gameState(SpeedrunState newState) {
    if (gameStateNotifier.value == newState) return;

    gameStateNotifier.value = newState;

    // Cambiar overlays de forma atómica y limpia
    try {
      overlays.clear();
      overlays.add(newState.name);
    } catch (_) {
      // Ignorar en tests unitarios sin árbol de widgets
    }

    // Lógica especial al entrar al estado
    if (newState == SpeedrunState.preparing) {
      _submission = null;
      prepRemainingSeconds = 30.0;
      elapsedShowerSeconds = 0.0;
      elapsedTime = 0.0;
    }
  }

  void showWarning(String message) {
    onWarning?.call(message);
  }

  @override
  Future<void> onLoad() async {
    await super.onLoad();

    // Agregar el fondo animado
    background = BackgroundComponent();
    await add(background);

    // Iniciar en estado loading, Flame mostrará el overlay de carga
    overlays.clear();
    overlays.add(SpeedrunState.loading.name);

    // Simular un tiempo de carga llamativo de 2.0 segundos para inicializar recursos
    Future.delayed(const Duration(milliseconds: 2200), () {
      if (gameState == SpeedrunState.loading) {
        gameState = SpeedrunState.start;
      }
    });
  }

  @override
  void update(double dt) {
    super.update(dt);

    elapsedTime += dt;

    // Si estamos en la etapa de preparación (30 segundos para entrar)
    if (gameState == SpeedrunState.preparing) {
      prepRemainingSeconds -= dt;
      if (prepRemainingSeconds <= 0.0) {
        dt = -prepRemainingSeconds;
        prepRemainingSeconds = 0.0;
        gameState = SpeedrunState.playing;
      }
    }

    // Si estamos bañándonos, el tiempo corre hacia arriba
    if (gameState == SpeedrunState.playing) {
      elapsedShowerSeconds += dt;
      if (currentTier == ShowerTier.tooLong) {
        completeShower();
      }
    }
  }

  void completeShower() {
    if (gameState != SpeedrunState.playing) return;

    showerDurationSeconds = elapsedWholeSeconds;
    final tier = ShowerRules.classify(showerDurationSeconds);
    if (!tier.isValid) {
      failureReason = tier == ShowerTier.tooShort
          ? ShowerFailureReason.tooShort
          : ShowerFailureReason.tooLong;
      unawaited(_notifyCancellationToBackend());
      gameState = SpeedrunState.failure;
      return;
    }

    tierBadge = tier.badge;
    tierTitulo = tier.title;
    tierDesempeno = tier.label;
    // Las recompensas se acreditan al confirmar la respuesta del servidor.
    final submission = ChallengeSyncService().createSpeedrunSubmission(
      durationSeconds: showerDurationSeconds,
    );
    _submission = submission;
    gameState = SpeedrunState.success;
    unawaited(submission.submit());
  }

  Future<void> _notifyCancellationToBackend() async {
    try {
      final session = SessionService();
      final current = session.currentUser;
      final token = session.profileToken;
      if (current != null && token != null && token.isNotEmpty) {
        await ApiClient().post(
          '/reto/ducha/finalizar',
          {'user_id': current.id},
          token: token,
          allowAutoRetry: false,
        );
      }
    } catch (_) {}
  }

  void completeChallenge() {
    onChallengeCompleted?.call();
    onGameClosed?.call();
  }

  void closeGame() {
    onGameClosed?.call();
  }
}
