import 'package:flame/components.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:habitik/features/challenges/games/speedrun/game/models/shower_rules.dart';
import 'package:habitik/features/challenges/games/speedrun/game/models/speedrun_state.dart';
import 'package:habitik/features/challenges/games/speedrun/game/speedrun_game.dart';
import 'package:habitik/features/challenges/games/speedrun/widgets/hud_overlay.dart';

void main() {
  for (final (seconds, tier, xp, coins) in [
    (179, ShowerTier.tooShort, 0, 0),
    (180, ShowerTier.tooShort, 0, 0),
    (239, ShowerTier.tooShort, 0, 0),
    (240, ShowerTier.optimal, 200, 2),
    (300, ShowerTier.optimal, 200, 2),
    (301, ShowerTier.intermediate, 100, 1),
    (480, ShowerTier.intermediate, 100, 1),
    (481, ShowerTier.extended, 50, 0),
    (599, ShowerTier.extended, 50, 0),
    (600, ShowerTier.extended, 50, 0),
    (601, ShowerTier.tooLong, 0, 0),
  ]) {
    test('$seconds s clasifica como ${tier.name} y aplica los límites', () {
      final game = SpeedrunGame()..gameState = SpeedrunState.playing;
      game.update(seconds.toDouble());

      expect(game.currentTier, tier);
      expect(game.canFinishShower, tier.isValid);
      expect(
        game.gameState,
        seconds > 600 ? SpeedrunState.failure : SpeedrunState.playing,
      );
      final rewards = SpeedrunGame.calculateTierRewards(seconds);
      expect(rewards['valido'], tier.isValid);
      expect(rewards['xp'], xp);
      expect(rewards['monedas'], coins);

      game.completeShower();
      expect(game.showerDurationSeconds, seconds);
      expect(
        game.gameState,
        tier.isValid ? SpeedrunState.success : SpeedrunState.failure,
      );
      if (!tier.isValid) {
        expect(
          game.failureReason,
          seconds < 240
              ? ShowerFailureReason.tooShort
              : ShowerFailureReason.tooLong,
        );
      }
      expect(game.earnedXp, 0);
      expect(game.earnedMonedas, 0);
    });
  }

  test('fracciones de segundo conservan el mínimo y el máximo exclusor', () {
    final game = SpeedrunGame()..gameState = SpeedrunState.playing;
    game.update(239.999999);
    expect(game.canFinishShower, isFalse);
    game.update(0.000001);
    expect(game.canFinishShower, isTrue);
    game.update(60.5);
    expect(game.elapsedWholeSeconds, 300);
    expect(game.currentTier, ShowerTier.optimal);
    game.update(180);
    expect(game.elapsedWholeSeconds, 480);
    expect(game.currentTier, ShowerTier.intermediate);
    game.update(119.5);
    expect(game.gameState, SpeedrunState.playing);
    expect(game.canFinishShower, isTrue);
    game.update(0.000001);
    expect(game.gameState, SpeedrunState.failure);
    expect(game.canFinishShower, isFalse);
  });

  test('el reloj no cuenta la parte del frame ocupada por la preparación', () {
    final game = SpeedrunGame()..gameState = SpeedrunState.preparing;
    game.update(30.25);
    expect(game.gameState, SpeedrunState.playing);
    expect(game.elapsedShowerSeconds, 0.25);
  });

  testWidgets('HUD respeta la ventana válida y la modalidad de compilación', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final game = SpeedrunGame()..gameState = SpeedrunState.playing;
    game.onGameResize(Vector2(1080, 1920));
    game.update(239);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HudOverlay(game: game)),
      ),
    );
    final finish = find.byKey(const ValueKey('speedrun-finish'));
    final debug = find.text('Finalizar ahora (Modo Prueba)');

    expect(tester.widget<GestureDetector>(finish).onTap, isNull);
    expect(find.textContaining('Esperando 4 min'), findsWidgets);
    expect(debug, kDebugMode ? findsOneWidget : findsNothing);
    await tester.tap(finish);
    expect(game.gameState, SpeedrunState.playing);

    game.update(1);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.widget<GestureDetector>(finish).onTap, isNotNull);
    expect(find.textContaining('Esperando 4 min'), findsNothing);

    game.update(360);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.widget<GestureDetector>(finish).onTap, isNotNull);
    await tester.tap(finish);
    expect(game.gameState, SpeedrunState.success);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });
}
