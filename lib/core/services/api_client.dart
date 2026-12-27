import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'session_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ApiClient {
  /// IP local configurable por flag de compilación: --dart-define=API_LOCAL_IP=192.168.x.x
  static const String localIp = String.fromEnvironment(
    'API_LOCAL_IP',
    defaultValue: '192.168.1.16',
  );

  /// URL de backend configurable por flag de compilación: --dart-define=API_BASE_URL=https://...
  static const String configuredBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: '',
  );

  /// Servidor backend:
  /// - En Web o Desktop usa localhost:3000.
  /// - En emulador Android usa 10.0.2.2:3000 (el túnel directo de QEMU a localhost de Windows).
  /// - En dispositivos móviles físicos usa la IP local ($localIp:3000).
  static String get localBaseUrl {
    if (kIsWeb) return 'http://localhost:3000';
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return 'http://10.0.2.2:3000';
    }
    return 'http://$localIp:3000';
  }

  static String productionBaseUrl =
      'https://backendhabitik-production-dd43.up.railway.app';

  /// URL activa del backend (prioriza API_BASE_URL si fue inyectada por flag)
  static String baseUrl = configuredBaseUrl.isNotEmpty
      ? configuredBaseUrl
      : productionBaseUrl;

  /// Permite alternar y configurar la URL base del backend
  static void setBaseUrl(String url) {
    baseUrl = url;
  }

    /// Carga la URL personalizada desde SharedPreferences al iniciar la aplicación
  static Future<void> initCustomBaseUrl() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final customUrl = prefs.getString('custom_backend_url');
      if (customUrl != null && customUrl.trim().isNotEmpty) {
        baseUrl = customUrl.trim();
        debugPrint('🌐 [ApiClient] URL personalizada cargada: $baseUrl');
      }
    } catch (_) {}
  }

  /// Guarda y persiste la URL seleccionada (Railway o Local)
  static Future<void> saveCustomBaseUrl(String url) async {
    baseUrl = url.trim();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('custom_backend_url', baseUrl);
      await prefs.setString('bg_backend_url', baseUrl);
      debugPrint('💾 [ApiClient] URL personalizada guardada: $baseUrl');
    } catch (_) {}
  }

  static final ApiClient _instance = ApiClient._internal();
  factory ApiClient() => _instance;
  ApiClient._internal();

  /// Cliente HTTP persistente con connection pooling y keep-alive
  final http.Client _httpClient = http.Client();
  final _sessionService = SessionService();

  static const Duration _timeout = Duration(seconds: 15);

  Map<String, String> _headers([String? token]) {
    final headers = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    final activeToken = token ?? _sessionService.token;
    if (activeToken != null && activeToken.isNotEmpty) {
      headers['Authorization'] = 'Bearer $activeToken';
    }
    return headers;
  }

  bool _canFallbackIp() {
    return baseUrl.contains('10.0.2.2') || baseUrl.contains(localIp);
  }

  void _switchFallbackIp() {
    if (baseUrl.contains('10.0.2.2')) {
      debugPrint('🔄 [ApiClient] Alternando automáticamente a IP de red: http://$localIp:3000');
      baseUrl = 'http://$localIp:3000';
    } else if (baseUrl.contains(localIp) && defaultTargetPlatform == TargetPlatform.android) {
      debugPrint('🔄 [ApiClient] Alternando automáticamente a emulador: http://10.0.2.2:3000');
      baseUrl = 'http://10.0.2.2:3000';
    }
  }

  /// Realiza una petición GET con re-intento transparente si el token caducó
  Future<http.Response> get(String path, {bool isRetry = false, String? token}) async {
    final url = Uri.parse('$baseUrl$path');
    try {
      final response = await _httpClient
          .get(url, headers: _headers(token))
          .timeout(_timeout);
      return await _processResponse(
        response,
        () => get(path, isRetry: true, token: token),
        isRetry,
        scopedToken: token,
      );
    } catch (e) {
      if (e is UnauthorizedException || e is GoneException || e is ForbiddenException || e is ServerException) rethrow;
      if (!isRetry && _canFallbackIp()) {
        _switchFallbackIp();
        return get(path, isRetry: true, token: token);
      }
      if (e is TimeoutException) throw Exception('Tiempo de espera agotado con el servidor ($baseUrl).');
      throw Exception('Error de conexión con el servidor ($baseUrl): $e');
    }
  }

  /// Determina si un error de red ocurrió de forma demostrable antes de que los bytes
  /// de la solicitud salieran del dispositivo (DNS falló, host inalcanzable, sin ruta).
  static bool isDefinitelyNotSent(Object error) {
    final str = error.toString().toLowerCase();
    return str.contains('failed host lookup') ||
        str.contains('no address associated with hostname') ||
        str.contains('network is unreachable') ||
        str.contains('no route to host') ||
        str.contains('connection refused');
  }

  /// Realiza una petición POST con control explícito de reintentos
  Future<http.Response> post(
    String path,
    Map<String, dynamic> body, {
    String? token,
    bool isRetry = false,
    bool allowAutoRetry = false,
  }) async {
    final requestSession = _sessionService.sessionIdentity;
    final url = Uri.parse('$baseUrl$path');
    try {
      final response = await _httpClient
          .post(
            url,
            headers: _headers(token),
            body: jsonEncode(body),
          )
          .timeout(_timeout);
      return await _processResponse(
        response,
        () => post(path, body, token: token, isRetry: true, allowAutoRetry: allowAutoRetry),
        isRetry,
        allowAutoRetry: allowAutoRetry,
        scopedToken: token,
        requestSession: requestSession,
      );
    } catch (e) {
      if (e is UnauthorizedException || e is GoneException || e is ForbiddenException || e is ServerException) rethrow;
      if (allowAutoRetry && !isRetry && _canFallbackIp()) {
        _switchFallbackIp();
        return post(path, body, token: token, isRetry: true, allowAutoRetry: allowAutoRetry);
      }
      if (e is TimeoutException) {
        throw NetworkTimeoutException('Tiempo de espera agotado con el servidor ($baseUrl).', uri: url);
      }
      final notSent = isDefinitelyNotSent(e);
      throw NetworkConnectionException(
        notSent
            ? 'No se pudo establecer conexión con el servidor ($baseUrl).'
            : 'La conexión se interrumpió al comunicar con el servidor ($baseUrl): $e',
        originalError: e,
        uri: url,
        isDefinitelyNotSent: notSent,
      );
    }
  }

  /// Realiza una petición PATCH con re-intento transparente
  Future<http.Response> patch(
    String path,
    Map<String, dynamic> body, {
    bool isRetry = false,
  }) async {
    final url = Uri.parse('$baseUrl$path');
    try {
      final response = await _httpClient
          .patch(
            url,
            headers: _headers(),
            body: jsonEncode(body),
          )
          .timeout(_timeout);
      return await _processResponse(
        response,
        () => patch(path, body, isRetry: true),
        isRetry,
      );
    } catch (e) {
      if (e is UnauthorizedException || e is GoneException || e is ForbiddenException || e is ServerException) rethrow;
      if (!isRetry && _canFallbackIp()) {
        _switchFallbackIp();
        return patch(path, body, isRetry: true);
      }
      if (e is TimeoutException) throw Exception('Tiempo de espera agotado con el servidor ($baseUrl).');
      throw Exception('Error de conexión con el servidor ($baseUrl): $e');
    }
  }

  /// Realiza una petición PUT con re-intento transparente
  Future<http.Response> put(
    String path,
    Map<String, dynamic> body, {
    bool isRetry = false,
  }) async {
    final url = Uri.parse('$baseUrl$path');
    try {
      final response = await _httpClient
          .put(
            url,
            headers: _headers(),
            body: jsonEncode(body),
          )
          .timeout(_timeout);
      return await _processResponse(
        response,
        () => put(path, body, isRetry: true),
        isRetry,
      );
    } catch (e) {
      if (e is UnauthorizedException || e is GoneException || e is ForbiddenException || e is ServerException) rethrow;
      if (!isRetry && _canFallbackIp()) {
        _switchFallbackIp();
        return put(path, body, isRetry: true);
      }
      if (e is TimeoutException) throw Exception('Tiempo de espera agotado con el servidor ($baseUrl).');
      throw Exception('Error de conexión con el servidor ($baseUrl): $e');
    }
  }

  /// Realiza una petición DELETE con re-intento transparente
  Future<http.Response> delete(String path, {bool isRetry = false}) async {
    final url = Uri.parse('$baseUrl$path');
    try {
      final response = await _httpClient
          .delete(url, headers: _headers())
          .timeout(_timeout);
      return await _processResponse(
        response,
        () => delete(path, isRetry: true),
        isRetry,
      );
    } catch (e) {
      if (e is UnauthorizedException || e is GoneException || e is ForbiddenException || e is ServerException) rethrow;
      if (!isRetry && _canFallbackIp()) {
        _switchFallbackIp();
        return delete(path, isRetry: true);
      }
      if (e is TimeoutException) throw Exception('Tiempo de espera agotado con el servidor ($baseUrl).');
      throw Exception('Error de conexión con el servidor ($baseUrl): $e');
    }
  }

  /// Procesa la respuesta HTTP y realiza re-autenticación silenciosa en 401 antes de desloguear
  Future<http.Response> _processResponse(
    http.Response response,
    Future<http.Response> Function() retryAction,
    bool isRetry, {
    bool allowAutoRetry = true,
    String? scopedToken,
    Object? requestSession,
  }) async {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response;
    }

    String errorMsg = 'Error en la solicitud (${response.statusCode})';
    try {
      final data = jsonDecode(response.body);
      if (data is Map && data.containsKey('message')) {
        errorMsg = data['message'];
      }
    } catch (_) {}

    if (response.statusCode == 401) {
      bool sessionChanged() =>
          (requestSession != null &&
              !identical(requestSession, _sessionService.sessionIdentity)) ||
          (scopedToken != null && _sessionService.profileToken != scopedToken);

      if (sessionChanged()) throw PreviousSessionUnauthorized(errorMsg);
      // Intentar re-autenticación silenciosa solo si está explícitamente habilitado el auto-reintento
      if (allowAutoRetry && !isRetry) {
        final relogged = await _sessionService.silentRelogin();
        if (sessionChanged()) throw PreviousSessionUnauthorized(errorMsg);
        if (relogged) {
          // Reintentar la petición original con el nuevo token
          return await retryAction();
        }
      }
      // Si el auto-reintento no está permitido o falló, desloguear y lanzar excepción
      await _sessionService.clearSession();
      throw UnauthorizedException(errorMsg);
    } else if (response.statusCode == 410) {
      throw GoneException(errorMsg);
    } else if (response.statusCode == 403) {
      throw ForbiddenException(errorMsg);
    }

    throw ServerException(errorMsg, statusCode: response.statusCode);
  }
}

/// Error cuando se agota el tiempo de espera (resultado incierto de red)
class NetworkTimeoutException implements Exception {
  final String message;
  final Uri? uri;
  NetworkTimeoutException(this.message, {this.uri});
  @override
  String toString() => message;
}

/// Error de conexión física / socket / DNS
class NetworkConnectionException implements Exception {
  final String message;
  final Object? originalError;
  final Uri? uri;

  /// Verdadero si se garantiza que la solicitud no alcanzó a transmitirse al servidor
  /// (DNS fallido, sin conexión de red local, conexión rechazada antes de handshake).
  final bool isDefinitelyNotSent;

  NetworkConnectionException(
    this.message, {
    this.originalError,
    this.uri,
    this.isDefinitelyNotSent = false,
  });

  @override
  String toString() => message;
}

class UnauthorizedException implements Exception {
  final String message;
  UnauthorizedException(this.message);
  @override
  String toString() => message;
}

/// El servidor rechazó una solicitud de una sesión que ya terminó.
class PreviousSessionUnauthorized extends UnauthorizedException {
  PreviousSessionUnauthorized(super.message);
}

class GoneException implements Exception {
  final String message;
  GoneException(this.message);
  @override
  String toString() => message;
}

class ForbiddenException implements Exception {
  final String message;
  ForbiddenException(this.message);
  @override
  String toString() => message;
}

/// Error de negocio retornado por el servidor (4xx/5xx con mensaje del backend).
/// Se diferencia de los errores de red para no envolver el mensaje en
/// "Error de conexión con el servidor".
class ServerException implements Exception {
  final String message;
  final int? statusCode;
  ServerException(this.message, {this.statusCode});
  @override
  String toString() => message;
}
