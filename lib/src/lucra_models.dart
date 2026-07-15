import 'lucra_environment.dart';

/// Brand palette applied to every Lucra SDK screen (onboarding, verify
/// identity, add funds, wallet, tournaments) so the embedded flows match the
/// host app. All values are `#RRGGBB` hex strings.
///
/// The same palette drives light and dark color styles on Android and the
/// universal theme on iOS, so pick saturated brand colors that read well on
/// both surfaces. When omitted from [LucraSdkConfig], the SDK's default theme
/// is used.
class LucraTheme {
  const LucraTheme({
    required this.primary,
    required this.secondary,
    required this.tertiary,
    this.onPrimary = '#FFFFFF',
    this.onSecondary = '#FFFFFF',
    this.onTertiary = '#FFFFFF',
  });

  final String primary;
  final String secondary;
  final String tertiary;
  final String onPrimary;
  final String onSecondary;
  final String onTertiary;

  Map<String, Object?> toChannelArguments() => {
        'primary': primary,
        'secondary': secondary,
        'tertiary': tertiary,
        'onPrimary': onPrimary,
        'onSecondary': onSecondary,
        'onTertiary': onTertiary,
      };
}

/// Public init values for the Lucra SDK, typically derived from remote config
/// (e.g. `GET /config -> lucra`).
///
/// No secrets/credentials live here — only the environment and any public
/// init values. Never hardcode environment.
class LucraSdkConfig {
  const LucraSdkConfig({
    required this.environment,
    required this.mobileKey,
    this.theme,
    this.iosUrlScheme,
    this.iosMerchantId,
    this.autoJoinFreeTournaments = false,
    this.extra = const {},
  });

  final LucraEnvironment environment;

  /// Public Lucra Mobile Key used at native SDK init. Not a secret, but
  /// required — the plugin ships no fallback key.
  final String mobileKey;

  /// Optional brand palette for the embedded SDK screens.
  final LucraTheme? theme;

  /// iOS only: custom URL scheme Lucra uses to deep link back into the app.
  /// Must be declared in the host app's Info.plist under `CFBundleURLTypes`.
  final String? iosUrlScheme;

  /// iOS only: Apple Pay merchant identifier (`merchant.<reverse-dns>`) used
  /// by the Lucra Add Funds / deposit flow.
  final String? iosMerchantId;

  /// iOS only: when `true`, the SDK automatically joins free-entry
  /// tournaments on sign-in. Lucra Android 6.3.0 does not expose this toggle.
  final bool autoJoinFreeTournaments;

  /// Any additional public SDK init values.
  final Map<String, Object?> extra;

  Map<String, Object?> toChannelArguments() => {
        'environment': environment.wireValue,
        'mobileKey': mobileKey,
        if (theme != null) 'theme': theme!.toChannelArguments(),
        if (iosUrlScheme != null) 'iosUrlScheme': iosUrlScheme,
        if (iosMerchantId != null) 'iosMerchantId': iosMerchantId,
        'autoJoinFreeTournaments': autoJoinFreeTournaments,
        ...extra,
      };
}

/// Result of a successful SDK `joinTournament`.
///
/// Joining is geo-verified and custodied by Lucra; the backend learns about
/// the join from a webhook afterwards. This result only reflects the on-device
/// SDK outcome.
class LucraJoinResult {
  const LucraJoinResult({
    required this.tournamentId,
    this.entryId,
    this.joinedAt,
  });

  final String tournamentId;

  /// SDK-side entry/registration identifier, when provided.
  final String? entryId;

  final DateTime? joinedAt;

  factory LucraJoinResult.fromChannel(Map<Object?, Object?> map) {
    final joinedAtRaw = map['joinedAt']?.toString();
    return LucraJoinResult(
      tournamentId: map['tournamentId']?.toString() ?? '',
      entryId: map['entryId']?.toString(),
      joinedAt: joinedAtRaw == null ? null : DateTime.tryParse(joinedAtRaw),
    );
  }
}

/// A tournament reward claimable through the SDK (`getUserTournamentRewards`),
/// used for TENANT_REWARD / catalog prizes. Cash payouts are NOT represented
/// here — Lucra distributes those automatically.
class LucraTournamentReward {
  const LucraTournamentReward({
    required this.rewardId,
    this.title,
    this.description,
    this.imageUrl,
    this.claimed,
    this.raw = const {},
  });

  final String rewardId;
  final String? title;
  final String? description;
  final String? imageUrl;
  final bool? claimed;

  /// Raw map for any fields not yet modelled (resilient to SDK changes).
  final Map<Object?, Object?> raw;

  factory LucraTournamentReward.fromChannel(Map<Object?, Object?> map) {
    return LucraTournamentReward(
      rewardId: map['rewardId']?.toString() ?? map['id']?.toString() ?? '',
      title: map['title']?.toString(),
      description: map['description']?.toString(),
      imageUrl: map['imageUrl']?.toString(),
      claimed: map['claimed'] is bool ? map['claimed'] as bool : null,
      raw: map,
    );
  }
}
