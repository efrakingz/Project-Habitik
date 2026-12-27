import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:habitik/core/services/api_client.dart';
import 'package:habitik/core/services/badge_service.dart';
import 'package:habitik/core/services/session_service.dart';
import 'package:habitik/data/models/achievement.dart';
import 'package:habitik/data/models/user.dart';
import 'package:habitik/features/challenges/services/challenge_sync_service.dart';
import 'package:habitik/features/profile/trophy_showcase_screen.dart';
import 'package:habitik/features/profile/widgets/badge_svg_icons.dart';
import 'package:habitik/features/profile/widgets/badge_tile.dart';
import 'package:habitik/shared/widgets/modals/badge_unlocked_dialog.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _earned = AchievementItem(
  id: 'id-medalla',
  key: 'MEDALLA_PRUEBA',
  nombre: 'Medalla confirmada',
  descripcion: '',
  emoji: '🏅',
  monedas: 10,
  desbloqueado: true,
);
const _locked = AchievementItem(
  id: 'id-pendiente',
  key: 'PENDIENTE_PRUEBA',
  nombre: 'Medalla pendiente',
  descripcion: '',
  emoji: '🏅',
);

http.Response _catalog(List<AchievementItem> badges) => http.Response(
  jsonEncode({
    'nivel_actual': 3,
    'logros': badges.map((b) => b.toJson()).toList(),
  }),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response _confirmed(int balance) => http.Response(
  jsonEncode({
    'data': {'exito': true, 'monedas_ganadas': 10, 'saldo_monedas': balance},
  }),
  200,
);

class _BadgeApi implements ApiClient {
  final reads = <(String, String?)>[];
  final writes = <(Map<String, dynamic>, String?)>[];
  Future<http.Response> Function() fetch = () async =>
      _catalog([_earned, _locked]);
  Future<http.Response> Function() claim = () async => _confirmed(27);

  @override
  Future<http.Response> get(
    String path, {
    bool isRetry = false,
    String? token,
  }) {
    reads.add((path, token));
    return fetch();
  }

  @override
  Future<http.Response> post(
    String path,
    Map<String, dynamic> body, {
    String? token,
    bool isRetry = false,
    bool allowAutoRetry = false,
  }) {
    expect(path, '/logros/reclamar');
    expect(allowAutoRetry, isFalse);
    writes.add((body, token));
    return claim();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _EcoCompletionApi implements ApiClient {
  @override
  Future<http.Response> post(
    String path,
    Map<String, dynamic> body, {
    String? token,
    bool isRetry = false,
    bool allowAutoRetry = false,
  }) async {
    expect(path, '/eco/completar');
    return http.Response(
      jsonEncode({
        'recompensas': {
          'exito': true,
          'xp_ganada': 150,
          'monedas_ganadas': 2,
          'total_xp': 150,
          'saldo_monedas': 19,
        },
      }),
      200,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final session = SessionService();
  late _BadgeApi api;
  late BadgeService service;
  late List<http.Request> requests;
  late Future<http.Response> Function(http.Request) saveFeatured;

  Future<void> login(String id, {String? badge = 'ANTERIOR'}) =>
      session.saveSession(
        token: 'token-$id',
        profile: UserProfile(
          id: id,
          nombre: 'Cuenta $id',
          monedas: 17,
          badgeDestacado: badge,
        ),
      );

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'cached_badges_B': jsonEncode([_earned.toJson()]),
    });
    await session.init();
    await login('A');
    api = _BadgeApi();
    requests = [];
    saveFeatured = (request) async => http.Response(request.body, 200);
    service = BadgeService.testing(
      api,
      MockClient((request) {
        requests.add(request);
        return saveFeatured(request);
      }),
    );
  });
  tearDown(() => service.dispose());

  test(
    'GET distingue catálogo remoto y estados y aplica el nivel informado',
    () async {
      final result = await service.fetchBadges('A');
      expect(api.reads.single, ('/logros/A', 'token-A'));
      expect(result.source, BadgeSource.remote);
      expect(result.logros.map((b) => b.desbloqueado), [true, false]);
      expect(result.nivelActual, 3);
      expect(session.currentUser!.nivel, 3);
    },
  );

  test(
    'Una lista remota vacía reemplaza la copia y sigue vacía en modo offline',
    () async {
      await service.fetchBadges('A');
      api.fetch = () async => _catalog([]);
      final empty = await service.fetchBadges('A');
      expect(empty.source, BadgeSource.remote);
      expect(empty.logros, isEmpty);
      api.fetch = () async => throw ServerException('fallo', statusCode: 500);
      final cached = await service.fetchBadges('A');
      expect(cached.source, BadgeSource.cache);
      expect(cached.logros, isEmpty);
    },
  );

  test('HTTP y JSON inválido usan solo el respaldo correspondiente', () async {
    api.fetch = () async => throw ServerException('ruta', statusCode: 404);
    final first = await service.fetchBadges('A');
    expect(first.source, BadgeSource.local);
    expect(first.logros.every((b) => !b.desbloqueado && !b.reclamado), isTrue);
    expect(api.reads, [('/logros/A', 'token-A')]);
    api.fetch = () async => _catalog([_earned]);
    await service.fetchBadges('A');
    for (final body in ['{', '{}', '{"logros":[{}]}']) {
      api.fetch = () async => http.Response(body, 200);
      final result = await service.fetchBadges('A');
      expect(result.source, BadgeSource.cache);
      expect(result.logros.single.key, _earned.key);
    }
  });

  test('Un GET tardío de A no aplica nivel ni escribe la copia de B', () async {
    final delayed = Completer<http.Response>();
    api.fetch = () => delayed.future;
    final loading = service.fetchBadges('A');
    await login('B', badge: null);
    delayed.complete(_catalog([_earned]));
    expect((await loading).source, BadgeSource.local);
    expect(session.currentUser!.nivel, 1);
    api.fetch = () async => throw ServerException('fallo', statusCode: 500);
    expect((await service.fetchBadges('B')).source, BadgeSource.local);
  });

  test(
    'Guardar y remover aplica solo un valor explícito y conserva los otros datos',
    () async {
      expect(await service.guardarDestacado('A', _earned.key), isTrue);
      expect(requests.single.method, 'PATCH');
      expect(requests.single.url.path, '/auth/perfil');
      expect(requests.single.headers['authorization'], 'Bearer token-A');
      expect(session.currentUser!.badgeDestacado, _earned.key);
      expect(await service.guardarDestacado('A', null), isTrue);
      expect(session.currentUser!.badgeDestacado, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(
        jsonDecode(prefs.getString('user_profile')!)['badge_destacado'],
        isNull,
      );
      expect(session.currentUser!.monedas, 17);
    },
  );

  test(
    'Un resultado sin confirmación conserva la selección y no dispara otro guardado',
    () async {
      saveFeatured = (_) async => http.Response('{"ok":true}', 200);
      expect(await service.guardarDestacado('A', _earned.key), isFalse);
      saveFeatured = (_) async => http.Response('{}', 500);
      expect(await service.guardarDestacado('A', null), isFalse);
      expect(requests.map((r) => r.method), ['PATCH', 'PATCH']);
      expect(session.currentUser!.badgeDestacado, 'ANTERIOR');
    },
  );

  test('Solo 404 o 405 permiten la segunda ruta histórica', () async {
    saveFeatured = (r) async => r.method == 'PATCH'
        ? http.Response('{}', 405)
        : http.Response(r.body, 200);
    expect(await service.guardarDestacado('A', _earned.key), isTrue);
    expect(requests.map((r) => (r.method, r.url.path)), [
      ('PATCH', '/auth/perfil'),
      ('PUT', '/auth/perfil/A'),
    ]);
  });

  test(
    'Guardado concurrente y cambio de cuenta descartan el resultado tardío',
    () async {
      final delayed = Completer<http.Response>();
      saveFeatured = (_) => delayed.future;
      final saving = service.guardarDestacado('A', _earned.key);
      expect(await service.guardarDestacado('A', _earned.key), isFalse);
      await login('B', badge: 'SOLO_B');
      delayed.complete(
        http.Response(jsonEncode({'badge_destacado': _earned.key}), 200),
      );
      expect(await saving, isFalse);
      expect(requests, hasLength(1));
      expect(session.currentUser!.badgeDestacado, 'SOLO_B');
    },
  );

  test('Reclamo envía el ID y acepta un saldo remoto igual a cero', () async {
    api.claim = () async => _confirmed(0);
    final result = await service.reclamarRecompensa(_earned.id!, userId: 'A');
    expect(api.writes.single.$1, {'logroId': _earned.id});
    expect(api.writes.single.$2, 'token-A');
    expect(result.exito, isTrue);
    expect(result.monedasGanadas, 10);
    expect(result.saldoMonedas, 0);
    expect(session.currentUser!.monedas, 0);
    expect(
      (await service.reclamarRecompensa(_earned.id!, userId: 'A')).exito,
      isFalse,
    );
    expect(api.writes, hasLength(1));
  });

  for (final body in [
    '{"data":{"exito":true,"monedas_ganadas":10}}',
    '{"exito":false,"monedas_ganadas":10,"saldo_monedas":27}',
    '{"exito":true,"monedas_ganadas":10,"saldo_monedas":2.5}',
    '{"exito":true,"monedas_ganadas":-10,"saldo_monedas":0}',
    '{',
  ]) {
    test('Reclamo inválido no acredita ni muestra un saldo ($body)', () async {
      api.claim = () async => http.Response(body, 200);
      final result = await service.reclamarRecompensa(_earned.id!, userId: 'A');
      expect(result.exito, isFalse);
      expect(result.incierto, isTrue);
      expect(result.saldoMonedas, isNull);
      expect(result.monedasGanadas, isNull);
      expect(session.currentUser!.monedas, 17);
    });
  }

  test('Rechazo HTTP muestra el motivo y conserva el saldo', () async {
    api.claim = () async =>
        throw ServerException('Medalla bloqueada', statusCode: 422);
    final result = await service.reclamarRecompensa(_earned.id!, userId: 'A');
    expect(result.exito, isFalse);
    expect(result.incierto, isFalse);
    expect(result.mensaje, 'Medalla bloqueada');
    expect(session.currentUser!.monedas, 17);
  });

  test(
    'Timeout bloquea reenvío hasta obtener una lectura remota posterior',
    () async {
      final delayed = Completer<http.Response>();
      final previousRead = Completer<http.Response>();
      api.fetch = () => previousRead.future;
      final reading = service.fetchBadges('A');
      api.claim = () => delayed.future;
      final claiming = service.reclamarRecompensa(_earned.id!, userId: 'A');
      expect(
        (await service.reclamarRecompensa(_earned.id!, userId: 'A')).mensaje,
        contains('en curso'),
      );
      delayed.completeError(NetworkTimeoutException('timeout'));
      expect((await claiming).incierto, isTrue);
      previousRead.complete(_catalog([_earned]));
      await reading;
      expect(
        (await service.reclamarRecompensa(_earned.id!, userId: 'A')).incierto,
        isTrue,
      );
      expect(api.writes, hasLength(1));
      expect(session.currentUser!.monedas, 17);
      api.fetch = () async => _catalog([_earned.copyWith(reclamado: true)]);
      await service.fetchBadges('A');
      expect(
        (await service.reclamarRecompensa(_earned.id!, userId: 'A')).mensaje,
        contains('reclamada'),
      );
      expect(api.writes, hasLength(1));
    },
  );

  test('Un reclamo tardío de A no aplica el saldo a B', () async {
    final delayed = Completer<http.Response>();
    api.claim = () => delayed.future;
    final claiming = service.reclamarRecompensa(_earned.id!, userId: 'A');
    await login('B');
    delayed.complete(_confirmed(99));
    expect((await claiming).exito, isFalse);
    expect(session.currentUser!.monedas, 17);
  });

  test(
    'El SVG de Ducha de Plata usa la ilustración referida por el código',
    () {
      expect(
        BadgeSvgIcons.getSvgForBadge('DUCHA_PLATA'),
        BadgeSvgIcons.duchaPlata,
      );
    },
  );

  test(
    'La celebración exige evento afirmativo y medalla con identidad y título',
    () {
      expect(
        BadgeService.detectarBadgeDesbloqueado({
          'recompensas': {'exito': true},
        }),
        isNull,
      );
      expect(
        BadgeService.detectarBadgeDesbloqueado({'badge_unlocked': true}),
        isNull,
      );
      expect(
        BadgeService.detectarBadgeDesbloqueado({
          'badge_unlocked': true,
          'badge_data': {},
        }),
        isNull,
      );
      final event = BadgeService.detectarBadgeDesbloqueado({
        'data': {
          'badge_unlocked': true,
          'badge_data': {'codigo': _earned.key, 'titulo': _earned.nombre},
        },
      });
      expect(event!.desbloqueado, isTrue);
      expect(event.key, _earned.key);
    },
  );

  test(
    'Eco-Puzzle confirma la partida sin publicar una medalla ausente',
    () async {
      final sync = ChallengeSyncService(apiClient: _EcoCompletionApi());
      final submission = sync.createEcoPuzzleSubmission(
        errors: 0,
        timeSeconds: 30,
      );
      await submission.submit();
      expect(submission.result.value.status, ChallengeSyncStatus.confirmed);
      expect(submission.result.value.unlockedBadge, isNull);
      expect(session.currentUser!.monedas, 19);
    },
  );

  Widget page(BadgeCatalog result) => MaterialApp(
    home: TrophyShowcaseScreen(badgeService: service, initialData: result),
  );

  testWidgets(
    'Vitrina muestra vacío remoto y catálogo local con un aviso accesible',
    (tester) async {
      await tester.pumpWidget(page(const BadgeCatalog(BadgeSource.remote, [])));
      await tester.pumpAndSettle();
      expect(find.text('El servidor no devolvió medallas.'), findsOneWidget);
      expect(find.byType(BadgeTile), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        page(const BadgeCatalog(BadgeSource.local, [_locked])),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Sin sincronizar. Catálogo local de referencia.'),
        findsOneWidget,
      );
      expect(find.text('Actualizar medallas'), findsOneWidget);
      expect(find.text('Bloqueada'), findsNothing);
    },
  );

  testWidgets(
    'La copia separa su procedencia y muestra detalles de solo lectura',
    (tester) async {
      await tester.pumpWidget(
        page(const BadgeCatalog(BadgeSource.cache, [_earned])),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Sin sincronizar. Se muestra la última copia guardada de tu cuenta.',
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byType(BadgeTile));
      await tester.tap(find.byType(BadgeTile));
      await tester.pumpAndSettle();
      expect(find.text('Logro desbloqueado'), findsOneWidget);
      expect(find.text('Reclamar 10 Monedas'), findsNothing);
      expect(find.text('Destacar en Feed y Perfil'), findsNothing);
    },
  );

  testWidgets('Guardar insignia espera confirmación y anuncia el error', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    saveFeatured = (_) => response.future;
    await tester.pumpWidget(
      page(const BadgeCatalog(BadgeSource.remote, [_earned])),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(BadgeTile));
    await tester.tap(find.byType(BadgeTile));
    await tester.pumpAndSettle();
    final button = find.text('Destacar en Feed y Perfil');
    await tester.ensureVisible(button);
    expect(
      tester
          .getSize(
            find.widgetWithText(OutlinedButton, 'Destacar en Feed y Perfil'),
          )
          .height,
      greaterThanOrEqualTo(48),
    );
    await tester.tap(button);
    await tester.pump();
    expect(find.text('Guardando...'), findsOneWidget);
    expect(session.currentUser!.badgeDestacado, 'ANTERIOR');
    response.complete(http.Response('{}', 422));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Se conserva la insignia anterior.'),
      findsOneWidget,
    );
    expect(requests, hasLength(1));
  });

  testWidgets('La vitrina de A se vacía al activar la cuenta B', (
    tester,
  ) async {
    await tester.pumpWidget(
      page(const BadgeCatalog(BadgeSource.remote, [_earned])),
    );
    await tester.pumpAndSettle();
    expect(find.text(_earned.nombre), findsOneWidget);
    await tester.runAsync(() => login('B'));
    await tester.pumpAndSettle();
    expect(find.text(_earned.nombre), findsNothing);
    expect(
      find.text('La sesión cambió. Abre la vitrina de tu cuenta.'),
      findsOneWidget,
    );
  });

  testWidgets('La misma medalla confirmada abre una sola celebración', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () {
                  BadgeUnlockedDialog.show(context, badge: _locked);
                  BadgeUnlockedDialog.show(context, badge: _earned);
                  BadgeUnlockedDialog.show(context, badge: _earned);
                },
                child: const Text('Evento'),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Evento'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      find.byType(BadgeUnlockedDialog, skipOffstage: false),
      findsOneWidget,
    );
    expect(find.text(_earned.nombre), findsOneWidget);
    await tester.tap(find.text('¡GENIAL! 🏆'));
    await tester.pumpAndSettle();
    expect(find.byType(BadgeUnlockedDialog), findsNothing);
  });
}
