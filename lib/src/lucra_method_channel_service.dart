import 'dart:async';

import 'package:flutter/services.dart';

import 'lucra_exceptions.dart';
import 'lucra_models.dart';
import 'lucra_service.dart';

/// `MethodChannel`-backed [LucraService]. The channel name is shared by both
/// iOS and Android native bridges, which this plugin ships and registers
/// automatically at app startup.
class LucraMethodChannelService implements LucraService {
  LucraMethodChannelService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName) {
    // Native → Dart pushes (e.g. SDK user login/logout observed by the bridge).
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static const String channelName = 'lucra_sdk_channel';

  /// Method name the native bridge uses to push login-status changes.
  static const String _loginStatusChangedMethod = 'onLoginStatusChanged';

  /// Method name the native bridge uses to push cash-balance changes.
  static const String _balanceChangedMethod = 'onBalanceChanged';

  /// Method name the native bridge uses to push KYC-status changes.
  static const String _kycStatusChangedMethod = 'onKycStatusChanged';

  final MethodChannel _channel;

  final StreamController<LucraInitStatus> _initController =
      StreamController<LucraInitStatus>.broadcast();
  final StreamController<LucraAuthStatus> _authController =
      StreamController<LucraAuthStatus>.broadcast();
  final StreamController<LucraLoginStatus> _loginController =
      StreamController<LucraLoginStatus>.broadcast();
  final StreamController<LucraKycStatus> _kycController =
      StreamController<LucraKycStatus>.broadcast();
  final StreamController<double?> _balanceController =
      StreamController<double?>.broadcast();

  LucraInitStatus _initStatus = LucraInitStatus.uninitialized;
  LucraAuthStatus _authStatus = LucraAuthStatus.signedOut;
  LucraLoginStatus _loginStatus = LucraLoginStatus.unknown;
  LucraKycStatus _kycStatus = LucraKycStatus.unknown;
  double? _balance;

  /// The externalId of the currently signed-in user, used to make [signIn]
  /// idempotent.
  String? _signedInExternalId;

  /// Guards against overlapping initialize/sign-in calls.
  Future<void>? _initializeFuture;
  Future<void>? _signInFuture;

  @override
  LucraInitStatus get initStatus => _initStatus;

  @override
  LucraAuthStatus get authStatus => _authStatus;

  @override
  LucraLoginStatus get loginStatus => _loginStatus;

  @override
  LucraKycStatus get kycStatus => _kycStatus;

  @override
  double? get balance => _balance;

  @override
  Stream<LucraInitStatus> get initStatusStream => _initController.stream;

  @override
  Stream<LucraAuthStatus> get authStatusStream => _authController.stream;

  @override
  Stream<LucraLoginStatus> get loginStatusStream => _loginController.stream;

  @override
  Stream<LucraKycStatus> get kycStatusStream => _kycController.stream;

  @override
  Stream<double?> get balanceStream => _balanceController.stream;

  void _setInitStatus(LucraInitStatus status) {
    _initStatus = status;
    if (!_initController.isClosed) _initController.add(status);
  }

  void _setAuthStatus(LucraAuthStatus status) {
    _authStatus = status;
    if (!_authController.isClosed) _authController.add(status);
  }

  void _setLoginStatus(LucraLoginStatus status) {
    _loginStatus = status;
    if (!_loginController.isClosed) _loginController.add(status);
  }

  void _setKycStatus(LucraKycStatus status) {
    _kycStatus = status;
    if (!_kycController.isClosed) _kycController.add(status);
  }

  void _setBalance(double? balance) {
    _balance = balance;
    if (!_balanceController.isClosed) _balanceController.add(balance);
  }

  /// Handles native → Dart pushes: the SDK login-status and balance observers.
  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case _loginStatusChangedMethod:
        _setLoginStatus(LucraLoginStatus.fromWire(call.arguments as String?));
      case _kycStatusChangedMethod:
        _setKycStatus(LucraKycStatus.fromWire(call.arguments as String?));
      case _balanceChangedMethod:
        _setBalance((call.arguments as num?)?.toDouble());
    }
    return null;
  }

  @override
  Future<void> initialize(LucraSdkConfig config) {
    if (_initStatus == LucraInitStatus.initialized) {
      return Future<void>.value();
    }
    // Coalesce concurrent initialize calls.
    return _initializeFuture ??= _runInitialize(config);
  }

  Future<void> _runInitialize(LucraSdkConfig config) async {
    _setInitStatus(LucraInitStatus.initializing);
    try {
      await _channel.invokeMethod<void>(
        'initialize',
        config.toChannelArguments(),
      );
      _setInitStatus(LucraInitStatus.initialized);
    } catch (e) {
      final mapped = _mapError(e);
      _setInitStatus(
        mapped is LucraUnavailableException
            ? LucraInitStatus.unavailable
            : LucraInitStatus.uninitialized,
      );
      throw mapped;
    } finally {
      _initializeFuture = null;
    }
  }

  @override
  Future<LucraKycStatus> getKycStatus() async {
    // Best-effort: never throw. A failed check must not block the user — callers
    // fall back to the SDK's reactive compliance handling on [unknown].
    if (_initStatus != LucraInitStatus.initialized) {
      return LucraKycStatus.unknown;
    }
    try {
      final status = await _channel.invokeMethod<String>('getKycStatus');
      final parsed = LucraKycStatus.fromWire(status);
      if (parsed != LucraKycStatus.unknown) _setKycStatus(parsed);
      return parsed;
    } catch (_) {
      return LucraKycStatus.unknown;
    }
  }

  @override
  Future<LucraLoginStatus> getLoginStatus() async {
    // Best-effort: never throw. A failed check must not force a login CTA —
    // callers treat [unknown] as "do not block".
    if (_initStatus != LucraInitStatus.initialized) {
      return LucraLoginStatus.unknown;
    }
    try {
      final status = await _channel.invokeMethod<String>('getLoginStatus');
      final parsed = LucraLoginStatus.fromWire(status);
      if (parsed != LucraLoginStatus.unknown) _setLoginStatus(parsed);
      return parsed;
    } catch (_) {
      return LucraLoginStatus.unknown;
    }
  }

  @override
  Future<double?> getBalance() async {
    // Best-effort: never throw. A failed read must not break the wallet UI —
    // callers treat `null` as "balance unavailable".
    if (_initStatus != LucraInitStatus.initialized) {
      return null;
    }
    try {
      final raw = await _channel.invokeMethod<num>('getBalance');
      final balance = raw?.toDouble();
      if (balance != null) _setBalance(balance);
      return balance;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> signIn({required String externalId}) {
    if (externalId.isEmpty) {
      return Future<void>.error(const LucraMissingExternalIdException());
    }
    _ensureInitialized();
    if (_authStatus == LucraAuthStatus.signedIn &&
        _signedInExternalId == externalId) {
      return Future<void>.value();
    }
    return _signInFuture ??= _runSignIn(externalId);
  }

  Future<void> _runSignIn(String externalId) async {
    _setAuthStatus(LucraAuthStatus.signingIn);
    try {
      await _channel.invokeMethod<void>('signIn', {'externalId': externalId});
      _signedInExternalId = externalId;
      _setAuthStatus(LucraAuthStatus.signedIn);
    } catch (e) {
      _signedInExternalId = null;
      _setAuthStatus(LucraAuthStatus.signedOut);
      throw _mapError(e);
    } finally {
      _signInFuture = null;
    }
  }

  @override
  Future<LucraJoinResult> joinTournament({
    required String tournamentId,
    String? joinCode,
  }) async {
    _ensureInitialized();
    try {
      final result = await _channel.invokeMethod<Map<Object?, Object?>>(
        'joinTournament',
        {
          'tournamentId': tournamentId,
          if (joinCode != null && joinCode.isNotEmpty) 'joinCode': joinCode,
        },
      );
      if (result == null) {
        return LucraJoinResult(tournamentId: tournamentId);
      }
      final parsed = LucraJoinResult.fromChannel(result);
      // Fall back to the requested id if native omitted it.
      return parsed.tournamentId.isEmpty
          ? LucraJoinResult(
              tournamentId: tournamentId,
              entryId: parsed.entryId,
              joinedAt: parsed.joinedAt,
            )
          : parsed;
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> submitUserScore({
    required String tournamentId,
    required num score,
  }) async {
    _ensureInitialized();
    try {
      await _channel.invokeMethod<void>('submitUserScore', {
        'tournamentId': tournamentId,
        'score': score,
      });
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> openOnboarding() => _invokeVoid('openOnboarding');

  @override
  Future<void> openKyc() => _invokeVoid('openKyc');

  @override
  Future<void> openFunds() => _invokeVoid('openFunds');

  @override
  Future<void> openWallet() => _invokeVoid('openWallet');

  @override
  Future<void> openDemographics() => _invokeVoid('openDemographics');

  @override
  Future<List<LucraTournamentReward>> getUserTournamentRewards({
    required String tournamentId,
  }) async {
    _ensureInitialized();
    try {
      final result = await _channel.invokeMethod<List<Object?>>(
        'getUserTournamentRewards',
        {'tournamentId': tournamentId},
      );
      if (result == null) return const [];
      return result
          .whereType<Map<Object?, Object?>>()
          .map(LucraTournamentReward.fromChannel)
          .toList(growable: false);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> signOut() async {
    try {
      await _channel.invokeMethod<void>('signOut');
    } catch (e) {
      // Logout should not surface as a hard failure; map for logging only.
      throw _mapError(e);
    } finally {
      _signedInExternalId = null;
      _setAuthStatus(LucraAuthStatus.signedOut);
      _setLoginStatus(LucraLoginStatus.loggedOut);
      _setKycStatus(LucraKycStatus.unknown);
      _setBalance(null);
    }
  }

  Future<void> _invokeVoid(String method) async {
    _ensureInitialized();
    try {
      await _channel.invokeMethod<void>(method);
    } catch (e) {
      throw _mapError(e);
    }
  }

  void _ensureInitialized() {
    if (_initStatus != LucraInitStatus.initialized) {
      throw const LucraNotInitializedException();
    }
  }

  LucraException _mapError(Object error) {
    if (error is LucraException) return error;
    if (error is MissingPluginException) {
      return const LucraUnavailableException(
        'Lucra bridge is not registered on this platform.',
      );
    }
    if (error is PlatformException) {
      switch (error.code) {
        case LucraErrorCode.unavailable:
          return LucraUnavailableException(error.message);
        case LucraErrorCode.notInitialized:
          return LucraNotInitializedException(error.message);
        case LucraErrorCode.authentication:
          return LucraAuthenticationException(error.message);
        case LucraErrorCode.location:
          return LucraLocationException(error.message);
        case LucraErrorCode.complianceRequired:
          return LucraComplianceRequiredException(error.message);
        case LucraErrorCode.insufficientFunds:
          return LucraInsufficientFundsException(error.message);
        case LucraErrorCode.joinCancelled:
          return LucraJoinCancelledException(error.message);
        case LucraErrorCode.alreadyJoined:
          return LucraAlreadyJoinedException(error.message);
        case LucraErrorCode.missingExternalId:
          return LucraMissingExternalIdException(error.message);
        default:
          return LucraUnknownException(
            nativeCode: error.code,
            message: error.message,
          );
      }
    }
    return const LucraUnknownException();
  }

  void dispose() {
    _initController.close();
    _authController.close();
    _loginController.close();
    _kycController.close();
    _balanceController.close();
  }
}
