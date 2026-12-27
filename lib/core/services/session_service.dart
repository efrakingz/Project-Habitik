import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../data/models/user.dart';
import 'api_client.dart';
import 'background_service.dart';
import 'notification_service.dart';
import 'socket_service.dart';

class SessionService {
  static final SessionService _instance = SessionService._internal();
  factory SessionService() => _instance;
  SessionService._internal();

  SharedPreferences? _prefs;
  final ValueNotifier<UserProfile?> currentUserNotifier = ValueNotifier<UserProfile?>(null);

  // Credential published together with the active profile.
  String? _profileToken;
  String? get profileToken => _profileToken;

  // La identidad cambia al volver a autenticarse, incluso con el mismo JWT.
  Object _sessionIdentity = Object();
  Object get sessionIdentity => _sessionIdentity;

  void _invalidateSessionIdentity() {
    _sessionIdentity = Object();
    _profileToken = null;
  }

  void _publishSession(UserProfile? profile, String? token) {
    _sessionIdentity = Object();
    _profileToken = token;
    currentUserNotifier.value = profile;
  }

  String? get token => _prefs?.getString('token_jwt');
  UserProfile? get currentUser => currentUserNotifier.value;

  /// Inicializa SharedPreferences y carga la sesión guardada si existe.
  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    await loadSession();
  }

  /// Guarda los datos de sesión en SharedPreferences.
  Future<void> saveSession({
    required String token,
    required UserProfile profile,
  }) async {
    _invalidateSessionIdentity();
    UserProfile enriched = profile;
    // Si el perfil trae familyName, guardarlo en caché por familyId
    if (profile.familyName != null && profile.familyName!.isNotEmpty && profile.familyId != null) {
      await _prefs?.setString('fam_name_${profile.familyId}', profile.familyName!);
    } else if (profile.familyId != null && profile.familyId!.isNotEmpty) {
      final cachedName = _prefs?.getString('fam_name_${profile.familyId}') ?? 'Hogar Familiar';
      enriched = profile.copyWith(familyName: cachedName);
    }

    if (enriched.onboardingCompleted) {
      await setOnboardingCompleted(true);
    }

    await _prefs?.setString('token_jwt', token);
    await _prefs?.setString('user_profile', jsonEncode(enriched.toJson()));
    _publishSession(enriched, token);

    // Conectar a la sala familiar de notificaciones en tiempo real y persistir en background de forma asíncrona
    if (enriched.familyId != null && enriched.familyId!.isNotEmpty) {
      await _prefs?.setString('bg_family_id', enriched.familyId!);
      await _prefs?.setString('bg_user_id', enriched.id);
      await _prefs?.setString('bg_backend_url', ApiClient.baseUrl);

      // Lanzar en segundo plano para que la navegación de login sea instantánea
      unawaited(BackgroundServiceManager.conectarFamilia(
        enriched.familyId!,
        userId: enriched.id,
        backendUrl: ApiClient.baseUrl,
      ));
      SocketService.initSocket(enriched.familyId!, (data) async {
        debugPrint('🔔 [SessionService] Notificación recibida para la familia: ${data['titulo']}');
        try {
          final String notifKey = '${data['id'] ?? data['titulo']}_${data['tipo'] ?? 'ALERTA'}';
          final int notifId = notifKey.hashCode.abs() % 100000;
          final String sender = data['usuario_nombre'] ?? data['sender_name'] ?? 'Familiar';
          final String titulo = '${data['titulo'] ?? data['title'] ?? 'Alerta Familiar'}';
          final String cuerpo = '${data['mensaje'] ?? data['desc_text'] ?? 'Nueva notificación'}';

          await NotificationService.mostrarNotificacionSistema(
            id: notifId,
            titulo: '$sender: $titulo',
            cuerpo: cuerpo,
            tipo: data['tipo'],
            deduplicationKey: notifKey,
            payload: jsonEncode(data),
          );
        } catch (e) {
          debugPrint('⚠️ Error mostrando notificación en primer plano: $e');
        }
      });
    }
  }

  /// Guarda el último email utilizado para recordar al usuario de forma segura.
  Future<void> saveLastEmail(String email) async {
    await _prefs?.setString('last_email', email);
    // Eliminar claves legadas inseguras si existiesen en el dispositivo
    await _prefs?.remove('temp_pwd');
    await _prefs?.remove('temp_email');
  }

  String? get lastEmail => _prefs?.getString('last_email');

  @Deprecated('No guardar contraseñas en almacenamiento no seguro. Usar saveLastEmail.')
  Future<void> saveCredentials(String email, [String? pwd]) async {
    await saveLastEmail(email);
  }

  /// Evalúa si el token JWT ya expiró o expira en los próximos 2 minutos
  bool isTokenExpired(String? jwtToken) {
    if (jwtToken == null || jwtToken.isEmpty) return true;
    try {
      final parts = jwtToken.split('.');
      if (parts.length != 3) return true;
      final payload = parts[1];
      final normalized = base64Url.normalize(payload);
      final resp = utf8.decode(base64Url.decode(normalized));
      final payloadMap = jsonDecode(resp);
      if (payloadMap is Map && payloadMap.containsKey('exp')) {
        final expSec = payloadMap['exp'] as int;
        final expDate = DateTime.fromMillisecondsSinceEpoch(expSec * 1000);
        // Margen de gracia de 2 minutos
        return DateTime.now().add(const Duration(minutes: 2)).isAfter(expDate);
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  /// Intento de refresco de sesión transparente (se conectará a refresh token cuando el backend lo exponga)
  Future<bool> silentRelogin() async {
    return false;
  }

  /// Carga la sesión desde la memoria local con renovación preventiva.
  Future<void> loadSession() async {
    _invalidateSessionIdentity();
    final tokenStr = _prefs?.getString('token_jwt');
    final profileStr = _prefs?.getString('user_profile');

    if (tokenStr != null && profileStr != null) {
      try {
        final profileMap = jsonDecode(profileStr) as Map<String, dynamic>;
        var p = UserProfile.fromJson(profileMap);
        if (p.badgeDestacado == null) {
          final cachedBadge = _prefs?.getString('badge_destacado_${p.id}');
          if (cachedBadge != null) {
            p = p.copyWith(badgeDestacado: cachedBadge);
          }
        }
        if ((p.familyName == null || p.familyName!.isEmpty) && p.familyId != null) {
          final cachedName = _prefs?.getString('fam_name_${p.familyId}') ?? 'Hogar Familiar';
          p = p.copyWith(familyName: cachedName);
        }

        // Si el token expiró o está por vencer, intentar re-login silencioso de fondo
        if (isTokenExpired(tokenStr)) {
          final refreshed = await silentRelogin();
          if (!refreshed) {
            // Si no hay red, mantener el perfil para modo offline sin desloguear
            _publishSession(p, tokenStr);
          }
        } else {
          _publishSession(p, tokenStr);
        }

        // Conectar a la sala familiar si existe sesión válida
        if (p.familyId != null && p.familyId!.isNotEmpty) {
          await _prefs?.setString('bg_family_id', p.familyId!);
          await _prefs?.setString('bg_user_id', p.id);
          await _prefs?.setString('bg_backend_url', ApiClient.baseUrl);

          await BackgroundServiceManager.conectarFamilia(
            p.familyId!,
            userId: p.id,
            backendUrl: ApiClient.baseUrl,
          );
          // Conectar socket en primer plano para eventos reactivos de la UI
          SocketService.initSocket(p.familyId!);
        }
      } catch (e) {
        final refreshed = await silentRelogin();
        if (!refreshed) {
          await clearSession();
        }
      }
    } else {
      _publishSession(null, null);
    }
  }

  /// Elimina los datos de sesión activa preservando preferencias de hardware
  Future<void> clearSession() async {
    _publishSession(null, null);
    SocketService.disconnect();
    await Future.wait([
      if (_prefs case final prefs?) ...[
        for (final key in ['token_jwt', 'user_profile', 'temp_email', 'temp_pwd', 'bg_family_id', 'bg_user_id'])
          prefs.remove(key),
      ],
      BackgroundServiceManager.detenerServicio(),
    ]);
  }

  /// Retorna verdadero si hay una sesión activa en memoria
  bool get hasSession => currentUser != null;

  /// Retorna verdadero si el onboarding está completado
  bool get isOnboardingCompleted {
    final userId = currentUser?.id;
    if (userId == null) return false;
    if (currentUser?.onboardingCompleted == true) return true;
    return _prefs?.getBool('ob_completed_$userId') ?? false;
  }

  Future<void> setOnboardingCompleted(bool completed) async {
    final userId = currentUser?.id;
    if (userId != null) {
      await _prefs?.setBool('ob_completed_$userId', completed);
    }
  }

  String getOnboardingRole() {
    final userId = currentUser?.id;
    if (userId == null) return 'jefe';
    final dbRol = currentUser?.rol.toLowerCase() ?? '';
    if (dbRol == 'miembro') return 'miembro';
    return _prefs?.getString('ob_role_$userId') ?? 'jefe';
  }

  /// Actualiza y persiste el perfil del usuario activo en memoria y almacenamiento local.
  Future<void> saveUserProfile(UserProfile updated) async {
    var enriched = updated;
    final current = currentUser;
    if (current != null) {
      enriched = current.copyWith(
        nombre: updated.nombre.isNotEmpty ? updated.nombre : current.nombre,
        avatarColor: updated.avatarColor.isNotEmpty ? updated.avatarColor : current.avatarColor,
        avatarLetra: updated.avatarLetra.isNotEmpty ? updated.avatarLetra : current.avatarLetra,
        avatarUrl: updated.avatarUrl ?? current.avatarUrl,
        email: updated.email ?? current.email,
        rol: updated.rol.isNotEmpty ? updated.rol : current.rol,
        familyId: updated.familyId ?? current.familyId,
        xp: updated.xp >= 0 ? updated.xp : current.xp,
        nivel: updated.nivel > 0 ? updated.nivel : current.nivel,
        monedas: updated.monedas >= 0 ? updated.monedas : current.monedas,
        rachaDias: updated.rachaDias >= 0 ? updated.rachaDias : current.rachaDias,
        familyName: (updated.familyName != null && updated.familyName!.isNotEmpty) ? updated.familyName : current.familyName,
        badgeDestacado: updated.badgeDestacado ?? current.badgeDestacado,
      );
    }
    if ((enriched.familyName == null || enriched.familyName!.isEmpty) && enriched.familyId != null) {
      final cachedName = _prefs?.getString('fam_name_${enriched.familyId}') ?? 'Hogar Familiar';
      enriched = enriched.copyWith(familyName: cachedName);
    }
    await _prefs?.setString('user_profile', jsonEncode(enriched.toJson()));
    currentUserNotifier.value = enriched;
  }

  Future<void> updateRewardsAndXp({
    int? xp,
    int? monedas,
    int? nivel,
    int? rachaDias,
    Object? forSession,
  }) async {
    if (forSession != null && !identical(forSession, _sessionIdentity)) return;
    final current = currentUser;
    if (current == null) return;
    final updated = current.copyWith(
      xp: xp ?? current.xp,
      monedas: monedas ?? current.monedas,
      nivel: nivel ?? current.nivel,
      rachaDias: rachaDias ?? current.rachaDias,
    );
    await _prefs?.setString('user_profile', jsonEncode(updated.toJson()));
    if (forSession != null && !identical(forSession, _sessionIdentity)) return;
    currentUserNotifier.value = updated;
  }

  Future<void> setOnboardingRole(String role) async {
    final userId = currentUser?.id;
    if (userId != null) {
      await _prefs?.setString('ob_role_$userId', role.toLowerCase());
    }
  }

  /// Retorna la clave del badge destacado del usuario actual
  String? get badgeDestacado {
    final userId = currentUser?.id;
    if (userId == null) return currentUser?.badgeDestacado;
    return currentUser?.badgeDestacado ?? _prefs?.getString('badge_destacado_$userId');
  }

  /// Establece o remueve el badge destacado del usuario actual
  Future<void> setBadgeDestacado(String? badgeKey) async {
    final current = currentUser;
    if (current == null) return;
    if (badgeKey != null && badgeKey.isNotEmpty) {
      await _prefs?.setString('badge_destacado_${current.id}', badgeKey);
    } else {
      await _prefs?.remove('badge_destacado_${current.id}');
    }
    final updated = current.copyWith(badgeDestacado: badgeKey);
    await _prefs?.setString('user_profile', jsonEncode(updated.toJson()));
    currentUserNotifier.value = updated;
  }

  /// Consulta el perfil más reciente desde el backend y actualiza la sesión reactiva
  Future<UserProfile?> refreshUserProfile() async {
    final current = currentUser;
    if (current == null) return null;
    try {
      final response = await ApiClient().get('/auth/perfil/${current.id}');
      if (response.statusCode == 200) {
        final jsonResponse = jsonDecode(response.body);
        if (jsonResponse['ok'] == true && jsonResponse['data'] != null) {
          final updatedUser = UserProfile.fromJson(jsonResponse['data']);
          await updateRewardsAndXp(
            xp: updatedUser.xp,
            monedas: updatedUser.monedas,
            nivel: updatedUser.nivel,
            rachaDias: updatedUser.rachaDias,
          );
          return currentUserNotifier.value;
        }
      }
    } catch (e) {
      debugPrint('⚠️ [SessionService] Error al refrescar perfil: $e');
    }
    return current;
  }
}
