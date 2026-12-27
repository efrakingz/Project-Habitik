import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/models/achievement.dart';
import '../../data/models/family_member.dart';
import '../../data/models/user.dart';
import 'api_client.dart';
import 'session_service.dart';

enum BadgeSource { remote, cache, local }

class BadgeCatalog {
  const BadgeCatalog(this.source, this.logros, {this.nivelActual});

  final BadgeSource source;
  final List<AchievementItem> logros;
  final int? nivelActual;
}

class ReclamarLogroResult {
  const ReclamarLogroResult({
    this.exito = false,
    this.incierto = false,
    this.monedasGanadas,
    this.saldoMonedas,
    required this.mensaje,
  });

  final bool exito;
  final bool incierto;
  final int? monedasGanadas;
  final int? saldoMonedas;
  final String mensaje;
}

typedef _BadgeSession = ({
  String id,
  String? token,
  String server,
  int version,
});

class BadgeService {
  static final BadgeService _instance = BadgeService._(
    ApiClient(),
    http.Client(),
  );
  factory BadgeService() => _instance;

  @visibleForTesting
  BadgeService.testing(ApiClient api, http.Client profileClient)
    : this._(api, profileClient);

  BadgeService._(this._api, this._profileClient) {
    _onSessionChanged();
    _session.currentUserNotifier.addListener(_onSessionChanged);
  }

  final ApiClient _api;
  final http.Client _profileClient;
  final _session = SessionService();
  String? _account;
  String? _token;
  int _sessionVersion = 0;
  int _claimRevision = 0;
  final _claiming = <_BadgeSession>{};
  final _saving = <_BadgeSession>{};
  final _uncertainClaims = <String>{};
  final _confirmedClaims = <String>{};

  void _onSessionChanged() {
    final account = _session.currentUser?.id;
    final token = _session.profileToken;
    if (account == _account && token == _token) return;
    _account = account;
    _token = token;
    _sessionVersion++;
    _uncertainClaims.clear();
    _confirmedClaims.clear();
  }

  _BadgeSession get _scope => (
    id: _session.currentUser?.id ?? '',
    token: _session.profileToken,
    server: ApiClient.baseUrl,
    version: _sessionVersion,
  );

  @visibleForTesting
  void dispose() {
    _session.currentUserNotifier.removeListener(_onSessionChanged);
    _profileClient.close();
  }

  Future<List<FamilyMember>> enrichMembers(List<FamilyMember> members) async {
    final scope = _scope;
    final current = _session.currentUser;
    final enriched = await Future.wait(
      members.map((member) async {
        if (current != null && member.id == current.id) {
          return member.copyWith(
            xp: current.xp > 0 ? current.xp : member.xp,
            nivel: current.nivel > 0 ? current.nivel : member.nivel,
            badgeDestacado: current.badgeDestacado,
          );
        }
        if (member.badgeDestacado?.trim().isNotEmpty == true) return member;
        return member.copyWith(
          badgeDestacado: await _fetchMemberBadge(member.id, scope),
        );
      }),
    );
    return scope == _scope ? enriched : [];
  }

  Future<String?> _fetchMemberBadge(String id, _BadgeSession scope) async {
    if (id.isEmpty || scope.token == null || scope != _scope) return null;
    try {
      final response = await _api.get(
        '/auth/perfil/${Uri.encodeComponent(id)}',
        token: scope.token,
        isRetry: true,
      );
      final profile = _dataObject(jsonDecode(utf8.decode(response.bodyBytes)));
      final direct = _featuredValue(profile);
      if (direct != null) return direct;
      final avatar = profile?['avatar'];
      final avatarData = avatar is String ? jsonDecode(avatar) : avatar;
      if (avatarData is Map<String, dynamic>) {
        final nested = _featuredValue(avatarData);
        if (nested != null) return nested;
      }
    } catch (_) {}
    if (scope != _scope) return null;
    try {
      final response = await _api.get(
        '/logros/${Uri.encodeComponent(id)}',
        token: scope.token,
        isRetry: true,
      );
      final logros = _badgeList(jsonDecode(utf8.decode(response.bodyBytes)));
      for (final item in logros) {
        if (item is Map &&
            (item['destacado'] == true ||
                item['es_destacado'] == true ||
                item['selected'] == true)) {
          return _nonEmptyString(
            item['codigo'] ?? item['key'] ?? item['id'] ?? item['titulo'],
          );
        }
      }
    } catch (_) {}
    return null;
  }

  static String? _featuredValue(Map<String, dynamic>? json) => _nonEmptyString(
    json?['badge_destacado'] ??
        json?['badgeDestacado'] ??
        json?['insignia_destacada'] ??
        json?['badge'],
  );

  Future<BadgeCatalog> fetchBadges(String userId) async {
    final scope = _scope;
    final reference = BadgeCatalog(
      BadgeSource.local,
      AchievementItem.officialCatalog,
    );
    if (userId.isEmpty || userId != scope.id || scope.token == null) {
      return reference;
    }

    final cacheKey =
        'cached_badges_v2_${base64Url.encode(utf8.encode(jsonEncode([scope.server, userId])))}';
    final claimRevision = _claimRevision;
    try {
      final response = await _api.get(
        '/logros/${Uri.encodeComponent(userId)}',
        token: scope.token,
        isRetry: true,
      );
      if (response.statusCode != 200) {
        throw const FormatException('Estado HTTP inesperado');
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final logros = _parseBadges(decoded);
      final root = decoded is Map ? decoded : null;
      final data = root?['data'];
      final nivel = _nonNegativeInt(
        root?['nivel_actual'] ?? (data is Map ? data['nivel_actual'] : null),
      );

      if (scope != _scope) return reference;
      if (claimRevision == _claimRevision && !_claiming.contains(scope)) {
        for (final badge in logros) {
          if (badge.id case final id?) {
            _uncertainClaims.remove(id);
            if (badge.reclamado) _confirmedClaims.add(id);
          }
        }
      }
      try {
        final prefs = await SharedPreferences.getInstance();
        if (scope != _scope) return reference;
        await prefs.setString(
          cacheKey,
          jsonEncode(logros.map((badge) => badge.toJson()).toList()),
        );
      } catch (error) {
        debugPrint('No se pudo guardar la copia de medallas: $error');
      }
      if (nivel != null && nivel > 0 && nivel != _session.currentUser?.nivel) {
        await _updateProfile(
          scope,
          (current) => current.copyWith(nivel: nivel),
        );
      }
      if (scope != _scope) return reference;
      return BadgeCatalog(BadgeSource.remote, logros, nivelActual: nivel);
    } catch (error) {
      debugPrint('No se pudo consultar la vitrina de medallas: $error');
      if (scope != _scope) return reference;
      try {
        final prefs = await SharedPreferences.getInstance();
        if (scope != _scope) return reference;
        final cached = prefs.getString(cacheKey);
        if (cached != null) {
          return BadgeCatalog(
            BadgeSource.cache,
            _parseBadges(jsonDecode(cached)),
          );
        }
      } catch (error) {
        debugPrint('No se pudo leer la copia de medallas: $error');
      }
      return reference;
    }
  }

  static List<dynamic> _badgeList(dynamic decoded) {
    if (decoded is List) return decoded;
    if (decoded is Map && decoded['ok'] != false && decoded['exito'] != false) {
      if (decoded['logros'] case final List list) return list;
      if (decoded['data'] case final List list) return list;
      if (decoded['data'] case final Map data
          when data['ok'] != false && data['exito'] != false) {
        if (data['logros'] case final List list) return list;
      }
    }
    throw const FormatException('Falta la lista de medallas');
  }

  static List<AchievementItem> _parseBadges(dynamic decoded) {
    return _badgeList(decoded)
        .map((item) {
          if (item is! Map<String, dynamic> ||
              _achievementIdentity(item) == null ||
              _nonEmptyString(item['titulo'] ?? item['nombre']) == null ||
              item['desbloqueado'] is! bool ||
              item['reclamado'] is! bool) {
            throw const FormatException(
              'Medalla sin identidad, título o estado válido',
            );
          }
          return AchievementItem.fromJson(item);
        })
        .toList(growable: false);
  }

  Future<ReclamarLogroResult> reclamarRecompensa(
    String logroId, {
    required String userId,
  }) async {
    final scope = _scope;
    const sessionChanged = ReclamarLogroResult(
      mensaje: 'La sesión cambió. Abre la vitrina de tu cuenta.',
    );
    if (userId.isEmpty || userId != scope.id || scope.token == null) {
      return sessionChanged;
    }
    if (logroId.trim().isEmpty) {
      return const ReclamarLogroResult(
        mensaje: 'La medalla no tiene un identificador de reclamo.',
      );
    }
    if (_confirmedClaims.contains(logroId)) {
      return const ReclamarLogroResult(
        mensaje: 'Esta recompensa ya figura como reclamada.',
      );
    }
    if (_uncertainClaims.contains(logroId)) {
      return const ReclamarLogroResult(
        incierto: true,
        mensaje: 'Actualiza la vitrina para comprobar el estado del reclamo.',
      );
    }
    if (!_claiming.add(scope)) {
      return const ReclamarLogroResult(mensaje: 'Ya hay un reclamo en curso.');
    }

    ReclamarLogroResult uncertain(String message) {
      if (scope != _scope) return sessionChanged;
      _claimRevision++;
      _uncertainClaims.add(logroId);
      return ReclamarLogroResult(
        incierto: true,
        mensaje: '$message Actualiza la vitrina antes de volver a intentarlo.',
      );
    }

    try {
      final response = await _api.post(
        '/logros/reclamar',
        {'logroId': logroId},
        token: scope.token,
        allowAutoRetry: false,
      );
      if (scope != _scope) return sessionChanged;
      if (response.statusCode != 200 && response.statusCode != 201) {
        return uncertain('El servidor no confirmó el reclamo.');
      }

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final data = _dataObject(decoded);
      final gained = _nonNegativeInt(data?['monedas_ganadas']);
      final balance = _nonNegativeInt(data?['saldo_monedas']);
      if (data?['exito'] != true ||
          (decoded is Map &&
              (decoded['ok'] == false || decoded['exito'] == false)) ||
          gained == null ||
          balance == null) {
        return uncertain(
          'La respuesta no confirmó las monedas y el saldo del reclamo.',
        );
      }

      _claimRevision++;
      _confirmedClaims.add(logroId);
      await _updateProfile(
        scope,
        (current) => current.copyWith(monedas: balance),
      );
      if (scope != _scope) return sessionChanged;
      return ReclamarLogroResult(
        exito: true,
        monedasGanadas: gained,
        saldoMonedas: balance,
        mensaje: 'Saldo confirmado por el servidor.',
      );
    } on NetworkTimeoutException {
      return uncertain(
        'Se agotó el tiempo de espera y el reclamo pudo haberse procesado.',
      );
    } on NetworkConnectionException catch (error) {
      if (scope != _scope) return sessionChanged;
      if (!error.isDefinitelyNotSent) {
        return uncertain('La conexión se interrumpió durante el reclamo.');
      }
      return const ReclamarLogroResult(
        mensaje: 'Sin conexión. El reclamo no se envió.',
      );
    } on ServerException catch (error) {
      if (scope != _scope) return sessionChanged;
      if ((error.statusCode ?? 500) >= 500 || error.statusCode == 409) {
        return uncertain(
          'El servidor no pudo confirmar el reclamo (${error.statusCode}).',
        );
      }
      return ReclamarLogroResult(mensaje: error.message);
    } on ForbiddenException catch (error) {
      return ReclamarLogroResult(mensaje: error.message);
    } on UnauthorizedException {
      return sessionChanged;
    } catch (_) {
      return uncertain('No se pudo verificar el resultado del reclamo.');
    } finally {
      _claiming.remove(scope);
    }
  }

  /// El guardado requiere que la respuesta devuelva la selección solicitada.
  Future<bool> guardarDestacado(String userId, String? badgeKey) async {
    final scope = _scope;
    final token = scope.token;
    if (userId.isEmpty ||
        userId != scope.id ||
        token == null ||
        !_saving.add(scope)) {
      return false;
    }
    try {
      final headers = {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Authorization': 'Bearer $token',
      };
      final body = jsonEncode({'badge_destacado': badgeKey});
      // Los métodos PATCH y PUT globales pueden repetir con otro token.
      // Estas rutas legadas se prueban con las credenciales de la operación.
      var response = await _profileClient
          .patch(
            Uri.parse('${scope.server}/auth/perfil'),
            headers: headers,
            body: body,
          )
          .timeout(const Duration(seconds: 15));
      if (scope != _scope) return false;
      if (response.statusCode == 404 || response.statusCode == 405) {
        response = await _profileClient
            .put(
              Uri.parse(
                '${scope.server}/auth/perfil/${Uri.encodeComponent(userId)}',
              ),
              headers: headers,
              body: body,
            )
            .timeout(const Duration(seconds: 15));
      }
      if (scope != _scope ||
          response.statusCode < 200 ||
          response.statusCode >= 300) {
        return false;
      }

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final data = _dataObject(decoded);
      if (decoded is! Map ||
          decoded['ok'] == false ||
          decoded['exito'] == false ||
          data?['ok'] == false ||
          data?['exito'] == false ||
          data?.containsKey('badge_destacado') != true ||
          data?['badge_destacado'] != badgeKey) {
        return false;
      }

      await _updateProfile(
        scope,
        (current) => current.copyWith(
          badgeDestacado: badgeKey,
          clearBadgeDestacado: badgeKey == null,
        ),
        clearLegacyBadge: true,
      );
      return scope == _scope;
    } catch (_) {
      return false;
    } finally {
      _saving.remove(scope);
    }
  }

  Future<void> _updateProfile(
    _BadgeSession scope,
    UserProfile Function(UserProfile) update, {
    bool clearLegacyBadge = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final current = _session.currentUser;
    if (scope != _scope || current == null) return;
    final updated = update(current);
    // Publicar sin cruzar una espera que pueda activar otra cuenta.
    final writes = [
      prefs.setString('user_profile', jsonEncode(updated.toJson())),
      if (clearLegacyBadge) prefs.remove('badge_destacado_${scope.id}'),
    ];
    _session.currentUserNotifier.value = updated;
    try {
      await Future.wait(writes);
    } catch (error) {
      debugPrint(
        'No se pudo guardar el perfil actualizado en el dispositivo: $error',
      );
    }
  }

  static AchievementItem? detectarBadgeDesbloqueado(
    Map<String, dynamic> responseData,
  ) {
    final event = responseData['badge_unlocked'] == true
        ? responseData
        : _dataObject(responseData);
    if (event?['badge_unlocked'] != true) return null;
    final badge = event?['badge_data'] ?? event?['badge'] ?? event?['logro'];
    if (badge is! Map<String, dynamic> ||
        _achievementIdentity(badge) == null ||
        _nonEmptyString(badge['titulo'] ?? badge['nombre']) == null ||
        badge['desbloqueado'] == false) {
      return null;
    }
    return AchievementItem.fromJson(badge).copyWith(desbloqueado: true);
  }

  static Map<String, dynamic>? _dataObject(dynamic decoded) {
    if (decoded is! Map<String, dynamic>) return null;
    if (decoded['data'] case final Map<String, dynamic> data) return data;
    return decoded;
  }

  static String? _achievementIdentity(Map<String, dynamic> json) =>
      _nonEmptyString(json['codigo'] ?? json['key']) ??
      _nonEmptyString(json['id']) ??
      (json['id'] is int ? json['id'].toString() : null);

  static String? _nonEmptyString(dynamic value) {
    if (value is String && value.trim().isNotEmpty && value != 'null') {
      return value;
    }
    return null;
  }

  static int? _nonNegativeInt(dynamic value) {
    final number = switch (value) {
      int n => n,
      String s => int.tryParse(s),
      _ => null,
    };
    return number != null && number >= 0 ? number : null;
  }
}
