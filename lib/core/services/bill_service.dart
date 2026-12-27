import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/models/bill_record.dart';
import 'api_client.dart';
import 'session_service.dart';

class BillService {
  static final BillService _instance = BillService._(ApiClient());
  factory BillService() => _instance;

  @visibleForTesting
  BillService.testing(ApiClient apiClient) : this._(apiClient);

  BillService._(this._apiClient) {
    _session.currentUserNotifier.addListener(_onSessionChanged);
  }

  final ApiClient _apiClient;
  final _session = SessionService();
  final billsNotifier = ValueNotifier<List<BillRecord>>(const []);
  List<BillRecord> get bills => billsNotifier.value;

  String? _visibleKey;
  int _sessionVersion = 0;
  int _nextId = 0;
  Future<void>? _storageQueue;

  // The legacy key has no verified owner and is deliberately never opened.
  String? get _accountKey {
    final id = _session.currentUser?.id;
    if (id == null || id.trim().isEmpty) return null;
    final server = ApiClient.baseUrl.replaceFirst(RegExp(r'/+$'), '');
    return 'habitik_bills_history_v2_${base64Url.encode(utf8.encode(jsonEncode([server, id])))}';
  }

  void _onSessionChanged() {
    final key = _accountKey;
    if (key == _visibleKey) return;
    _visibleKey = key;
    _sessionVersion++;
    billsNotifier.value = const [];
    if (key != null) unawaited(loadBills());
  }

  Future<void> init() async {
    await loadBills();
  }

  bool _isCurrent(String key, int version, String? token) =>
      _accountKey == key &&
      _sessionVersion == version &&
      _session.profileToken == token;

  Future<T> _withStorage<T>(Future<T> Function() action) {
    final previous = _storageQueue;
    final operation = previous == null
        ? Future<T>.microtask(action)
        : previous.then((_) => action());
    late final Future<void> tail;
    void release() {
      if (identical(_storageQueue, tail)) _storageQueue = null;
    }

    tail = operation.then<void>(
      (_) => release(),
      onError: (Object _, StackTrace _) => release(),
    );
    _storageQueue = tail;
    return operation;
  }

  List<BillRecord> _read(SharedPreferences prefs, String key) {
    final saved = prefs.getString(key);
    if (saved == null) return [];
    final entries = jsonDecode(saved) as List<dynamic>;
    return entries
        .map((entry) => BillRecord.fromJson(entry as Map<String, dynamic>))
        .toList();
  }

  Future<void> _write(
    SharedPreferences prefs,
    String key,
    List<BillRecord> records,
  ) async {
    try {
      final saved = await prefs.setString(
        key,
        jsonEncode(records.map((bill) => bill.toJson()).toList()),
      );
      if (!saved) {
        throw StateError('No se pudo guardar la boleta en este dispositivo.');
      }
    } catch (_) {
      // SharedPreferences updates its in-memory cache before the disk write.
      await prefs.reload();
      rethrow;
    }
    _publish(key, records);
  }

  void _publish(String key, List<BillRecord> records) {
    if (key == _accountKey && key == _visibleKey) {
      billsNotifier.value = List.unmodifiable(records);
    }
  }

  Future<List<BillRecord>> loadBills() async {
    final key = _accountKey;
    if (key == null) return const [];
    if (_visibleKey != key) {
      _visibleKey = key;
      _sessionVersion++;
      billsNotifier.value = const [];
    }
    final version = _sessionVersion;
    final token = _session.profileToken;
    try {
      final prefs = await SharedPreferences.getInstance();
      await _withStorage(() async {
        if (_isCurrent(key, version, token)) _publish(key, _read(prefs, key));
      });
      if (!_isCurrent(key, version, token)) return const [];
      if (token == null || token.isEmpty) return bills;

      final response = await _apiClient
          .get('/bills', isRetry: true, token: token)
          .timeout(const Duration(seconds: 3));
      if (response.statusCode < 200 || response.statusCode >= 300) return bills;
      final body = jsonDecode(response.body);
      final remote = body is Map ? body['data'] : body;
      if (remote is List) {
        await _withStorage(() async {
          if (!_isCurrent(key, version, token)) return;
          final records = _read(prefs, key);
          final knownIds = records
              .map((r) => r.serverId)
              .whereType<String>()
              .toSet();
          var changed = false;
          for (final item in remote.whereType<Map<String, dynamic>>()) {
            final id = _serverId(item);
            if (id == null || !knownIds.add(id)) continue;
            records.add(
              BillRecord.fromJson(item).copyWith(
                id: 'remote:$id',
                serverId: id,
                syncStatus: BillSyncStatus.confirmed,
              ),
            );
            changed = true;
          }
          if (changed) await _write(prefs, key, records);
        });
      }
    } catch (_) {
      // A failed refresh never replaces the account's local history.
    }
    return _isCurrent(key, version, token) ? bills : const [];
  }

  static String? _serverId(Map<String, dynamic> body) {
    if (body['ok'] == false ||
        body['success'] == false ||
        body['exito'] == false ||
        body['error'] != null && body['error'] != false) {
      return null;
    }
    final id = body['id'];
    if (id is int && id > 0) return id.toString();
    if (id is String && id.trim().isNotEmpty) return id.trim();
    return null;
  }

  Future<BillRecord> registerBill(BillRecord bill) async {
    final key = _accountKey;
    if (key == null) throw StateError('Inicia sesión para guardar una boleta.');
    if (_visibleKey != key) {
      _visibleKey = key;
      _sessionVersion++;
      billsNotifier.value = const [];
    }
    final version = _sessionVersion;
    final token = _session.profileToken;
    if (!bill.consumo.isFinite ||
        bill.consumo <= 0 ||
        bill.monto <= 0 ||
        bill.periodoHasta.isBefore(bill.periodoDesde)) {
      throw const FormatException(
        'Revisa el consumo, el monto y las fechas de la boleta.',
      );
    }
    Map<String, dynamic>? payload;
    try {
      payload = bill.toBackendPayload();
    } on ArgumentError {
      // A provider entered in onboarding may not have a backend code.
    }
    final request = payload;
    final prefs = await SharedPreferences.getInstance();
    final record = bill.copyWith(
      id: bill.id.isEmpty
          ? 'bill_${DateTime.now().microsecondsSinceEpoch}_${_nextId++}'
          : bill.id,
      syncStatus: BillSyncStatus.local,
    );
    final (saved, send) = await _withStorage(() async {
      if (!_isCurrent(key, version, token)) {
        throw StateError('La sesión cambió antes de guardar la boleta.');
      }
      final records = _read(prefs, key);
      for (final existing in records) {
        if (existing.id == record.id) return (existing, false);
        if (request != null &&
            existing.syncStatus == BillSyncStatus.uncertain &&
            _sameRequest(existing, request)) {
          return (existing, false);
        }
      }
      final canSend = request != null && token != null && token.isNotEmpty;
      // Persist uncertainty before issuing POST so a process restart cannot
      // make an interrupted request look safe to send again.
      final initial = canSend
          ? record.copyWith(syncStatus: BillSyncStatus.uncertain)
          : record;
      records.insert(0, initial);
      await _write(prefs, key, records);
      return (initial, canSend);
    });
    if (!send) return saved;

    var result = saved;
    if (!_isCurrent(key, version, token)) {
      result = record;
    } else {
      try {
        final response = await _apiClient.post(
          '/bills',
          request!,
          token: token,
          allowAutoRetry: false,
        );
        if (response.statusCode >= 200 && response.statusCode < 300) {
          final body = jsonDecode(response.body);
          if (body is Map<String, dynamic>) {
            final id = _serverId(body);
            if (id != null) {
              result = record.copyWith(
                syncStatus: BillSyncStatus.confirmed,
                serverId: id,
              );
            }
          }
        } else if (_rejected(response.statusCode)) {
          result = record;
        }
      } on NetworkConnectionException catch (error) {
        if (error.isDefinitelyNotSent) result = record;
      } on UnauthorizedException {
        result = record;
      } on ForbiddenException {
        result = record;
      } on GoneException {
        result = record;
      } on ServerException catch (error) {
        if (_rejected(error.statusCode)) result = record;
      } catch (_) {
        // Timeout, unexpected HTTP errors and malformed success stay uncertain.
      }
    }
    if (identical(result, saved)) return saved;

    try {
      return await _withStorage(() async {
        final records = _read(prefs, key);
        final index = records.indexWhere((bill) => bill.id == saved.id);
        if (index < 0) return saved;
        records[index] = result;
        if (result.serverId != null) {
          records.removeWhere((bill) => bill.id == 'remote:${result.serverId}');
        }
        await _write(prefs, key, records);
        return result;
      });
    } catch (_) {
      // The durable copy still says uncertain. Never invite a second POST.
      return saved;
    }
  }

  bool _rejected(int? code) => const {400, 401, 403, 410, 422}.contains(code);

  bool _sameRequest(BillRecord existing, Map<String, dynamic> request) {
    try {
      final previous = existing.toBackendPayload();
      return request.entries.every(
        (field) =>
            field.key == 'entry_source' || previous[field.key] == field.value,
      );
    } on ArgumentError {
      return false;
    }
  }

  @visibleForTesting
  void dispose() {
    _session.currentUserNotifier.removeListener(_onSessionChanged);
    _visibleKey = null;
    _sessionVersion++;
    billsNotifier.dispose();
  }
}
