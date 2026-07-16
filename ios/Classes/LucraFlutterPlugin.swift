//
//  LucraFlutterPlugin.swift
//  lucra_flutter
//
//  `MethodChannel` bridge backing the Dart `LucraMethodChannelService`,
//  mirroring the Android `LucraFlutterPlugin`. Channel name, method names, and
//  error `code`s are the shared contract; error codes mirror Dart's
//  `LucraErrorCode` so the Dart layer maps them into typed `LucraException`s.
//  Never log tokens / KYC / deposit / PII.
//

import Combine
import Flutter
import Foundation
import LucraSDK
import UIKit

/// Wraps `FlutterResult` so it can be safely captured across the main-actor hop.
/// Delivers at most one reply: a `FlutterResult` is strictly one-shot, and some
/// SDK callbacks can fire more than once for a single call — later replies are
/// silently dropped (mirrors the Android `replyOnce` guard, where a second
/// reply is a fatal "Reply already submitted").
private final class LucraFlutterResult: @unchecked Sendable {
    private let result: FlutterResult
    private let lock = NSLock()
    private var replied = false

    init(_ result: @escaping FlutterResult) { self.result = result }

    func callAsFunction(_ value: Any?) {
        lock.lock()
        let isFirstReply = !replied
        replied = true
        lock.unlock()
        guard isFirstReply else { return }
        let captured = value
        DispatchQueue.main.async { self.result(captured) }
    }
}

/// Main-actor-isolated owner of the process-wide `LucraClient`, following
/// Lucra's documented iOS initialization pattern (all SDK business logic must
/// run on the main thread). The client is created lazily from the Flutter
/// `initialize` call — the plugin ships no fallback mobile key.
@MainActor
private final class LucraClientHolder {
    static let shared = LucraClientHolder()

    private(set) var client: LucraClient?

    /// Combine subscriptions to the SDK's `$user` publisher.
    private var userCancellable: AnyCancellable?
    private var balanceCancellable: AnyCancellable?
    private var kycCancellable: AnyCancellable?

    /// Creates the client on first call; later calls are no-ops (the Dart side
    /// coalesces concurrent `initialize` calls and treats re-init as success).
    func initialize(
        apiKey: String,
        environmentName: String,
        urlScheme: String,
        merchantID: String?,
        autoJoin: Bool,
        theme: [String: Any]?
    ) {
        guard client == nil else { return }
        let environment: LucraEnvironment =
            environmentName.lowercased() == "production" ? .production : .sandbox
        let created = LucraClient(
            config: .init(
                environment: .init(
                    apiKey: apiKey,
                    environment: environment,
                    urlScheme: urlScheme,
                    merchantID: merchantID,
                    autoJoin: autoJoin
                ),
                appearance: Self.clientTheme(from: theme)
            )
        )
        client = created
        observeUser(of: created)
    }

    /// Builds a `ClientTheme` from the optional `theme` map sent by the Dart
    /// `LucraTheme`. `nil` (no theme configured) keeps the SDK default look.
    private static func clientTheme(from theme: [String: Any]?) -> ClientTheme? {
        guard let theme, let primary = theme["primary"] as? String else { return nil }
        return ClientTheme(
            universalTheme: .init(
                primary: primary,
                secondary: theme["secondary"] as? String,
                tertiary: theme["tertiary"] as? String,
                onPrimary: theme["onPrimary"] as? String,
                onSecondary: theme["onSecondary"] as? String,
                onTertiary: theme["onTertiary"] as? String
            )
        )
    }

    /// Observes the SDK's published user and pushes login-status, balance, and
    /// KYC-status changes to Dart so the UI can react when the user completes
    /// login, logs out, or finishes verification.
    private func observeUser(of client: LucraClient) {
        let userPublisher = client.$user

        userCancellable = userPublisher
            .map { $0 != nil ? LucraFlutterPlugin.statusLoggedIn : LucraFlutterPlugin.statusLoggedOut }
            .removeDuplicates()
            .sink { status in
                LucraFlutterPlugin.channel?.invokeMethod(
                    LucraFlutterPlugin.loginStatusChangedMethod,
                    arguments: status
                )
            }

        // Push the SDKUser's cash balance whenever it changes (deposit,
        // withdrawal, contest payout) so the Flutter wallet card stays live.
        // `nil` (no user) is forwarded so Dart can clear the displayed balance.
        balanceCancellable = userPublisher
            .map { $0.map { NSDecimalNumber(decimal: $0.balance).doubleValue } }
            .removeDuplicates()
            .sink { balance in
                LucraFlutterPlugin.channel?.invokeMethod(
                    LucraFlutterPlugin.balanceChangedMethod,
                    arguments: balance
                )
            }

        // Push the SDKUser's KYC / account status whenever it changes so the
        // Flutter join flow can auto-resume once the user finishes verification.
        // Mirrors the one-shot `getKycStatus` mapping: only a fully-verified
        // account counts as "verified"; a nil user resolves to "unknown".
        kycCancellable = userPublisher
            .map { user -> String in
                switch user?.accountStatus {
                case .some(.verified):
                    return LucraFlutterPlugin.kycVerified
                case .none:
                    return LucraFlutterPlugin.kycUnknown
                default:
                    return LucraFlutterPlugin.kycUnverified
                }
            }
            .removeDuplicates()
            .sink { status in
                LucraFlutterPlugin.channel?.invokeMethod(
                    LucraFlutterPlugin.kycStatusChangedMethod,
                    arguments: status
                )
            }
    }
}

public class LucraFlutterPlugin: NSObject, FlutterPlugin {
    static let channelName = "lucra_sdk_channel"

    /// Dart-side method that receives native login-status pushes.
    static let loginStatusChangedMethod = "onLoginStatusChanged"
    /// Dart-side method that receives native cash-balance pushes.
    static let balanceChangedMethod = "onBalanceChanged"
    /// Dart-side method that receives native KYC-status pushes.
    static let kycStatusChangedMethod = "onKycStatusChanged"
    static let statusLoggedIn = "loggedIn"
    static let statusLoggedOut = "loggedOut"
    static let kycVerified = "verified"
    static let kycUnverified = "unverified"
    static let kycUnknown = "unknown"

    /// Retained so the bridge can push native → Dart status updates.
    static var channel: FlutterMethodChannel?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: channelName,
            binaryMessenger: registrar.messenger()
        )
        self.channel = channel
        let instance = LucraFlutterPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        Self.handle(call, result)
    }

    private static func handle(
        _ call: FlutterMethodCall,
        _ result: @escaping FlutterResult
    ) {
        let args = call.arguments as? [String: Any] ?? [:]
        let callback = LucraFlutterResult(result)

        switch call.method {
        case "initialize":
            guard let mobileKey = args["mobileKey"] as? String, !mobileKey.isEmpty else {
                callback(FlutterError(
                    code: "LUCRA_UNKNOWN",
                    message: "mobileKey is required to initialize the Lucra SDK.",
                    details: nil
                ))
                return
            }
            let environment = (args["environment"] as? String) ?? "sandbox"
            let urlScheme = (args["iosUrlScheme"] as? String) ?? ""
            let merchantID = args["iosMerchantId"] as? String
            let autoJoin = (args["autoJoinFreeTournaments"] as? Bool) ?? false
            let theme = args["theme"] as? [String: Any]
            Task { @MainActor in
                LucraClientHolder.shared.initialize(
                    apiKey: mobileKey,
                    environmentName: environment,
                    urlScheme: urlScheme,
                    merchantID: merchantID,
                    autoJoin: autoJoin,
                    theme: theme
                )
                callback(true)
            }

        case "signIn":
            guard let externalId = args["externalId"] as? String,
                  !externalId.isEmpty else {
                callback(FlutterError(
                    code: "LUCRA_MISSING_EXTERNAL_ID",
                    message: "externalId is required to sign in to Lucra.",
                    details: nil
                ))
                return
            }
            Task { @MainActor in
                guard let client = LucraClientHolder.shared.client else {
                    callback(notInitializedError())
                    return
                }
                do {
                    // Bind the host user to the Lucra user via metadata. The key
                    // mirrors the Android bridge so both platforms link the same
                    // external identity.
                    _ = try await client.configure(
                        user: .init(
                            username: nil,
                            avatarURL: nil,
                            phoneNumber: nil,
                            email: nil,
                            firstName: nil,
                            lastName: nil,
                            address: nil,
                            dateOfBirth: nil,
                            metadata: ["externalId": externalId]
                        )
                    )
                    callback(true)
                } catch {
                    callback(FlutterError(
                        code: "LUCRA_AUTHENTICATION",
                        message: error.localizedDescription,
                        details: nil
                    ))
                }
            }

        case "getKycStatus":
            // Best-effort proactive KYC check. Reads the SDK's published user;
            // only a fully-verified account counts as "verified" (age-assurance
            // and all other states route the user to full identity verification).
            // A nil user (not signed in / not yet loaded) resolves to "unknown".
            Task { @MainActor in
                let status = LucraClientHolder.shared.client?.user?.accountStatus
                switch status {
                case .some(.verified):
                    callback(kycVerified)
                case .none:
                    callback(kycUnknown)
                default:
                    callback(kycUnverified)
                }
            }

        case "getLoginStatus":
            // Best-effort one-shot login check. A non-nil published user means a
            // real native session; nil means not logged in. The `$user`
            // publisher pushes corrections as the user loads / logs in / out.
            Task { @MainActor in
                guard let client = LucraClientHolder.shared.client else {
                    callback("unknown")
                    return
                }
                callback(client.user != nil ? statusLoggedIn : statusLoggedOut)
            }

        case "getBalance":
            // Best-effort one-shot balance read from the published SDKUser. A nil
            // user (not signed in / not yet loaded) resolves to nil so the Dart
            // layer treats it as "balance unavailable" rather than zero.
            Task { @MainActor in
                if let balance = LucraClientHolder.shared.client?.user?.balance {
                    callback(NSDecimalNumber(decimal: balance).doubleValue)
                } else {
                    callback(nil)
                }
            }

        case "joinTournament":
            guard let tournamentId = args["tournamentId"] as? String else {
                callback(invalidArgs("tournamentId is required."))
                return
            }
            let joinCode = args["joinCode"] as? String
            Task { @MainActor in
                guard let client = LucraClientHolder.shared.client else {
                    callback(notInitializedError())
                    return
                }
                let outcome = await client.api
                    .joinTournament(matchupId: tournamentId, joinCode: joinCode)
                switch outcome {
                case .success:
                    callback(["tournamentId": tournamentId])
                case .failure(let error):
                    callback(mapTournamentError(error))
                }
            }

        case "submitUserScore":
            guard let tournamentId = args["tournamentId"] as? String,
                  let score = args["score"] as? NSNumber else {
                callback(invalidArgs("tournamentId and score are required."))
                return
            }
            Task { @MainActor in
                guard let client = LucraClientHolder.shared.client else {
                    callback(notInitializedError())
                    return
                }
                let outcome = await client.api
                    .submitUserScore(
                        score.intValue,
                        tournamentID: tournamentId,
                        metadata: [:],
                        isFinal: false
                    )
                switch outcome {
                case .success:
                    callback(nil)
                case .failure(let error):
                    callback(mapTournamentError(error))
                }
            }

        case "openOnboarding": presentFlow(.onboarding, callback)
        case "openKyc": presentFlow(.verifyIdentity, callback)
        case "openFunds": presentFlow(.addFunds, callback)
        case "openWallet": presentFlow(.wallet, callback)
        case "openDemographics": presentFlow(.demographicCollection, callback)

        case "getUserTournamentRewards":
            guard let tournamentId = args["tournamentId"] as? String else {
                callback(invalidArgs("tournamentId is required."))
                return
            }
            Task { @MainActor in
                guard let client = LucraClientHolder.shared.client else {
                    // Rewards are non-critical; return empty rather than failing.
                    callback([])
                    return
                }
                let outcome = await client.api
                    .getUserTournamentRewards(
                        viewed: nil,
                        claimed: nil,
                        tournamentId: tournamentId
                    )
                switch outcome {
                case .success(let rewards):
                    callback(rewards.map { earned in
                        [
                            "rewardId": earned.reward.id,
                            "title": earned.reward.title,
                            "description": earned.reward.descriptor as Any,
                            "imageUrl": earned.reward.iconURL as Any,
                            "claimed": earned.claimedAt != nil,
                        ]
                    })
                case .failure:
                    callback([])
                }
            }

        case "signOut":
            Task { @MainActor in
                if let client = LucraClientHolder.shared.client {
                    await client.logout()
                }
                callback(nil)
            }

        default:
            callback(FlutterMethodNotImplemented)
        }
    }

    // MARK: Flow presentation

    private static func presentFlow(
        _ flow: LucraFlow,
        _ callback: LucraFlutterResult
    ) {
        Task { @MainActor in
            guard let client = LucraClientHolder.shared.client else {
                callback(notInitializedError())
                return
            }
            guard let presenter = topViewController() else {
                callback(FlutterError(
                    code: "LUCRA_UNKNOWN",
                    message: "No view controller available to present the Lucra flow.",
                    details: nil
                ))
                return
            }
            presenter.present(
                lucraFlow: flow,
                client: client,
                animated: true
            )
            callback(nil)
        }
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    // MARK: Error mapping

    private static func invalidArgs(_ message: String) -> FlutterError {
        FlutterError(code: "LUCRA_UNKNOWN", message: message, details: nil)
    }

    private static func notInitializedError() -> FlutterError {
        FlutterError(
            code: "LUCRA_NOT_INITIALIZED",
            message: "Lucra SDK is not initialized. Call initialize first.",
            details: nil
        )
    }

    /// Maps a Lucra `TournamentError` into a `FlutterError` whose `code` matches
    /// `LucraErrorCode`, so the Dart layer surfaces the right recovery flow.
    private static func mapTournamentError(_ error: TournamentError) -> FlutterError {
        switch error {
        case .user(let userError):
            return mapUserStateError(userError)
        case .location(let locationError):
            return FlutterError(
                code: "LUCRA_LOCATION",
                message: locationMessage(locationError),
                details: nil
            )
        case .customError(let message):
            // The SDK has no typed "already joined" error, so detect a
            // duplicate-join / open-attempt rejection from the message (e.g.
            // "You already have an open attempt. You can't re-join until all are
            // completed.") and route it as already-joined so the UI reconciles
            // to the registered state instead of showing a hard error.
            if isAlreadyJoinedMessage(message) {
                return FlutterError(code: "LUCRA_ALREADY_JOINED", message: message, details: nil)
            }
            return FlutterError(code: "LUCRA_UNKNOWN", message: message, details: nil)
        case .featureDisabled:
            return FlutterError(
                code: "LUCRA_UNKNOWN",
                message: "This Lucra feature is not enabled.",
                details: nil
            )
        case .unknown:
            return FlutterError(
                code: "LUCRA_UNKNOWN",
                message: "Something went wrong with Lucra.",
                details: nil
            )
        @unknown default:
            return FlutterError(
                code: "LUCRA_UNKNOWN",
                message: "Something went wrong with Lucra.",
                details: nil
            )
        }
    }

    /// Conservatively detects a "you already joined / open attempt" rejection
    /// from a free-text SDK message so a genuine duplicate-join is reconciled to
    /// the registered state rather than surfaced as a hard error.
    private static func isAlreadyJoinedMessage(_ message: String) -> Bool {
        let text = message.lowercased()
        return text.contains("already") && (text.contains("attempt") || text.contains("join"))
    }

    private static func mapUserStateError(_ error: UserStateError) -> FlutterError {
        switch error {
        case .notInitialized:
            // Not onboarded / no Lucra session → route the user to login.
            return FlutterError(
                code: "LUCRA_AUTHENTICATION",
                message: "Sign in to Lucra to continue.",
                details: nil
            )
        case .unverified:
            return FlutterError(
                code: "LUCRA_COMPLIANCE_REQUIRED",
                message: "Identity verification is required to continue.",
                details: nil
            )
        case .insufficientFunds:
            return FlutterError(
                code: "LUCRA_INSUFFICIENT_FUNDS",
                message: "Insufficient funds for this entry.",
                details: nil
            )
        case .demographicInformationMissing:
            return FlutterError(
                code: "LUCRA_COMPLIANCE_REQUIRED",
                message: "Additional information is required to continue.",
                details: nil
            )
        case .notAllowed:
            return FlutterError(
                code: "LUCRA_UNKNOWN",
                message: "This action is not allowed for your account.",
                details: nil
            )
        @unknown default:
            return FlutterError(
                code: "LUCRA_UNKNOWN",
                message: "Lucra account state error.",
                details: nil
            )
        }
    }

    private static func locationMessage(_ error: LocationError) -> String {
        switch error {
        case .unauthorized:
            return "Location permission is required. Enable it in Settings."
        case .unableToDetermineLocation:
            return "Could not verify your location. Please try again."
        case .clError:
            return "Location services are unavailable. Please try again."
        @unknown default:
            return "Location verification failed."
        }
    }
}
