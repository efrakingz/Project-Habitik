import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:habitik/core/services/api_client.dart';
import 'package:habitik/core/services/session_service.dart';
import 'package:habitik/data/models/user.dart';
import 'package:habitik/features/challenges/games/speedrun/game/models/speedrun_state.dart';
import 'package:habitik/features/challenges/games/speedrun/game/speedrun_game.dart';
import 'package:habitik/features/challenges/services/challenge_sync_service.dart';
import 'package:habitik/features/challenges/widgets/challenge_sync_card.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum _Game { ecoPuzzle, speedrun }

http.Response _confirmed(_Game game) {
  final isEcoPuzzle = game == _Game.ecoPuzzle;
  return http.Response(
    jsonEncode({
      'recompensas': {
        'exito': true,
        'xp_ganada': isEcoPuzzle ? 150 : 200,
        'monedas_ganadas': 2,
        'total_xp': 640,
        'saldo_monedas': 31,
        'nivel_actual': 3,
        'racha_dias': 4,
      },
    }),
    200,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final session = SessionService();
  final requests = <http.Request>[];
  late Completer<http.Request> sent;
  late Completer<http.Response> response;
  final api = http.runWithClient(
    ApiClient.new,
    () => MockClient((request) {
      requests.add(request);
      if (!sent.isCompleted) sent.complete(request);
      return response.future;
    }),
  );
  final sync = ChallengeSyncService(apiClient: api, sessionService: session);
  final originalServer = ApiClient.baseUrl;

  const first = UserProfile(id: 'cuenta-a', nombre: 'A', xp: 22, monedas: 4);
  const second = UserProfile(id: 'cuenta-b', nombre: 'B', xp: 95, monedas: 9);
  const sameAccount = UserProfile(
    id: 'cuenta-a',
    nombre: 'A',
    xp: 52,
    monedas: 8,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ApiClient.setBaseUrl('http://127.0.0.1:1');
    await session.init();
    await session.saveSession(token: 'credencial-a-prueba', profile: first);
    requests.clear();
    sent = Completer<http.Request>();
    response = Completer<http.Response>();
  });
  tearDown(() async {
    await session.clearSession();
    ApiClient.setBaseUrl(originalServer);
  });

  Future<ChallengeSyncResult> finish(_Game game) async {
    if (game == _Game.speedrun) {
      return sync.submitSpeedrunShower(durationSeconds: 250);
    }
    final submission = sync.createEcoPuzzleSubmission(
      errors: 0,
      timeSeconds: 40,
    );
    await submission.submit();
    return submission.result.value;
  }

  Future<void> expectSession(UserProfile profile) async {
    final visible = session.currentUser;
    expect(visible?.id, profile.id);
    expect(visible?.xp, profile.xp);
    expect(visible?.monedas, profile.monedas);
    expect(visible?.nivel, profile.nivel);
    expect(visible?.rachaDias, profile.rachaDias);
    final prefs = await SharedPreferences.getInstance();
    final cached = jsonDecode(prefs.getString('user_profile')!) as Map;
    expect(cached['id'], profile.id);
    expect(cached['xp'], profile.xp);
    expect(cached['monedas'], profile.monedas);
  }

  for (final game in _Game.values) {
    group(game.name, () {
      for (final profile in [second, sameAccount]) {
        final reusedJwt = profile.id == first.id;
        final scenario = reusedJwt ? 'misma cuenta y mismo JWT' : 'otra cuenta';
        final credential = reusedJwt
            ? 'credencial-a-prueba'
            : 'credencial-b-prueba';

        test('200 tardío de una sesión anterior con $scenario', () async {
          final pending = finish(game);
          final request = await sent.future;
          await session.clearSession();
          await session.saveSession(token: credential, profile: profile);

          response.complete(_confirmed(game));
          final result = await pending;

          await expectSession(profile);
          expect(result.status, ChallengeSyncStatus.sessionChanged);
          expect(result.canManualRetry, isFalse);
          expect(result.xpGanada, isNull);
          expect(result.monedasGanadas, isNull);
          expect(result.unlockedBadge, isNull);
          expect(
            request.headers['authorization'],
            'Bearer credencial-a-prueba',
          );
          expect(requests, hasLength(1));
        });

        test('401 tardío de una sesión anterior con $scenario', () async {
          final pending = finish(game);
          await sent.future;
          await session.clearSession();
          await session.saveSession(token: credential, profile: profile);

          response.complete(http.Response('{"message":"No autorizado"}', 401));
          final result = await pending;

          await expectSession(profile);
          expect(session.profileToken, credential);
          expect(session.token, credential);
          expect(result.status, ChallengeSyncStatus.sessionChanged);
          expect(result.canManualRetry, isFalse);
          expect(requests, hasLength(1));
        });
      }

      test(
        'sesión activa conserva los totales oficiales aunque cambie el perfil',
        () async {
          final pending = finish(game);
          await sent.future;
          await session.updateRewardsAndXp(xp: 88, monedas: 7);

          response.complete(_confirmed(game));
          final result = await pending;

          expect(result.isConfirmed, isTrue);
          await expectSession(
            first.copyWith(xp: 640, monedas: 31, nivel: 3, rachaDias: 4),
          );
          expect(requests, hasLength(1));
        },
      );

      test(
        '401 de la sesión activa conserva el cierre de sesión normal',
        () async {
          final pending = finish(game);
          await sent.future;
          response.complete(http.Response('{"message":"No autorizado"}', 401));
          final result = await pending;

          expect(result.status, ChallengeSyncStatus.uncertain);
          expect(session.currentUser, isNull);
          expect(session.profileToken, isNull);
          expect(session.token, isNull);
          expect(requests, hasLength(1));
        },
      );
    });
  }
  ChallengeSubmission createSubmission(_Game game) => switch (game) {
    _Game.ecoPuzzle => sync.createEcoPuzzleSubmission(
      errors: 0,
      timeSeconds: 40,
    ),
    _Game.speedrun => sync.createSpeedrunSubmission(durationSeconds: 250),
  };

  for (final game in _Game.values) {
    group(game.name, () {
      test(
        'pulsaciones repetidas durante el envío conservan un solo POST',
        () async {
          final submission = createSubmission(game);
          final pending = submission.submit();
          await sent.future;
          await submission.submit();
          await submission.retry();

          expect(requests, hasLength(1));
          response.complete(_confirmed(game));
          await pending;
          expect(submission.result.value.isConfirmed, isTrue);
          expect(requests, hasLength(1));
        },
      );

      test('el timeout queda incierto y bloquea otro POST', () async {
        final submission = createSubmission(game);
        final pending = submission.submit();
        await sent.future;
        response.completeError(TimeoutException('Tiempo agotado'));
        await pending;

        expect(submission.result.value.status, ChallengeSyncStatus.uncertain);
        await submission.retry();
        await submission.submit();
        expect(requests, hasLength(1));
        await expectSession(first);
      });

      test('un reintento pendiente de otra sesión no envía el POST', () async {
        final submission = createSubmission(game);
        final pending = submission.submit();
        await sent.future;
        response.completeError(http.ClientException('Connection refused'));
        await pending;
        expect(submission.result.value.status, ChallengeSyncStatus.notSent);

        await session.clearSession();
        await session.saveSession(
          token: 'credencial-b-prueba',
          profile: second,
        );
        await submission.retry();
        await submission.retry();

        expect(
          submission.result.value.status,
          ChallengeSyncStatus.sessionChanged,
        );
        expect(requests, hasLength(1));
        await expectSession(second);
      });
    });
  }

  test('Speedrun conserva un envío por ducha en su punto de entrada', () async {
    final game = SpeedrunGame()
      ..gameState = SpeedrunState.playing
      ..elapsedShowerSeconds = 250;
    game.completeShower();
    await sent.future;
    final submission = game.submission!;

    final confirmed = Completer<void>();
    void checkResult() {
      if (!submission.result.value.isSubmitting) confirmed.complete();
    }

    submission.result.addListener(checkResult);
    addTearDown(() => submission.result.removeListener(checkResult));
    game.completeShower();
    expect(game.submission, same(submission));
    expect(requests, hasLength(1));

    response.complete(_confirmed(_Game.speedrun));
    await confirmed.future;
    expect(submission.result.value.isConfirmed, isTrue);
    expect(game.earnedXp, 200);
    expect(game.earnedMonedas, 2);
    expect(requests, hasLength(1));
  });

  test(
    'el cierre interrumpiendo la persistencia no vuelve a publicar la sesión',
    () async {
      final published = <String?>[];
      void watch() => published.add(session.currentUser?.id);
      session.currentUserNotifier.addListener(watch);
      addTearDown(() => session.currentUserNotifier.removeListener(watch));

      final pending = session.updateRewardsAndXp(
        xp: 640,
        monedas: 31,
        forSession: session.sessionIdentity,
      );
      final closing = session.clearSession();
      await pending;
      await closing;

      expect(published, [null]);
      expect(session.currentUser, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('user_profile'), isNull);
    },
  );

  testWidgets(
    'el aviso de sesión anterior conserva una salida accesible a 2x',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 560);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      var exits = 0;

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ChallengeSyncCard(
                syncResult: const ChallengeSyncResult(
                  status: ChallengeSyncStatus.sessionChanged,
                  message: 'Esta partida pertenece a la sesión anterior.',
                ),
                isSubmitting: false,
                onRetry: () =>
                    fail('Una partida de otra sesión no se puede reenviar'),
                onSafeExit: () => exits++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('La sesión cambió'), findsOneWidget);
      expect(
        find.text('Esta partida pertenece a la sesión anterior.'),
        findsOneWidget,
      );
      expect(find.text('Reintentar conexión'), findsNothing);
      expect(find.text('Consultar perfil en servidor'), findsNothing);
      final exit = find.widgetWithText(TextButton, 'Volver al mapa de retos');
      expect(tester.getSize(exit).height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
      await tester.tap(exit);
      expect(exits, 1);
    },
  );
}
