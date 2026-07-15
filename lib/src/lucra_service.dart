import 'lucra_models.dart';

/// High-level state of the Lucra SDK bridge, exposed so lifecycle owners
/// (e.g. a session cubit) can react without touching the channel.
enum LucraInitStatus { uninitialized, initializing, initialized, unavailable }

enum LucraAuthStatus { signedOut, signingIn, signedIn }

/// Whether the user currently has a real, native Lucra session (i.e. completed
/// the SDK phone-number login).
///
/// Unlike [LucraAuthStatus] — which mirrors the in-memory `signIn`
/// (externalId configure) and resets to `signedOut` on every app launch — this
/// reflects the SDK's persisted user (`getSDKUser` / `$user`). Use it to decide
/// whether to surface a "Log in to Lucra" CTA.
///
/// [unknown] means the SDK could not determine the state yet (not initialized,
/// user not loaded, or the check failed). Callers MUST treat [unknown] as
/// "do not block / do not force a login CTA" and fall back to the SDK's own
/// inline onboarding.
enum LucraLoginStatus {
  loggedIn,
  loggedOut,
  unknown;

  /// Maps the native bridge's string payload to a typed status. Any unexpected
  /// value resolves to [unknown] so a misbehaving bridge never forces a login.
  static LucraLoginStatus fromWire(String? value) {
    switch (value?.trim().toLowerCase()) {
      case 'loggedin':
      case 'logged_in':
        return LucraLoginStatus.loggedIn;
      case 'loggedout':
      case 'logged_out':
        return LucraLoginStatus.loggedOut;
      default:
        return LucraLoginStatus.unknown;
    }
  }
}

/// KYC / identity-verification status of the currently signed-in Lucra user.
///
/// [unknown] means the SDK could not determine the status (e.g. not signed in,
/// user not yet loaded, or the check failed). Callers must treat [unknown] as
/// "do not block" and fall back to the SDK's own reactive compliance handling.
enum LucraKycStatus {
  verified,
  unverified,
  unknown;

  /// Maps the native bridge's string payload to a typed status. Any unexpected
  /// value resolves to [unknown] so a misbehaving bridge never blocks the user.
  static LucraKycStatus fromWire(String? value) {
    switch (value?.trim().toLowerCase()) {
      case 'verified':
        return LucraKycStatus.verified;
      case 'unverified':
        return LucraKycStatus.unverified;
      default:
        return LucraKycStatus.unknown;
    }
  }
}

/// Flutter-facing abstraction over the native Lucra SDK.
///
/// Responsibilities split:
///   - SDK owns auth, geo-verified join, and all compliance flows.
///   - The app backend owns linking, tournament/leaderboard data, registration
///     sync, and notifications.
///
/// All implementations MUST translate native errors into [LucraException]s and
/// never leak raw platform exceptions to presentation code.
abstract interface class LucraService {
  /// Observable initialization status.
  LucraInitStatus get initStatus;

  /// Observable authentication status.
  LucraAuthStatus get authStatus;

  /// Last known native login status (real SDK session). [LucraLoginStatus.unknown]
  /// until the first [getLoginStatus] resolves or the SDK pushes an update.
  LucraLoginStatus get loginStatus;

  /// Last known KYC / identity-verification status. [LucraKycStatus.unknown]
  /// until the first [getKycStatus] resolves or the SDK pushes an update.
  LucraKycStatus get kycStatus;

  /// Last known cash balance of the signed-in Lucra user (in USD). `null` until
  /// the first [getBalance] resolves or the SDK pushes an update, and whenever
  /// no user is signed in.
  double? get balance;

  /// Stream of init status changes.
  Stream<LucraInitStatus> get initStatusStream;

  /// Stream of auth status changes.
  Stream<LucraAuthStatus> get authStatusStream;

  /// Stream of native login-status changes, pushed by the SDK when the user
  /// completes login or logs out. Emits [LucraLoginStatus.loggedIn] /
  /// [LucraLoginStatus.loggedOut].
  Stream<LucraLoginStatus> get loginStatusStream;

  /// Stream of native KYC-status changes, pushed by the SDK when the user's
  /// identity-verification state changes (e.g. after completing the KYC flow).
  /// Lets callers auto-resume a gated action once the user becomes
  /// [LucraKycStatus.verified].
  Stream<LucraKycStatus> get kycStatusStream;

  /// Stream of cash-balance changes (in USD), pushed by the SDK whenever the
  /// signed-in user's balance updates (e.g. after a deposit, withdrawal, or
  /// contest payout). `null` indicates no signed-in user.
  Stream<double?> get balanceStream;

  /// Initializes the SDK. Idempotent: a second call while already initialized
  /// (or initializing) is a no-op. Must be called before any other method.
  Future<void> initialize(LucraSdkConfig config);

  /// Returns the KYC / identity-verification status of the signed-in user.
  ///
  /// Best-effort and side-effect free: implementations MUST resolve to
  /// [LucraKycStatus.unknown] rather than throwing when the status cannot be
  /// determined (not signed in, user not loaded, or the native check fails), so
  /// it is safe to call as a proactive gate before money/join actions.
  Future<LucraKycStatus> getKycStatus();

  /// Returns whether the user currently has a real, native Lucra session.
  ///
  /// Best-effort and side-effect free: implementations MUST resolve to
  /// [LucraLoginStatus.unknown] rather than throwing when the status cannot be
  /// determined (not initialized, user not loaded, or the native check fails),
  /// so it is safe to call as a proactive gate for the login CTA.
  Future<LucraLoginStatus> getLoginStatus();

  /// Returns the signed-in user's cash balance (in USD), or `null` when it
  /// cannot be determined (not initialized, no user, or the native check
  /// fails).
  ///
  /// Best-effort and side-effect free: implementations MUST resolve to `null`
  /// rather than throwing so it is safe to call as a passive read for the
  /// wallet UI.
  Future<double?> getBalance();

  /// Links the user to Lucra using the backend-owned [externalId].
  ///
  /// Maps to the native `LucraClient.configure(SDKUser(metadata:
  /// {"externalId": externalId}))`. Lucra uses `externalId` as the sole
  /// identity key. Idempotent: a no-op if already linked with the same value.
  Future<void> signIn({required String externalId});

  /// Joins a tournament via native `LucraClient.joinTournament(tournamentId)`.
  /// Geolocation is verified on-device (GeoComply) by the SDK; there is NO
  /// backend join endpoint.
  ///
  /// [joinCode] is the backend-issued code surfaced once registration is
  /// confirmed (`lucra.joinCode`). When provided it is forwarded to the SDK so
  /// the user can join + pay the buy-in atomically.
  Future<LucraJoinResult> joinTournament({
    required String tournamentId,
    String? joinCode,
  });

  /// Submits a score for a headless tournament via native
  /// `LucraClient.submitUserScore(tournamentId, score)`. Used when the
  /// leaderboard entry reports `canSubmitNewScore`.
  Future<void> submitUserScore({
    required String tournamentId,
    required num score,
  });

  /// Opens the SDK onboarding/login flow (native `LucraFlow.onboarding`) — the
  /// phone-number authentication journey. Used when the user is not yet logged
  /// in to Lucra. The SDK auto-gatekeeps subsequent steps (KYC, etc.).
  Future<void> openOnboarding();

  /// Opens the SDK KYC flow (native `LucraFlow.verifyIdentity`).
  Future<void> openKyc();

  /// Opens the SDK deposit/funds flow (native `LucraFlow.addFunds`).
  Future<void> openFunds();

  /// Opens the SDK wallet flow (native `LucraFlow.wallet`) — a slim profile with
  /// balance, deposit, withdraw and transaction history.
  Future<void> openWallet();

  /// Opens the SDK demographics flow (native `LucraFlow.demographicCollection`).
  Future<void> openDemographics();

  /// Lists claimable (non-cash) rewards for a tournament.
  Future<List<LucraTournamentReward>> getUserTournamentRewards({
    required String tournamentId,
  });

  /// Clears/resets the Lucra session on user logout.
  Future<void> signOut();
}
