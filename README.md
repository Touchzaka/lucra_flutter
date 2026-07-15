# lucra_flutter

A Flutter plugin for the **Lucra SDK (Headless Tournaments)**.

It ships a typed Dart API plus the iOS and Android native bridges in one
package. The bridges register themselves on a single `MethodChannel`
(`lucra_sdk_channel`) at app startup — the host app adds the dependency and
calls the Dart API; no manual channel or plugin registration is required.

| Platform | Bundled Lucra SDK | Distribution |
| --- | --- | --- |
| Android | `com.lucrasports.sdk:sdk-core` / `sdk-ui` **6.3.0** | Maven Central (resolved by Gradle) |
| iOS | **LucraSDK 5.5.1** (xcframework + GeoComply + MobileIntelligence) | vendored podspec: [`ios/LucraSDK.podspec`](ios/LucraSDK.podspec) |

## Contents

1. [Quick start](#quick-start)
2. [Host app setup](#host-app-setup)
3. [Architecture](#architecture)
4. [Dart API → channel → native SDK mapping](#dart-api--channel--native-sdk-mapping)
5. [Native → Dart event pushes](#native--dart-event-pushes)
6. [Error mapping](#error-mapping)
7. [Behavioral guarantees](#behavioral-guarantees)
8. [Platform differences](#platform-differences)

---

## Quick start

```yaml
# pubspec.yaml (path or git dependency — the package is not on pub.dev)
dependencies:
  lucra_flutter:
    path: ../package_lucra_flutter
```

```dart
import 'package:lucra_flutter/lucra_flutter.dart';

final LucraService lucra = LucraMethodChannelService();

// 1. Initialize the native SDK. Values typically come from remote config.
await lucra.initialize(
  const LucraSdkConfig(
    environment: LucraEnvironment.sandbox,
    mobileKey: '<public mobile key>',            // REQUIRED — no fallback key ships
    iosUrlScheme: 'myapp',                       // iOS deep-link-back scheme
    iosMerchantId: 'merchant.com.example.myapp', // iOS Apple Pay (Add Funds)
    theme: LucraTheme(                           // optional brand palette
      primary: '#9F3549',
      secondary: '#B07D41',
      tertiary: '#532FAA',
    ),
  ),
);

// 2. Link the app's user to Lucra (backend-owned identity key).
await lucra.signIn(externalId: 'backend-owned-external-id');

// 3. Join a tournament — geo-verification runs on-device inside the SDK.
try {
  final result = await lucra.joinTournament(tournamentId: 't1', joinCode: 'A1B2');
  print('joined ${result.tournamentId}');
} on LucraComplianceRequiredException {
  await lucra.openKyc(); // resume after kycStatusStream emits verified
} on LucraAlreadyJoinedException {
  // Not a failure — reconcile UI to the joined state.
}

// 4. React to SDK-pushed state without polling.
lucra.loginStatusStream.listen((s) => print('login: $s'));
lucra.kycStatusStream.listen((s) => print('kyc: $s'));
lucra.balanceStream.listen((b) => print('balance: $b'));
```

All failures surface as typed `LucraException`s — presentation code never sees
a raw `PlatformException`.

## Host app setup

### Android

1. **`MainActivity` must extend `FlutterFragmentActivity`** — the SDK presents
   its flows as `DialogFragment`s via the support fragment manager:

   ```kotlin
   import io.flutter.embedding.android.FlutterFragmentActivity

   class MainActivity : FlutterFragmentActivity()
   ```

2. **Auth0 manifest placeholders** — Lucra authenticates via Auth0, whose
   library requires these placeholders in `android/app/build.gradle`:

   ```kotlin
   defaultConfig {
       manifestPlaceholders += mapOf(
           "auth0Domain" to "LUCRA_SDK",
           "auth0Scheme" to "LUCRA_SDK",
       )
   }
   ```

3. **`targetSdk` ≤ 35** (GeoComply compatibility as of Lucra 6.3.0), `minSdk` ≥ 24.

### iOS

1. **Podfile** — LucraSDK is not on the CocoaPods trunk, so reference the
   vendored podspec shipped with this plugin inside the `target 'Runner'`
   block of `ios/Podfile`:

   ```ruby
   pod 'LucraSDK', :podspec => '.symlinks/plugins/lucra_flutter/ios/LucraSDK.podspec'
   ```

   Requires `platform :ios, '15.1'` or higher.

2. **URL scheme** — declare the scheme passed as `iosUrlScheme` under
   `CFBundleURLTypes` in Info.plist so Lucra can deep link back into the app.

3. **Location permission** — joins are geo-verified on-device (GeoComply);
   `NSLocationWhenInUseUsageDescription` must be present in Info.plist.

4. **Apple Pay** (optional) — for the Add Funds flow, pass the provisioned
   merchant ID as `iosMerchantId` and add the matching Apple Pay capability.

## Architecture

```mermaid
flowchart LR
    subgraph Dart
        A[App code] --> B["LucraService<br/>(abstract interface)"]
        B --> C["LucraMethodChannelService<br/>state cache + streams<br/>error mapping"]
    end
    C <-->|"MethodChannel<br/>lucra_sdk_channel"| D
    subgraph Native
        D["iOS: LucraFlutterPlugin.swift<br/>Android: LucraFlutterPlugin.kt"]
        D --> E["LucraClient<br/>(Lucra native SDK)"]
        E -->|"$user / observeSDKUserFlow"| D
    end
```

**Layers, top to bottom:**

- **`LucraService`** ([lib/src/lucra_service.dart](lib/src/lucra_service.dart)) —
  the abstract interface app code depends on. Documents the responsibility
  split: the SDK owns auth, geo-verified joins, and compliance flows; the app
  backend owns identity linking, tournament data, and notifications.
- **`LucraMethodChannelService`** ([lib/src/lucra_method_channel_service.dart](lib/src/lucra_method_channel_service.dart)) —
  the only class that touches the channel. It caches the last known state
  (`initStatus`, `authStatus`, `loginStatus`, `kycStatus`, `balance`), exposes
  each as a broadcast stream, coalesces concurrent `initialize`/`signIn`
  calls, and maps every platform error into a typed `LucraException`. It also
  sets the channel's method-call handler to receive native → Dart pushes.
- **Native plugins** — one class per platform, registered automatically by
  Flutter's `GeneratedPluginRegistrant`:
  - **Android** ([android/src/main/kotlin/io/lucra/flutter/LucraFlutterPlugin.kt](android/src/main/kotlin/io/lucra/flutter/LucraFlutterPlugin.kt))
    implements `FlutterPlugin` + `ActivityAware`. The channel is created in
    `onAttachedToEngine`; the current `FragmentActivity` is tracked via the
    `ActivityAware` callbacks and used only for presenting SDK flows. All SDK
    calls run on the main dispatcher (`CoroutineScope(Dispatchers.Main)`), and
    every `result` reply is posted to the main looper (a `MethodChannel`
    requirement).
  - **iOS** ([ios/Classes/LucraFlutterPlugin.swift](ios/Classes/LucraFlutterPlugin.swift))
    registers via `FlutterPlugin.register(with:)`. A `@MainActor`-isolated
    holder owns the process-wide `LucraClient` (the SDK requires main-thread
    access); every handler hops onto the main actor with `Task { @MainActor in … }`
    and replies through a `Sendable` wrapper that dispatches back onto the
    main queue.
- **`LucraClient`** — the Lucra native SDK singleton. Created lazily from the
  Flutter `initialize` call on both platforms; the plugin ships **no** API
  keys, themes, or app identifiers of its own — everything arrives through
  `LucraSdkConfig`.

## Dart API → channel → native SDK mapping

Channel name: **`lucra_sdk_channel`** (`LucraMethodChannelService.channelName`).
All arguments/results use the standard Flutter method codec (maps, lists,
strings, nums, bools).

| Dart API | Channel method | iOS (LucraSDK 5.5.1) | Android (Lucra 6.3.0) |
| --- | --- | --- | --- |
| `initialize(LucraSdkConfig)` | `initialize` | `LucraClient(config: .init(environment: .init(apiKey:environment:urlScheme:merchantID:autoJoin:), appearance:))` | `LucraClient.initialize(application, lucraUiProvider, apiKey, environment, outputLogs=false, clientTheme)` |
| `signIn(externalId:)` | `signIn` | `client.configure(user: SDKUser(metadata: ["externalId": id]))` | `LucraClient().configure(SDKUser(metadata = mapOf("externalId" to id)))` |
| `getLoginStatus()` | `getLoginStatus` | `client.user != nil` (published user) | `LucraClient().getSDKUser { … }` → `userId` empty/non-empty |
| `getKycStatus()` | `getKycStatus` | `client.user?.accountStatus` (`.verified` only counts) | `getSDKUser` → `checkUsersKYCStatus(userId, listener)` |
| `getBalance()` | `getBalance` | `client.user?.balance` (Decimal → double) | `getSDKUser` → `sdkUser.balance` |
| `joinTournament(tournamentId:, joinCode:)` | `joinTournament` | `client.api.joinTournament(matchupId:joinCode:)` | `LucraClient().joinTournament(tournamentId) { … }` (no joinCode param) |
| `submitUserScore(tournamentId:, score:)` | `submitUserScore` | `client.api.submitUserScore(score, tournamentID:, metadata: [:], isFinal: false)` | `LucraClient().submitUserScore(score, tournamentId, isFinal=false, metadata=emptyMap())` |
| `openOnboarding()` | `openOnboarding` | `present(lucraFlow: .onboarding)` | `getLucraDialogFragment(LucraFlow.Login).show(...)` |
| `openKyc()` | `openKyc` | `present(lucraFlow: .verifyIdentity)` | `LucraFlow.VerifyIdentity` |
| `openFunds()` | `openFunds` | `present(lucraFlow: .addFunds)` | `LucraFlow.AddFunds` |
| `openWallet()` | `openWallet` | `present(lucraFlow: .wallet)` | `LucraFlow.Wallet` |
| `openDemographics()` | `openDemographics` | `present(lucraFlow: .demographicCollection)` | `LucraFlow.DemographicForm` |
| `getUserTournamentRewards(tournamentId:)` | `getUserTournamentRewards` | `client.api.getUserTournamentRewards(viewed: nil, claimed: nil, tournamentId:)` | *not exposed in 6.3.0* → returns `[]` |
| `signOut()` | `signOut` | `await client.logout()` | `LucraClient().logout(context)` |

### Wire formats (Dart → native)

**`initialize`** — from `LucraSdkConfig.toChannelArguments()`:

```jsonc
{
  "environment": "sandbox" | "production",
  "mobileKey": "<public mobile key>",          // required
  "theme": {                                    // optional; SDK default if absent
    "primary": "#RRGGBB", "secondary": "#RRGGBB", "tertiary": "#RRGGBB",
    "onPrimary": "#RRGGBB", "onSecondary": "#RRGGBB", "onTertiary": "#RRGGBB"
  },
  "iosUrlScheme": "myapp",                      // optional, iOS only
  "iosMerchantId": "merchant.…",                // optional, iOS only
  "autoJoinFreeTournaments": false              // iOS only (see Platform differences)
  // …plus anything in LucraSdkConfig.extra
}
```

The theme maps to `ClientTheme(universalTheme: DynamicColorSet(…))` on iOS and
`ClientTheme(lightColorStyle:, darkColorStyle:)` (same palette for both) on
Android.

**`signIn`** — `{"externalId": "<backend-owned id>"}`. The external id is
attached as `SDKUser.metadata["externalId"]` on both platforms, so Lucra links
the same external identity regardless of platform.

**`joinTournament`** — `{"tournamentId": "…", "joinCode": "…"?}` (joinCode
omitted when null/empty).

**`submitUserScore`** — `{"tournamentId": "…", "score": <num>}`.

**`getUserTournamentRewards`** — `{"tournamentId": "…"}`.

### Wire formats (native → Dart results)

| Channel method | Success payload |
| --- | --- |
| `initialize`, `signIn` | `true` |
| `getLoginStatus` | `"loggedIn"` \| `"loggedOut"` \| `"unknown"` |
| `getKycStatus` | `"verified"` \| `"unverified"` \| `"unknown"` |
| `getBalance` | `double?` (USD; `null` = no signed-in user / unavailable) |
| `joinTournament` | `{"tournamentId": "…", "entryId"?: "…", "joinedAt"?: ISO-8601}` — currently both platforms return `{tournamentId}` only; Dart falls back to the requested id if omitted |
| `submitUserScore`, `open*`, `signOut` | `null` |
| `getUserTournamentRewards` | `[{"rewardId": "…", "title"?: "…", "description"?: "…", "imageUrl"?: "…", "claimed"?: bool}]` (Dart also accepts `id` in place of `rewardId`) |

## Native → Dart event pushes

The native side proactively invokes methods **on the same channel** toward
Dart (received by `LucraMethodChannelService._handleNativeCall`), so the app
can react to SDK state without polling:

| Push method | Payload | Emitted when |
| --- | --- | --- |
| `onLoginStatusChanged` | `"loggedIn"` / `"loggedOut"` | the SDK user logs in or out (deduped) |
| `onKycStatusChanged` | `"verified"` / `"unverified"` / `"unknown"` | the user's account/KYC status changes (deduped) |
| `onBalanceChanged` | `double?` (USD; `null` = no user) | deposit / withdrawal / contest payout / logout |

**How each platform observes the SDK:**

- **iOS** subscribes to the client's Combine `$user` publisher once the client
  is created. Three derived pipelines (`login status`, `balance`,
  `KYC status`) each apply `removeDuplicates()` before invoking the push
  method.
- **Android** collects `LucraClient().observeSDKUserFlow()` (a Kotlin `Flow`
  of `SDKUserResult`) after `initialize`. Only definitive states
  (`Success` / `NotLoggedIn`) are pushed — transient `Loading`/`Error`
  emissions are ignored so the UI never flickers. Each `Success` also pushes
  the balance and resolves KYC via `checkUsersKYCStatus`, deduped against the
  last pushed value.

On the Dart side, any unexpected payload degrades fail-safe to the `unknown`
enum value — a misbehaving push can never block the user or force a login CTA.

A typical gated-join flow end to end:

```mermaid
sequenceDiagram
    participant App as App (Dart)
    participant Svc as LucraMethodChannelService
    participant Native as LucraFlutterPlugin (iOS/Android)
    participant SDK as LucraClient

    App->>Svc: joinTournament(t1)
    Svc->>Native: invokeMethod("joinTournament", {tournamentId: t1})
    Native->>SDK: api.joinTournament(t1)
    SDK-->>Native: failure(.user(.unverified))
    Native-->>Svc: FlutterError(LUCRA_COMPLIANCE_REQUIRED)
    Svc-->>App: throws LucraComplianceRequiredException
    App->>Svc: openKyc()
    Svc->>Native: invokeMethod("openKyc")
    Native->>SDK: present verifyIdentity flow
    Note over SDK: user completes KYC in Lucra UI
    SDK-->>Native: $user / observeSDKUserFlow emits verified
    Native-->>Svc: invokeMethod("onKycStatusChanged", "verified")
    Svc-->>App: kycStatusStream emits verified
    App->>Svc: joinTournament(t1)  // auto-resume
```

## Error mapping

Native failure → `result.error(code, message, …)` → Dart `PlatformException`
→ typed `LucraException`. The `code` strings are the contract
(`LucraErrorCode` in [lib/src/lucra_exceptions.dart](lib/src/lucra_exceptions.dart));
both native bridges emit exactly these:

| Channel error code | Dart exception | Raised by |
| --- | --- | --- |
| `LUCRA_UNAVAILABLE` | `LucraUnavailableException` | Dart side, when the channel has no native handler (`MissingPluginException`) — e.g. running on an unsupported platform |
| `LUCRA_NOT_INITIALIZED` | `LucraNotInitializedException` | Dart side before `initialize`; iOS native when a method arrives before the client exists |
| `LUCRA_AUTHENTICATION` | `LucraAuthenticationException` | `signIn` failures; tournament calls failing with *not initialized / no Lucra session* (→ route user to login) |
| `LUCRA_LOCATION` | `LucraLocationException` | GeoComply verification failures (permission denied, undeterminable location) |
| `LUCRA_COMPLIANCE_REQUIRED` | `LucraComplianceRequiredException` | tournament calls failing with *unverified* or *demographic information missing* |
| `LUCRA_INSUFFICIENT_FUNDS` | `LucraInsufficientFundsException` | buy-in exceeds wallet balance |
| `LUCRA_JOIN_CANCELLED` | `LucraJoinCancelledException` | reserved for user-cancelled join flows |
| `LUCRA_ALREADY_JOINED` | `LucraAlreadyJoinedException` | duplicate-join rejection (see heuristic below) — callers should treat as success and reconcile |
| `LUCRA_MISSING_EXTERNAL_ID` | `LucraMissingExternalIdException` | `signIn` without an `externalId` (also pre-validated on the Dart side) |
| `LUCRA_UNKNOWN` (or any unrecognized code) | `LucraUnknownException` (native code preserved in `nativeCode`) | everything else |

**Native error sources feeding this table:**

- **iOS** maps `TournamentError`: `.user(UserStateError)` →
  authentication / compliance / insufficient-funds codes per case;
  `.location(LocationError)` → `LUCRA_LOCATION` with a per-case message;
  `.customError(message)` → already-joined heuristic or `LUCRA_UNKNOWN`;
  `.featureDisabled` / `.unknown` → `LUCRA_UNKNOWN`.
- **Android** maps `PoolTournament.FailedTournamentCall`: the
  `UserStateError.*` subtypes (`NotInitialized`, `Unverified`,
  `InsufficientFunds`, `DemographicInformationMissing`, `NotAllowed`),
  `LocationError`, and `APIError` — mirroring the iOS mapping case-for-case.

**Already-joined heuristic:** the SDK has no typed "already joined" error — it
surfaces as a free-text API error (e.g. *"You already have an open attempt.
You can't re-join until all are completed."*). Both bridges detect
`message.contains("already") && (contains("attempt") || contains("join"))`
(case-insensitive) and route it as `LUCRA_ALREADY_JOINED` so a genuine
duplicate join reconciles to the registered state instead of surfacing a hard
error. A typed error from the SDK would let us drop this heuristic.

## Behavioral guarantees

- **Typed errors only.** Raw `PlatformException`s never escape
  `LucraMethodChannelService`.
- **Best-effort reads never throw.** `getLoginStatus`, `getKycStatus`, and
  `getBalance` resolve to `unknown` / `null` on any failure (including before
  `initialize`), so they are safe as proactive gates. Callers MUST treat
  `unknown` as *do not block* and fall back to the SDK's own reactive
  compliance handling.
- **Idempotent lifecycle.** `initialize` is a no-op when already initialized
  and coalesces concurrent calls into one native invocation; `signIn` is a
  no-op for the already-signed-in `externalId` and likewise coalesced.
  Re-initializing natively is also a no-op on both platforms.
- **Fail-safe enums.** Every status string from native passes through
  `fromWire` parsers that map anything unexpected to `unknown`.
- **Main-thread discipline.** All SDK access and all channel replies happen
  on the platform main thread on both platforms.
- **No PII in logs.** Neither bridge logs tokens, KYC data, deposits, or
  personal information.

## Platform differences

| Capability | iOS (5.5.1) | Android (6.3.0) |
| --- | --- | --- |
| `joinCode` on join | forwarded to `api.joinTournament(matchupId:joinCode:)` | headless `joinTournament` takes only the id; joinCode ignored |
| `autoJoinFreeTournaments` | supported via SDK config | no toggle in 6.3.0 (SDK default: auto-join on) |
| `getUserTournamentRewards` | supported | not exposed in 6.3.0 → bridge returns `[]` (Dart tolerates empty) |
| Score type | `submitUserScore` takes `Int` | takes `Double` |
| Flow presentation | `UIViewController.present(lucraFlow:client:)` on the top view controller | full-screen `LucraDialogFragment` on the host `FragmentActivity`; nested entry points are delegated back to the SDK (returning `true` and re-presenting triggers the SDK's "User is already onboarding!" rejection) |

These gaps close by bumping the bundled SDK versions:
[`android/build.gradle`](android/build.gradle) for Android,
[`ios/LucraSDK.podspec`](ios/LucraSDK.podspec) (`s.version`) for iOS.
