import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:habitik/core/services/api_client.dart';
import 'package:habitik/core/services/badge_service.dart';
import 'package:habitik/core/services/history_service.dart';
import 'package:habitik/core/services/session_service.dart';
import 'package:habitik/data/models/achievement.dart';
import 'package:habitik/data/models/user.dart';
import '../games/speedrun/game/models/shower_rules.dart';

/// Estados explícitos de sincronización para minijuegos.
enum ChallengeSyncStatus {
  /// Enviando los resultados al servidor (en progreso).
  submitting,

  /// Respuesta 200/201 válida del servidor con recompensas confirmadas.
  confirmed,

  /// Solicitud demostrablemente NO transmitida (sin red/DNS/sin ruta), seguro para reintento manual.
  notSent,

  /// Resultado desconocido (timeout, desconexión ambigua, 500/503, 401). No se reenvía a ciegas.
  uncertain,

  /// La operación pertenece a una sesión anterior y no se volverá a enviar.
  sessionChanged,
}

/// Resultado estructurado de la sincronización de una partida.
class ChallengeSyncResult {
  final ChallengeSyncStatus status;
  final int? xpGanada;
  final int? monedasGanadas;
  final int? nivelActual;
  final int? rachaDias;
  final bool bonusConstancia;
  final int bonusXp;
  final int bonusMonedas;
  final AchievementItem? unlockedBadge;
  final String? message;

  const ChallengeSyncResult({
    required this.status,
    this.xpGanada,
    this.monedasGanadas,
    this.nivelActual,
    this.rachaDias,
    this.bonusConstancia = false,
    this.bonusXp = 0,
    this.bonusMonedas = 0,
    this.unlockedBadge,
    this.message,
  });

  bool get isConfirmed => status == ChallengeSyncStatus.confirmed;
  bool get canManualRetry => status == ChallengeSyncStatus.notSent;
  bool get isUncertain => status == ChallengeSyncStatus.uncertain;
  bool get isSubmitting => status == ChallengeSyncStatus.submitting;
}

/// Un envío por partida, con reintento manual solo tras un fallo previo al envío.
class ChallengeSubmission {
  final Future<ChallengeSyncResult> Function() _request;
  final _result = ValueNotifier(
    const ChallengeSyncResult(status: ChallengeSyncStatus.submitting),
  );
  bool _started = false;

  ChallengeSubmission._(this._request);

  ValueListenable<ChallengeSyncResult> get result => _result;

  Future<void> submit() async {
    if (_started) return;
    _started = true;
    await _send();
  }

  Future<void> retry() async {
    if (!_result.value.canManualRetry) return;
    _result.value = const ChallengeSyncResult(
      status: ChallengeSyncStatus.submitting,
    );
    await _send();
  }

  Future<void> _send() async {
    _result.value = await _request();
  }
}

/// Envío de Eco-Puzzle con las métricas originales de la partida.
class EcoPuzzleSubmission extends ChallengeSubmission {
  final int errors;
  final int timeSeconds;

  EcoPuzzleSubmission._(
    this.errors,
    this.timeSeconds,
    Future<ChallengeSyncResult> Function() request,
  ) : super._(request);
}

typedef _RewardSession = ({Object identity, String token, UserProfile user});

/// Servicio desacoplado para envío resiliente de partidas de minijuegos.
class ChallengeSyncService {
  static final ChallengeSyncService _instance = ChallengeSyncService._internal();
  factory ChallengeSyncService({ApiClient? apiClient, SessionService? sessionService}) {
    if (apiClient != null || sessionService != null) {
      return ChallengeSyncService._withDependencies(
        apiClient ?? ApiClient(),
        sessionService ?? SessionService(),
      );
    }
    return _instance;
  }

  final ApiClient _apiClient;
  final SessionService _sessionService;

  ChallengeSyncService._internal()
      : _apiClient = ApiClient(),
        _sessionService = SessionService();

  ChallengeSyncService._withDependencies(this._apiClient, this._sessionService);

  static const _sessionChanged = ChallengeSyncResult(
    status: ChallengeSyncStatus.sessionChanged,
    message: 'Esta partida pertenece a la sesión anterior. Sus recompensas '
        'no se aplicaron a la sesión actual.',
  );
  static const _noSession = ChallengeSyncResult(
    status: ChallengeSyncStatus.uncertain,
    message: 'No hay sesión de usuario activa para sincronizar la partida.',
  );

  _RewardSession? _captureSession() {
    final user = _sessionService.currentUser;
    final token = _sessionService.profileToken;
    if (user == null || token == null || token.isEmpty) return null;
    return (identity: _sessionService.sessionIdentity, token: token, user: user);
  }

  bool _isCurrent(_RewardSession session) =>
      identical(session.identity, _sessionService.sessionIdentity) &&
      session.user.id == _sessionService.currentUser?.id;

  EcoPuzzleSubmission createEcoPuzzleSubmission({
    required int errors,
    required int timeSeconds,
  }) {
    final session = _captureSession();
    return EcoPuzzleSubmission._(
      errors,
      timeSeconds,
      () => _submitEcoPuzzle(
        errors: errors,
        timeSeconds: timeSeconds,
        session: session,
      ),
    );
  }

  ChallengeSubmission createSpeedrunSubmission({required int durationSeconds}) {
    final session = _captureSession();
    return ChallengeSubmission._(
      () => _submitSpeedrunShower(durationSeconds: durationSeconds, session: session),
    );
  }

  Future<ChallengeSyncResult> _submitEcoPuzzle({
    required int errors,
    required int timeSeconds,
    required _RewardSession? session,
  }) async {
    if (session == null) return _noSession;
    if (!_isCurrent(session)) return _sessionChanged;
    final user = session.user;

    try {
      final response = await _apiClient.post(
        '/eco/completar',
        {
          'errores': errors,
          'tiempo_segundos': timeSeconds,
        },
        token: session.token,
        allowAutoRetry: false,
      );

      if (!_isCurrent(session)) return _sessionChanged;
      if (response.statusCode == 200 || response.statusCode == 201) {
        final body = jsonDecode(response.body);
        if (body is! Map<String, dynamic>) {
          throw const FormatException('La respuesta no contiene un objeto válido.');
        }
        final rewards = body['recompensas'];
        if (rewards is! Map<String, dynamic>) {
          throw const FormatException('recompensas no contiene un objeto válido.');
        }
        if (rewards['exito'] != true) {
          throw const FormatException('Falta una confirmación válida en recompensas.exito.');
        }

        final xpGanada = _requiredReward(rewards, 'xp_ganada');
        final monedasGanadas = _requiredReward(rewards, 'monedas_ganadas');
        final xpTotal = _requiredReward(rewards, 'total_xp');
        final monedasTotal = _requiredReward(rewards, 'saldo_monedas');
        final nivelActual = rewards['nivel_actual'] as int?;
        final rachaDias = rewards['racha_dias'] as int?;

        await _sessionService.updateRewardsAndXp(
          xp: xpTotal,
          monedas: monedasTotal,
          nivel: nivelActual,
          rachaDias: rachaDias,
          forSession: session.identity,
        );
        if (!_isCurrent(session)) return _sessionChanged;

        return ChallengeSyncResult(
          status: ChallengeSyncStatus.confirmed,
          xpGanada: xpGanada,
          monedasGanadas: monedasGanadas,
          nivelActual: nivelActual ?? user.nivel,
          rachaDias: rachaDias ?? user.rachaDias,
          message: '¡Partida confirmada por el servidor!',
        );
      } else {
        return ChallengeSyncResult(
          status: ChallengeSyncStatus.uncertain,
          message: 'El servidor respondió con código ${response.statusCode}.',
        );
      }
    } on NetworkConnectionException catch (e) {
      if (!_isCurrent(session)) return _sessionChanged;
      debugPrint('⚠️ [ChallengeSyncService] NetworkConnectionException: $e (notSent=${e.isDefinitelyNotSent})');
      if (e.isDefinitelyNotSent) {
        return ChallengeSyncResult(
          status: ChallengeSyncStatus.notSent,
          message: 'Sin conexión a internet. La solicitud no salió del dispositivo.',
        );
      }
      return ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'La conexión se interrumpió durante el envío. No se puede confirmar el registro.',
      );
    } on NetworkTimeoutException catch (e) {
      if (!_isCurrent(session)) return _sessionChanged;
      debugPrint('⚠️ [ChallengeSyncService] NetworkTimeoutException: $e');
      return const ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'Tiempo de espera agotado (15s) sin confirmación del servidor.',
      );
    } on ServerException catch (e) {
      if (!_isCurrent(session)) return _sessionChanged;
      debugPrint('⚠️ [ChallengeSyncService] ServerException: $e');
      return ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'Error en el servidor: ${e.message}',
      );
    } on PreviousSessionUnauthorized {
      return _sessionChanged;
    } on UnauthorizedException catch (e) {
      debugPrint('⚠️ [ChallengeSyncService] UnauthorizedException: $e');
      return ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'Sesión no autorizada o token expirado (${e.message}).',
      );
    } on FormatException catch (e) {
      if (!_isCurrent(session)) return _sessionChanged;
      debugPrint('Respuesta de Eco-Puzzle incompleta o inválida: ${e.message}');
      return const ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'El servidor respondió, pero no se pudieron verificar las recompensas de esta partida.',
      );
    } catch (e) {
      if (!_isCurrent(session)) return _sessionChanged;
      debugPrint('⚠️ [ChallengeSyncService] Error no previsto: $e');
      return ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'No se pudo verificar el resultado de esta partida.',
      );
    }
  }

  static int _requiredReward(Map<String, dynamic> rewards, String field) {
    if (!rewards.containsKey(field)) {
      throw FormatException('Falta el campo $field.');
    }
    final value = rewards[field];
    if (value == null) {
      throw FormatException('El campo $field es nulo.');
    }
    if (value is! int) {
      throw FormatException('El campo $field debe ser un entero.');
    }
    return value;
  }

  /// Sincroniza la ducha completada en Speedrun con el backend.
  Future<ChallengeSyncResult> submitSpeedrunShower({
    required int durationSeconds,
  }) => _submitSpeedrunShower(
    durationSeconds: durationSeconds,
    session: _captureSession(),
  );

  Future<ChallengeSyncResult> _submitSpeedrunShower({
    required int durationSeconds,
    required _RewardSession? session,
  }) async {
    if (session == null) return _noSession;
    if (!_isCurrent(session)) return _sessionChanged;
    final user = session.user;

    final tier = ShowerRules.classify(durationSeconds);
    if (!tier.isValid) {
      try {
        await _apiClient.post(
          '/reto/ducha/finalizar',
          {'user_id': user.id},
          token: session.token,
          allowAutoRetry: false,
        );
      } catch (_) {}
      if (!_isCurrent(session)) return _sessionChanged;
      return const ChallengeSyncResult(
        status: ChallengeSyncStatus.confirmed,
        xpGanada: 0,
        monedasGanadas: 0,
        message: 'Ducha finalizada fuera de rango reglamentario (0 XP).',
      );
    }

    try {
      final response = await _apiClient.post(
        '/reto/ducha/finalizar',
        {'user_id': user.id},
        token: session.token,
        allowAutoRetry: false,
      );

      if (!_isCurrent(session)) return _sessionChanged;
      if (response.statusCode == 200 || response.statusCode == 201) {
        final body = jsonDecode(response.body);
        Map<String, dynamic>? recompensas;
        AchievementItem? unlockedBadge;

        if (body is Map<String, dynamic>) {
          if (body['badge_unlocked'] == true ||
              (body['data'] is Map && (body['data'] as Map)['badge_unlocked'] == true)) {
            unlockedBadge = BadgeService.detectarBadgeDesbloqueado(body);
          }
          if (body['recompensas'] is Map<String, dynamic>) {
            recompensas = body['recompensas'];
          } else if (body['data'] is Map<String, dynamic> &&
              body['data']['recompensas'] is Map<String, dynamic>) {
            recompensas = body['data']['recompensas'];
          } else if (body['data'] is Map<String, dynamic>) {
            recompensas = body['data'];
          }
        }

        if (recompensas != null) {
          final xpGanada = recompensas['xp_ganada'] ??
              recompensas['xp_ganado'] ??
              recompensas['xp'];
          final monedasGanadas =
              recompensas['monedas_ganadas'] ?? recompensas['monedas'];
          if (xpGanada is! int || monedasGanadas is! int ||
              xpGanada != tier.xp || monedasGanadas != tier.coins) {
            return const ChallengeSyncResult(
              status: ChallengeSyncStatus.uncertain,
              message: 'Las recompensas del servidor no coinciden con el tiempo de la ducha.',
            );
          }

          bool bonusConstancia = false;
          int bonusXp = 0;
          int bonusMonedas = 0;
          if (recompensas['bonus_constancia'] == true ||
              body['bonus_constancia'] == true ||
              recompensas['bonus_diario'] == true) {
            bonusConstancia = true;
            bonusXp = 30;
            bonusMonedas = 5;
          }

          final totalToApplyXp = xpGanada + (bonusConstancia ? bonusXp : 0);
          final totalToApplyMonedas = monedasGanadas + (bonusConstancia ? bonusMonedas : 0);

          final int? totalXp = recompensas['total_xp'];
          final int? saldoMonedas = recompensas['saldo_monedas'];
          final int? nivelActual = recompensas['nivel_actual'];
          final int? rachaDias = recompensas['racha_dias'];

          // Actualizar SessionService EXCLUSIVAMENTE con datos confirmados del backend
          await _sessionService.updateRewardsAndXp(
            xp: totalXp ?? (user.xp + totalToApplyXp),
            monedas: saldoMonedas ?? (user.monedas + totalToApplyMonedas),
            nivel: nivelActual ?? user.nivel,
            rachaDias: rachaDias ?? user.rachaDias,
            forSession: session.identity,
          );
          if (!_isCurrent(session)) return _sessionChanged;

          // Notificar a la familia si está configurada
          if (user.familyId != null && user.familyId!.isNotEmpty) {
            final durMin = (durationSeconds / 60).toStringAsFixed(1);
            HistoryService.enviarAlertaFamilia(
              familyId: user.familyId!,
              usuarioId: user.id,
              usuarioNombre: user.nombre,
              titulo: '🚿 ¡Eco-Ducha Completada!',
              mensaje: '${user.nombre} completó su ducha en $durMin min y sumó $totalToApplyXp XP al hogar.',
              tipo: 'RETO_COMPLETADO',
              visual: {'icon': 'emoji_events', 'color': '#10B981'},
              payload: {
                'tipo': 'ducha',
                'duracion_segundos': durationSeconds,
                'xp': totalToApplyXp,
                'monedas': totalToApplyMonedas,
              },
            );
          }

          return ChallengeSyncResult(
            status: ChallengeSyncStatus.confirmed,
            xpGanada: xpGanada,
            monedasGanadas: monedasGanadas,
            nivelActual: nivelActual ?? user.nivel,
            rachaDias: rachaDias ?? user.rachaDias,
            bonusConstancia: bonusConstancia,
            bonusXp: bonusXp,
            bonusMonedas: bonusMonedas,
            unlockedBadge: unlockedBadge,
            message: '¡Ducha confirmada por el servidor!',
          );
        }

        return const ChallengeSyncResult(
          status: ChallengeSyncStatus.uncertain,
          message: 'El servidor respondió pero no se encontraron recompensas válidas.',
        );
      } else {
        return ChallengeSyncResult(
          status: ChallengeSyncStatus.uncertain,
          message: 'El servidor respondió con código ${response.statusCode}.',
        );
      }
    } on NetworkConnectionException catch (e) {
      if (!_isCurrent(session)) return _sessionChanged;
      debugPrint('⚠️ [ChallengeSyncService] NetworkConnectionException en Ducha: $e (notSent=${e.isDefinitelyNotSent})');
      if (e.isDefinitelyNotSent) {
        return ChallengeSyncResult(
          status: ChallengeSyncStatus.notSent,
          message: 'Sin conexión a internet. La solicitud no salió del dispositivo.',
        );
      }
      return ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'La conexión se interrumpió al enviar el registro de ducha.',
      );
    } on NetworkTimeoutException catch (e) {
      if (!_isCurrent(session)) return _sessionChanged;
      debugPrint('⚠️ [ChallengeSyncService] NetworkTimeoutException en Ducha: $e');
      return const ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'Tiempo de espera agotado (15s) al registrar ducha.',
      );
    } on ServerException catch (e) {
      if (!_isCurrent(session)) return _sessionChanged;
      debugPrint('⚠️ [ChallengeSyncService] ServerException en Ducha: $e');
      return ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'Error en el servidor: ${e.message}',
      );
    } on PreviousSessionUnauthorized {
      return _sessionChanged;
    } on UnauthorizedException catch (e) {
      debugPrint('⚠️ [ChallengeSyncService] UnauthorizedException en Ducha: $e');
      return ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'Sesión no autorizada o token expirado (${e.message}).',
      );
    } catch (e) {
      if (!_isCurrent(session)) return _sessionChanged;
      debugPrint('⚠️ [ChallengeSyncService] Error no previsto en Ducha: $e');
      if (ApiClient.isDefinitelyNotSent(e)) {
        return const ChallengeSyncResult(
          status: ChallengeSyncStatus.notSent,
          message: 'Sin conexión de red verificable.',
        );
      }
      return ChallengeSyncResult(
        status: ChallengeSyncStatus.uncertain,
        message: 'Resultado incierto: $e',
      );
    }
  }
}
