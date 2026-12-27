import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:habitik/core/services/api_client.dart';
import 'package:habitik/core/services/session_service.dart';
import 'package:habitik/data/models/user.dart';
import 'package:habitik/features/challenges/games/eco_puzzle/game/eco_puzzle_game.dart';
import 'package:habitik/features/challenges/games/eco_puzzle/game/models/eco_puzzle_state.dart';
import 'package:habitik/features/challenges/games/eco_puzzle/widgets/victory_overlay.dart';
import 'package:habitik/features/challenges/services/challenge_sync_service.dart';
import 'package:habitik/features/challenges/widgets/challenge_sync_card.dart';

/// Mock de ApiClient que intercepta y cuenta las llamadas POST transaccionales.
class MockApiClient implements ApiClient {
  int postCallCount = 0;
  String? lastPath;
  Map<String, dynamic>? lastBody;
  bool? lastAllowAutoRetry;
  Future<http.Response> Function(String path, Map<String, dynamic> body)? onPost;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<http.Response> post(
    String path,
    Map<String, dynamic> body, {
    String? token,
    bool isRetry = false,
    bool allowAutoRetry = false,
  }) async {
    postCallCount++;
    lastPath = path;
    lastBody = body;
    lastAllowAutoRetry = allowAutoRetry;
    if (onPost != null) {
      return await onPost!(path, body);
    }
    return http.Response(jsonEncode({'ok': true, 'data': {}}), 200);
  }
}

const ecoRewards = {
  'exito': true,
  'xp_ganada': 150,
  'monedas_ganadas': 2,
  'total_xp': 450,
  'saldo_monedas': 12,
  'nivel_actual': 1,
  'level_up': false,
  'racha_dias': 3,
};

http.Response ecoResponse(Map<String, Object?> rewards, {int statusCode = 200}) {
  return http.Response(
    jsonEncode({
      'message': 'Eco-Puzzle completado exitosamente.',
      'recompensas': rewards,
    }),
    statusCode,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SessionService sessionService;
  late MockApiClient mockApi;
  late ChallengeSyncService syncService;

  final initialUser = UserProfile(
    id: 'user_123',
    nombre: 'Benjamín',
    email: 'benja@test.com',
    avatarLetra: 'B',
    avatarColor: '0xFF10B981',
    rol: 'Jefe',
    familyId: 'fam_abc',
    familyName: 'Familia Catalán',
    xp: 300,
    monedas: 10,
    nivel: 1,
    rachaDias: 2,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'user_profile': jsonEncode(initialUser.toJson()),
      'token_jwt': 'jwt_valido_test',
    });
    sessionService = SessionService();
    await sessionService.init();

    mockApi = MockApiClient();
    syncService = ChallengeSyncService(
      apiClient: mockApi,
      sessionService: sessionService,
    );
  });

  Future<ChallengeSyncResult> submitEcoPuzzle({
    required int errors,
    required int timeSeconds,
  }) async {
    final submission = syncService.createEcoPuzzleSubmission(
      errors: errors,
      timeSeconds: timeSeconds,
    );
    await submission.submit();
    return submission.result.value;
  }

  void expectBalances(int xp, int coins) {
    expect(sessionService.currentUser?.xp, xp);
    expect(sessionService.currentUser?.monedas, coins);
  }

  group('ChallengeSyncService Resilience & State Machine Tests', () {
    test('1. Conexión exitosa Eco-Puzzle: Confirma y actualiza SessionService con datos oficiales', () async {
      mockApi.onPost = (path, body) async => ecoResponse(ecoRewards);

      final submission = syncService.createEcoPuzzleSubmission(
        errors: 0,
        timeSeconds: 40,
      );
      await submission.submit();
      final result = submission.result.value;
      await submission.submit();
      await submission.retry();

      expect(result.status, equals(ChallengeSyncStatus.confirmed));
      expect(result.xpGanada, equals(150));
      expect(result.monedasGanadas, equals(2));
      expect(mockApi.postCallCount, equals(1));
      expect(mockApi.lastPath, '/eco/completar');
      expect(mockApi.lastAllowAutoRetry, isFalse);
      expect(submission.result.value, same(result));

      // Verificar que SessionService se actualizó con los valores OFICIALES
      final currentUser = sessionService.currentUser!;
      expect(currentUser.xp, equals(450));
      expect(currentUser.monedas, equals(12));
      expect(currentUser.rachaDias, equals(3));
    });

    test('2. Conexión exitosa Speedrun Ducha: Procesa bonus constancia y confirma', () async {
      mockApi.onPost = (path, body) async {
        return http.Response(
          jsonEncode({
            'ok': true,
            'recompensas': {
              'xp_ganada': 200,
              'monedas_ganadas': 2,
              'total_xp': 530,
              'saldo_monedas': 17,
              'nivel_actual': 2,
              'racha_dias': 3,
              'bonus_constancia': true,
            },
          }),
          200,
        );
      };

      final result = await syncService.submitSpeedrunShower(durationSeconds: 250);

      expect(result.status, equals(ChallengeSyncStatus.confirmed));
      expect(result.bonusConstancia, isTrue);
      expect(result.bonusXp, equals(30));
      expect(result.bonusMonedas, equals(5));
      expect(mockApi.postCallCount, equals(1));

      final currentUser = sessionService.currentUser!;
      expect(currentUser.xp, equals(530));
      expect(currentUser.monedas, equals(17));
    });

    test('3. Falta de red antes del envío (demostrablemente no transmitida): Estado notSent y NO altera saldos', () async {
      mockApi.onPost = (path, body) async {
        throw NetworkConnectionException(
          'Failed host lookup',
          isDefinitelyNotSent: true,
        );
      };

      final result = await submitEcoPuzzle(errors: 1, timeSeconds: 45);

      expect(result.status, equals(ChallengeSyncStatus.notSent));
      expect(result.canManualRetry, isTrue);
      expect(result.isConfirmed, isFalse);
      expect(mockApi.postCallCount, equals(1));

      // Verificación estricta: NO deben existir acreditaciones locales ficticias
      final currentUser = sessionService.currentUser!;
      expect(currentUser.xp, equals(300)); // Intacto
      expect(currentUser.monedas, equals(10)); // Intacto
    });

    test('4. SocketException ambigua (interrupción durante/después de transmitir): Estado uncertain y NO altera saldos', () async {
      mockApi.onPost = (path, body) async {
        throw NetworkConnectionException(
          'Connection reset by peer',
          isDefinitelyNotSent: false,
        );
      };

      final result = await submitEcoPuzzle(errors: 0, timeSeconds: 38);

      expect(result.status, equals(ChallengeSyncStatus.uncertain));
      expect(result.canManualRetry, isFalse); // No permitir reintento ciego
      expect(result.isConfirmed, isFalse);
      expect(mockApi.postCallCount, equals(1)); // Máximo 1 POST

      final currentUser = sessionService.currentUser!;
      expect(currentUser.xp, equals(300)); // Intacto
      expect(currentUser.monedas, equals(10)); // Intacto
    });

    test('5. TimeoutException (15s agotados): Estado uncertain, máximo 1 POST y NO acredita XP ficticia', () async {
      mockApi.onPost = (path, body) async {
        throw NetworkTimeoutException('Tiempo de espera agotado');
      };

      final result = await syncService.submitSpeedrunShower(durationSeconds: 240);

      expect(result.status, equals(ChallengeSyncStatus.uncertain));
      expect(result.canManualRetry, isFalse);
      expect(mockApi.postCallCount, equals(1));

      final currentUser = sessionService.currentUser!;
      expect(currentUser.xp, equals(300));
      expect(currentUser.monedas, equals(10));
    });

    test('6. Error 500 / 503 del servidor: Estado uncertain y preserva saldos', () async {
      mockApi.onPost = (path, body) async {
        throw ServerException('500 Internal Server Error');
      };

      final result = await submitEcoPuzzle(errors: 2, timeSeconds: 50);

      expect(result.status, equals(ChallengeSyncStatus.uncertain));
      expect(mockApi.postCallCount, equals(1));

      final currentUser = sessionService.currentUser!;
      expect(currentUser.xp, equals(300));
      expect(currentUser.monedas, equals(10));
    });

    test('7. Error 401 Unauthorized: Estado uncertain, no se reintenta silenciosamente en POST transaccional', () async {
      mockApi.onPost = (path, body) async {
        throw UnauthorizedException('Token no válido');
      };

      final result = await submitEcoPuzzle(errors: 0, timeSeconds: 30);

      expect(result.status, equals(ChallengeSyncStatus.uncertain));
      expect(mockApi.postCallCount, equals(1)); // Exactamente 1 POST, sin auto-reintento
      expect(sessionService.currentUser?.xp, equals(300));
    });

    test('8. Speedrun con ducha menor a 4 min (<240s) no entrega recompensas', () async {
      final result = await syncService.submitSpeedrunShower(durationSeconds: 239);

      expect(result.status, equals(ChallengeSyncStatus.confirmed));
      expect(result.xpGanada, equals(0));
      expect(result.monedasGanadas, equals(0));
      expect(sessionService.currentUser?.xp, equals(300));
    });

    test('Speedrun no acredita recompensas ausentes ni de otro tramo', () async {
      for (final rewards in [
        {'xp_ganada': 200},
        {'xp_ganada': 100, 'monedas_ganadas': 1},
      ]) {
        mockApi.onPost = (path, body) async {
          expect(path, '/reto/ducha/finalizar');
          expect(body, {'user_id': sessionService.currentUser!.id});
          return http.Response(jsonEncode({'recompensas': rewards}), 200);
        };
        final result = await syncService.submitSpeedrunShower(durationSeconds: 240);
        expect(result.status, ChallengeSyncStatus.uncertain);
        expect(sessionService.currentUser?.xp, 300);
        expect(sessionService.currentUser?.monedas, 10);
      }
    });

  });

  group('Eco-Puzzle: validación de la respuesta y reintento', () {
    Future<void> expectUncertainResponse(http.Response response) async {
      mockApi.onPost = (path, body) async => response;
      final submission = syncService.createEcoPuzzleSubmission(
        errors: 0,
        timeSeconds: 40,
      );
      await submission.submit();
      final result = submission.result.value;
      expect(result.status, ChallengeSyncStatus.uncertain);
      expect(result.message, contains('no se pudieron verificar'));
      expect(result.xpGanada, isNull);
      expect(result.monedasGanadas, isNull);
      await submission.retry();
      expect(mockApi.postCallCount, 1);
      expectBalances(300, 10);
    }

    Future<void> expectIncompleteRewards(Map<String, Object?> rewards) {
      return expectUncertainResponse(ecoResponse(rewards, statusCode: 201));
    }

    test('rechaza un objeto de recompensas vacío', () async {
      await expectIncompleteRewards({});
    });

    for (final field in [
      'exito',
      'xp_ganada',
      'monedas_ganadas',
      'total_xp',
      'saldo_monedas',
    ]) {
      test('rechaza $field ausente', () async {
        await expectIncompleteRewards({...ecoRewards}..remove(field));
      });

      test('rechaza $field nulo', () async {
        await expectIncompleteRewards({...ecoRewards, field: null});
      });

      test('rechaza $field de tipo incorrecto', () async {
        await expectIncompleteRewards({...ecoRewards, field: '12'});
      });
    }

    test('rechaza exito falso aunque incluya todos los importes', () async {
      await expectIncompleteRewards({...ecoRewards, 'exito': false});
    });

    test('rechaza la estructura anterior usada por los mocks', () async {
      await expectUncertainResponse(
        http.Response(jsonEncode({
          'ok': true,
          'data': {
            'recompensas': {
              'xp_ganado': 150,
              'monedas_ganadas': 2,
              'xp_total': 450,
              'monedas_total': 12,
            },
          },
        }), 200),
      );
    });

    test('confirma valores oficiales de cero, incluidos los saldos', () async {
      mockApi.onPost = (path, body) async => ecoResponse({
        ...ecoRewards,
        'xp_ganada': 0,
        'monedas_ganadas': 0,
        'total_xp': 0,
        'saldo_monedas': 0,
        'nivel_actual': null,
        'racha_dias': null,
      }, statusCode: 201);

      final result = await submitEcoPuzzle(errors: 1, timeSeconds: 50);

      expect(result.status, ChallengeSyncStatus.confirmed);
      expect(result.xpGanada, 0);
      expect(result.monedasGanadas, 0);
      expect(mockApi.postCallCount, 1);
      expectBalances(0, 0);
      expect(sessionService.currentUser?.nivel, initialUser.nivel);
      expect(sessionService.currentUser?.rachaDias, initialUser.rachaDias);
    });

    test('usa los totales devueltos aunque difieran de la suma local', () async {
      mockApi.onPost = (path, body) async => ecoResponse({
        ...ecoRewards,
        'total_xp': 470,
        'saldo_monedas': 13,
      });

      final result = await submitEcoPuzzle(errors: 0, timeSeconds: 40);

      expect(result.status, ChallengeSyncStatus.confirmed);
      expect(result.xpGanada, 150);
      expect(result.monedasGanadas, 2);
      expect(mockApi.postCallCount, 1);
      expectBalances(470, 13);
    });

    test('el timeout bloquea todo nuevo envío de la misma partida', () async {
      final pending = Completer<http.Response>();
      mockApi.onPost = (path, body) => pending.future;
      final submission = syncService.createEcoPuzzleSubmission(
        errors: 2,
        timeSeconds: 43,
      );

      final first = submission.submit();
      await submission.submit();
      await submission.retry();
      expect(submission.result.value.status, ChallengeSyncStatus.submitting);
      expect(mockApi.postCallCount, 1);
      pending.completeError(NetworkTimeoutException('Tiempo de espera agotado'));
      await first;

      expect(submission.result.value.status, ChallengeSyncStatus.uncertain);
      await submission.retry();
      await submission.submit();
      expect(mockApi.postCallCount, 1);
      expectBalances(300, 10);
    });

    testWidgets('el botón reintenta las métricas originales e ignora pulsaciones repetidas', (tester) async {
      tester.view.devicePixelRatio = 1;
      // Ahem es más ancho que la tipografía de la aplicación.
      tester.view.physicalSize = const Size(640, 1000);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final pendingRetry = Completer<http.Response>();
      const originalBody = {'errores': 1, 'tiempo_segundos': 40};
      mockApi.onPost = (path, body) async {
        expect(path, '/eco/completar');
        expect(body, originalBody);
        if (mockApi.postCallCount == 1) {
          throw NetworkConnectionException(
            'Failed host lookup',
            isDefinitelyNotSent: true,
          );
        }
        return pendingRetry.future;
      };

      final game = EcoPuzzleGame(syncService: syncService)
        ..errors = 1
        ..timeLeft = 19;
      game.overlays.addEntry(
        EcoPuzzleState.success.name,
        (context, _) => VictoryOverlay(game: game),
      );
      game.gameState = EcoPuzzleState.success;
      final screen = MaterialApp(home: Scaffold(body: VictoryOverlay(game: game)));
      await tester.pumpWidget(screen);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));

      final retry = find.text('Reintentar conexión');
      expect(retry, findsOneWidget);
      expect(mockApi.postCallCount, 1);
      expectBalances(300, 10);

      await tester.pumpWidget(const SizedBox.shrink());
      game.errors = 2;
      game.timeLeft = 5;
      await tester.pumpWidget(screen);
      await tester.pump(const Duration(milliseconds: 800));
      expect(retry, findsOneWidget);
      expect(mockApi.postCallCount, 1);
      expect(find.text('40s'), findsOneWidget);
      expect(find.text('1/3'), findsOneWidget);

      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.tap(retry);
      await tester.pump();
      expect(retry, findsNothing);
      expect(game.submission?.result.value.status, ChallengeSyncStatus.submitting);
      expect(mockApi.postCallCount, 2);
      expect(mockApi.lastAllowAutoRetry, isFalse);
      expectBalances(300, 10);
      pendingRetry.complete(ecoResponse(ecoRewards));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));

      expect(find.text('+150 XP'), findsOneWidget);
      expect(find.text('+2 Monedas'), findsOneWidget);
      expect(retry, findsNothing);
      expect(game.submission?.result.value.status, ChallengeSyncStatus.confirmed);
      expect(mockApi.postCallCount, 2);
      expectBalances(450, 12);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('ChallengeSyncCard Widget UI & Interactions Tests', () {
    testWidgets('Renderiza estado submitting con indicador de progreso', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChallengeSyncCard(
              syncResult: const ChallengeSyncResult(status: ChallengeSyncStatus.submitting),
              isSubmitting: true,
              onRetry: () {},
              onSafeExit: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Registrando tu logro ambiental...'), findsOneWidget);
    });

    testWidgets('Renderiza estado confirmed con recompensas oficiales', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChallengeSyncCard(
              syncResult: const ChallengeSyncResult(
                status: ChallengeSyncStatus.confirmed,
                xpGanada: 150,
                monedasGanadas: 2,
              ),
              isSubmitting: false,
              onRetry: () {},
              onSafeExit: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('+150 XP'), findsOneWidget);
      expect(find.text('+2 Monedas'), findsOneWidget);
      expect(find.text('RECOMPENSAS CONFIRMADAS ✨'), findsOneWidget);
    });

    testWidgets('Renderiza estado notSent con botón de reintento manual', (tester) async {
      bool retryPressed = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChallengeSyncCard(
              syncResult: const ChallengeSyncResult(status: ChallengeSyncStatus.notSent),
              isSubmitting: false,
              onRetry: () {
                retryPressed = true;
              },
              onSafeExit: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sin conexión a internet'), findsOneWidget);
      expect(find.text('Reintentar conexión'), findsOneWidget);

      await tester.tap(find.text('Reintentar conexión'));
      await tester.pumpAndSettle();

      expect(retryPressed, isTrue);
    });

    testWidgets('Pulsaciones repetidas deshabilitadas durante isSubmitting', (tester) async {
      int retryCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChallengeSyncCard(
              syncResult: const ChallengeSyncResult(status: ChallengeSyncStatus.notSent),
              isSubmitting: true, // Actualmente enviando
              onRetry: () {
                retryCount++;
              },
              onSafeExit: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Al estar submitting, debe mostrar la vista de carga y no disparar onRetry
      await tester.tap(find.byType(ChallengeSyncCard));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(retryCount, equals(0));
    });

    testWidgets('Renderiza estado uncertain con opción de consultar perfil y salir seguro', (tester) async {
      bool safeExitPressed = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChallengeSyncCard(
              syncResult: const ChallengeSyncResult(status: ChallengeSyncStatus.uncertain),
              isSubmitting: false,
              onRetry: () {},
              onSafeExit: () {
                safeExitPressed = true;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sincronización pendiente'), findsOneWidget);
      expect(find.text('Consultar perfil en servidor'), findsOneWidget);
      expect(find.text('Volver al mapa de retos'), findsOneWidget);
      // NO debe existir botón de reintento ciego
      expect(find.text('Reintentar conexión'), findsNothing);

      await tester.tap(find.text('Volver al mapa de retos'));
      await tester.pumpAndSettle();

      expect(safeExitPressed, isTrue);
    });
  });
}
