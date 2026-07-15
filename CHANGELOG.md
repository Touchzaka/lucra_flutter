# Changelog

## 0.2.0

- Converted from a pure Dart package into a full Flutter plugin: the
  iOS/Android native bridges (ported from UrbanBaller's `LucraBridge.kt` and
  `LucraSharedEnvironment.swift`) now ship inside the package and register
  automatically — host apps no longer register `lucra_sdk_channel` themselves.
- Removed the UrbanBaller-specific hardcoded fallback mobile keys and brand
  theme. **Breaking:** `LucraSdkConfig.mobileKey` is now required.
- Added `LucraTheme` plus `iosUrlScheme`, `iosMerchantId`, and
  `autoJoinFreeTournaments` to `LucraSdkConfig` so app-specific values are
  passed through `initialize` instead of being compiled into the bridge.
- Bundles Lucra Android SDK 6.3.0 (Maven Central) and vendors the LucraSDK
  5.5.1 iOS podspec (`ios/LucraSDK.podspec` — must be referenced from the host
  Podfile; see README).

## 0.1.0

- Initial extraction of the UrbanBaller Lucra Dart bridge layer:
  `LucraService`, `LucraMethodChannelService`, models
  (`LucraSdkConfig`, `LucraJoinResult`, `LucraTournamentReward`),
  typed `LucraException`s + `LucraErrorCode`, and `LucraEnvironment`.
  Channel contract (`lucra_sdk_channel`) unchanged — existing native
  bridges keep working as-is.
