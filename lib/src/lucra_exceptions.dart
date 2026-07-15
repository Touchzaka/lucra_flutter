/// Typed errors for the Lucra native bridge.
///
/// Presentation code should only ever see these — raw `PlatformException`s
/// from the MethodChannel are mapped into one of these by
/// `LucraMethodChannelService`. The string codes below are the contract
/// between the Dart layer and the native bridges; native code must emit these
/// codes (see `LucraErrorCode`).
sealed class LucraException implements Exception {
  const LucraException();

  /// Stable error code, useful for logging/metrics (never log PII).
  String get code;

  /// Safe, non-sensitive human readable message.
  String get message;

  @override
  String toString() => 'LucraException($code): $message';
}

/// Lucra is not available on this device / build (e.g. SDK not embedded, or a
/// platform that does not support it).
class LucraUnavailableException extends LucraException {
  const LucraUnavailableException([this._message]);
  final String? _message;

  @override
  String get code => LucraErrorCode.unavailable;

  @override
  String get message => _message ?? 'Lucra is not available.';
}

/// A Lucra call was made before `initialize` completed successfully.
class LucraNotInitializedException extends LucraException {
  const LucraNotInitializedException([this._message]);
  final String? _message;

  @override
  String get code => LucraErrorCode.notInitialized;

  @override
  String get message => _message ?? 'Lucra SDK is not initialized yet.';
}

/// Sign-in / authentication with Lucra failed.
class LucraAuthenticationException extends LucraException {
  const LucraAuthenticationException([this._message]);
  final String? _message;

  @override
  String get code => LucraErrorCode.authentication;

  @override
  String get message => _message ?? 'Lucra authentication failed.';
}

/// The geolocation check that gates joining a tournament failed (permission
/// denied, region not allowed, or location unavailable).
class LucraLocationException extends LucraException {
  const LucraLocationException([this._message]);
  final String? _message;

  @override
  String get code => LucraErrorCode.location;

  @override
  String get message => _message ?? 'Location verification failed.';
}

/// A mandatory compliance flow (KYC / demographics) must be completed before
/// the action can proceed.
class LucraComplianceRequiredException extends LucraException {
  const LucraComplianceRequiredException([this._message]);
  final String? _message;

  @override
  String get code => LucraErrorCode.complianceRequired;

  @override
  String get message =>
      _message ?? 'Additional verification is required to continue.';
}

/// The user has insufficient funds for the buy-in.
class LucraInsufficientFundsException extends LucraException {
  const LucraInsufficientFundsException([this._message]);
  final String? _message;

  @override
  String get code => LucraErrorCode.insufficientFunds;

  @override
  String get message => _message ?? 'Insufficient funds for this entry.';
}

/// The user cancelled the join/SDK flow.
class LucraJoinCancelledException extends LucraException {
  const LucraJoinCancelledException([this._message]);
  final String? _message;

  @override
  String get code => LucraErrorCode.joinCancelled;

  @override
  String get message => _message ?? 'Join was cancelled.';
}

/// The user already has an active entry / open attempt for this tournament, so
/// the SDK rejects a re-join. This is NOT a failure: the user is already
/// joined, so callers should reconcile to the registered state rather than
/// surfacing an error.
class LucraAlreadyJoinedException extends LucraException {
  const LucraAlreadyJoinedException([this._message]);
  final String? _message;

  @override
  String get code => LucraErrorCode.alreadyJoined;

  @override
  String get message =>
      _message ?? 'You have already joined this tournament.';
}

/// `externalId` was missing when sign-in was attempted. The caller (UI) must
/// surface this and avoid starting Lucra sign-in.
class LucraMissingExternalIdException extends LucraException {
  const LucraMissingExternalIdException([this._message]);
  final String? _message;

  @override
  String get code => LucraErrorCode.missingExternalId;

  @override
  String get message =>
      _message ?? 'Lucra account link is unavailable. Please try again later.';
}

/// Catch-all for any other / unmapped native error.
class LucraUnknownException extends LucraException {
  const LucraUnknownException({this.nativeCode, String? message})
      : _message = message;
  final String? nativeCode;
  final String? _message;

  @override
  String get code => nativeCode ?? LucraErrorCode.unknown;

  @override
  String get message => _message ?? 'Something went wrong with Lucra.';
}

/// Canonical error codes shared with native bridges. Native (Swift/Kotlin)
/// `result.error(code, ...)` MUST use these exact strings so Dart can map them.
abstract final class LucraErrorCode {
  static const String unavailable = 'LUCRA_UNAVAILABLE';
  static const String notInitialized = 'LUCRA_NOT_INITIALIZED';
  static const String authentication = 'LUCRA_AUTHENTICATION';
  static const String location = 'LUCRA_LOCATION';
  static const String complianceRequired = 'LUCRA_COMPLIANCE_REQUIRED';
  static const String insufficientFunds = 'LUCRA_INSUFFICIENT_FUNDS';
  static const String joinCancelled = 'LUCRA_JOIN_CANCELLED';
  static const String alreadyJoined = 'LUCRA_ALREADY_JOINED';
  static const String missingExternalId = 'LUCRA_MISSING_EXTERNAL_ID';
  static const String unknown = 'LUCRA_UNKNOWN';
}
