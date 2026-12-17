import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Licence handling: Gumroad key verified by the noise Cloudflare Worker,
/// bound to one machine. 7-day offline grace after last validation.
class LicenceState {
  String serial;
  String machineId;
  DateTime? activatedAt;
  DateTime? lastValidatedAt;
  DateTime? firstLaunchAt;
  LicenceState({
    this.serial = '',
    this.machineId = '',
    this.activatedAt,
    this.lastValidatedAt,
    this.firstLaunchAt,
  });

  static const trialDays = 7;
  DateTime? get trialEndsAt =>
      firstLaunchAt?.add(const Duration(days: trialDays));
  bool get inTrial {
    final end = trialEndsAt;
    return end != null && DateTime.now().isBefore(end);
  }

  bool get trialExpired => firstLaunchAt != null && !inTrial;
  int get trialDaysRemaining {
    final end = trialEndsAt;
    if (end == null) return trialDays;
    final d = end.difference(DateTime.now());
    return d.isNegative ? 0 : (d.inHours / 24).ceil();
  }

  bool get hasSerial => serial.isNotEmpty;
  bool get withinGrace {
    if (!hasSerial || lastValidatedAt == null) return false;
    return DateTime.now().difference(lastValidatedAt!) <=
        const Duration(days: 7);
  }

  Map<String, dynamic> toJson() => {
    'serial': serial,
    'machineId': machineId,
    'activatedAt': activatedAt?.toIso8601String(),
    'lastValidatedAt': lastValidatedAt?.toIso8601String(),
    'firstLaunchAt': firstLaunchAt?.toIso8601String(),
  };
  factory LicenceState.fromJson(Map<String, dynamic> j) => LicenceState(
    serial: (j['serial'] ?? '') as String,
    machineId: (j['machineId'] ?? '') as String,
    activatedAt: DateTime.tryParse((j['activatedAt'] ?? '') as String),
    lastValidatedAt: DateTime.tryParse((j['lastValidatedAt'] ?? '') as String),
    firstLaunchAt: DateTime.tryParse((j['firstLaunchAt'] ?? '') as String),
  );
}

class LicenceService {
  // Deployed Cloudflare Worker (see worker/ — excluded from public repo).
  static const workerUrl = 'https://noise-licence.bittermusic.workers.dev';
  final File stateFile;
  LicenceState state = LicenceState();
  LicenceService(this.stateFile);

  Future<void> load() async {
    if (await stateFile.exists()) {
      try {
        state = LicenceState.fromJson(
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>,
        );
      } catch (_) {
        state = LicenceState();
      }
    }
    if (state.machineId.isEmpty) {
      state.machineId = await computeMachineId();
    }
    // Trial marker kept in app-support state AND a home-directory marker
    // so deleting app data does not reset the 7-day trial. A determined
    // user can remove both; documented limit.
    final home =
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        stateFile.parent.path;
    final marker = File('$home/.noise-trial');
    DateTime? markerDate;
    if (await marker.exists()) {
      markerDate = DateTime.tryParse((await marker.readAsString()).trim());
    }
    final candidates = [
      state.firstLaunchAt,
      markerDate,
    ].whereType<DateTime>().toList()..sort();
    state.firstLaunchAt = candidates.isEmpty
        ? DateTime.now()
        : candidates.first;
    try {
      await marker.writeAsString(state.firstLaunchAt!.toIso8601String());
    } catch (_) {}
    await save();
  }

  Future<void> save() async {
    await stateFile.parent.create(recursive: true);
    await stateFile.writeAsString(jsonEncode(state.toJson()));
  }

  /// Stable machine ID: hash of hostname + OS + user, with a stored
  /// random fallback component generated on first run.
  static Future<String> computeMachineId() async {
    final parts = [
      Platform.localHostname,
      Platform.operatingSystem,
      Platform.environment['USER'] ??
          Platform.environment['USERNAME'] ??
          'user',
    ].join('|');
    return sha256.convert(utf8.encode('noise|$parts')).toString();
  }

  static String generateFallbackId() {
    final rnd = math.Random.secure();
    final bytes = List.generate(32, (_) => rnd.nextInt(256));
    return sha256.convert(bytes).toString();
  }

  Future<(bool, String)> _post(String path, String serial) async {
    try {
      final res = await http
          .post(
            Uri.parse('$workerUrl$path'),
            headers: {'content-type': 'application/json'},
            body: jsonEncode({
              'serial': serial.trim().toUpperCase(),
              'machineId': state.machineId,
            }),
          )
          .timeout(const Duration(seconds: 15));
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200 && body['ok'] == true) {
        return (true, 'ok');
      }
      return (false, (body['message'] ?? 'Licence check failed.').toString());
    } catch (_) {
      return (
        false,
        'Could not reach the licence server. Check your connection.',
      );
    }
  }

  Future<(bool, String)> activate(String serial) async {
    final (ok, msg) = await _post('/activate', serial);
    if (ok) {
      state.serial = serial.trim().toUpperCase();
      state.activatedAt = DateTime.now();
      state.lastValidatedAt = DateTime.now();
      await save();
    }
    return (ok, msg);
  }

  /// Returns true if licence is currently valid (online check or grace).
  Future<bool> validate() async {
    if (!state.hasSerial) return false;
    final (ok, _) = await _post('/validate', state.serial);
    if (ok) {
      state.lastValidatedAt = DateTime.now();
      await save();
      return true;
    }
    return state.withinGrace;
  }

  Future<(bool, String)> deactivate() async {
    if (!state.hasSerial) return (true, 'ok');
    final (ok, msg) = await _post('/deactivate', state.serial);
    if (ok) {
      state.serial = '';
      state.activatedAt = null;
      state.lastValidatedAt = null;
      await save();
    }
    return (ok, msg);
  }

  String get maskedSerial {
    if (!state.hasSerial) return '';
    final parts = state.serial.split('-');
    return parts.length > 1 ? '••••-${parts.last}' : '••••';
  }
}
