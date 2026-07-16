package io.lucra.flutter

import android.app.Application
import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.fragment.app.DialogFragment
import androidx.fragment.app.FragmentActivity
import com.lucrasports.sdk.core.LucraClient
import com.lucrasports.sdk.core.LucraClient.Companion.Environment
import com.lucrasports.sdk.core.contest.tournament.PoolTournament
import com.lucrasports.sdk.core.style_guide.ClientTheme
import com.lucrasports.sdk.core.style_guide.ColorStyle
import com.lucrasports.sdk.core.ui.LucraFlowListener
import com.lucrasports.sdk.core.ui.LucraUiProvider
import com.lucrasports.sdk.core.user.SDKUser
import com.lucrasports.sdk.core.user.SDKUserResult
import com.lucrasports.sdk.ui.LucraUi
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.launchIn
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch

/**
 * `MethodChannel` bridge backing the Dart `LucraMethodChannelService`, mirroring
 * the iOS `LucraFlutterPlugin`. Channel name, method names, and error `code`s
 * are the shared contract; error codes mirror Dart's `LucraErrorCode` so the
 * Dart layer maps them into typed `LucraException`s.
 *
 * The on-device Lucra SDK is a process-wide singleton (`LucraClient`). It is
 * initialized lazily from the Flutter `initialize` call. The host Activity must
 * be a `FlutterFragmentActivity` (the SDK presents its flows as
 * `DialogFragment`s via the support fragment manager). Never log tokens / KYC /
 * deposit / PII.
 */
class LucraFlutterPlugin : FlutterPlugin, ActivityAware {

    companion object {
        const val CHANNEL_NAME = "lucra_sdk_channel"

        // Dart-side method that receives native login-status pushes.
        private const val LOGIN_STATUS_CHANGED = "onLoginStatusChanged"
        // Dart-side method that receives native cash-balance pushes.
        private const val BALANCE_CHANGED = "onBalanceChanged"
        // Dart-side method that receives native KYC-status pushes.
        private const val KYC_STATUS_CHANGED = "onKycStatusChanged"
        private const val STATUS_LOGGED_IN = "loggedIn"
        private const val STATUS_LOGGED_OUT = "loggedOut"
        private const val KYC_VERIFIED = "verified"
        private const val KYC_UNVERIFIED = "unverified"

        // Mirror of Dart `LucraErrorCode`.
        private const val CODE_AUTHENTICATION = "LUCRA_AUTHENTICATION"
        private const val CODE_LOCATION = "LUCRA_LOCATION"
        private const val CODE_COMPLIANCE_REQUIRED = "LUCRA_COMPLIANCE_REQUIRED"
        private const val CODE_INSUFFICIENT_FUNDS = "LUCRA_INSUFFICIENT_FUNDS"
        private const val CODE_MISSING_EXTERNAL_ID = "LUCRA_MISSING_EXTERNAL_ID"
        private const val CODE_ALREADY_JOINED = "LUCRA_ALREADY_JOINED"
        private const val CODE_UNKNOWN = "LUCRA_UNKNOWN"
    }

    private val mainScope = CoroutineScope(Dispatchers.Main)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var initialized = false

    private var applicationContext: Context? = null
    private var activity: FragmentActivity? = null

    // Retained so the bridge can push native → Dart login-status updates.
    private var channel: MethodChannel? = null
    private var observingUser = false

    // Last KYC status pushed to Dart, used to dedupe `onKycStatusChanged`
    // emissions (the SDKUser flow has no built-in `removeDuplicates`).
    private var lastKycStatus: String? = null

    // MARK: FlutterPlugin

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME)
            .also { it.setMethodCallHandler { call, result -> handle(call, result) } }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        applicationContext = null
    }

    // MARK: ActivityAware

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity as? FragmentActivity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity as? FragmentActivity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "initialize" -> initialize(call, result)
            "signIn" -> signIn(call, result)
            "getKycStatus" -> getKycStatus(result)
            "getLoginStatus" -> getLoginStatus(result)
            "getBalance" -> getBalance(result)
            "joinTournament" -> joinTournament(call, result)
            "submitUserScore" -> submitUserScore(call, result)
            "openOnboarding" -> presentFlow(LucraUiProvider.LucraFlow.Login, result)
            "openKyc" -> presentFlow(LucraUiProvider.LucraFlow.VerifyIdentity, result)
            "openFunds" -> presentFlow(LucraUiProvider.LucraFlow.AddFunds, result)
            "openWallet" -> presentFlow(LucraUiProvider.LucraFlow.Wallet, result)
            "openDemographics" ->
                presentFlow(LucraUiProvider.LucraFlow.DemographicForm, result)
            "getUserTournamentRewards" -> getUserTournamentRewards(call, result)
            "signOut" -> signOut(result)
            else -> result.notImplemented()
        }
    }

    // MARK: Lifecycle

    private fun initialize(call: MethodCall, result: MethodChannel.Result) {
        val environmentName = call.argument<String>("environment") ?: "sandbox"
        val mobileKey = call.argument<String>("mobileKey")
        val application = applicationContext?.applicationContext as? Application
        if (mobileKey.isNullOrEmpty()) {
            result.error(
                CODE_UNKNOWN,
                "mobileKey is required to initialize the Lucra SDK.",
                null,
            )
            return
        }
        if (application == null) {
            result.error(CODE_UNKNOWN, "Plugin is not attached to an application.", null)
            return
        }
        mainScope.launch {
            try {
                if (!initialized) {
                    val environment =
                        if (environmentName.lowercase() == "production") {
                            Environment.PRODUCTION
                        } else {
                            Environment.SANDBOX
                        }

                    // NOTE: Lucra Android 6.3.0's `initialize` has no `autoJoin`
                    // parameter (unlike iOS). Free-tournament auto-join defaults to
                    // on; if it must be disabled, do it via a later SDK release that
                    // exposes the toggle.
                    LucraClient.initialize(
                        application = application,
                        lucraUiProvider = buildLucraUi(),
                        apiKey = mobileKey,
                        environment = environment,
                        outputLogs = false,
                        clientTheme = parseClientTheme(call) ?: ClientTheme(),
                    )
                    initialized = true
                }
                startObservingUser()
                reply(result) { it.success(true) }
            } catch (e: Exception) {
                reply(result) {
                    it.error(CODE_UNKNOWN, e.message ?: "Lucra initialize failed.", null)
                }
            }
        }
    }

    private fun buildLucraUi(): LucraUi = LucraUi(
        lucraFlowListener = object : LucraFlowListener {
            // Every entry point in this bridge is launched as a full-screen
            // `LucraDialogFragment` (see `presentFlow`). Per Lucra's docs, when
            // flows are already presented as full-screen dialogs, nested entry
            // points (e.g. the Login flow the Wallet/AddFunds flow triggers when
            // the user has no Lucra session) must render inside the existing
            // dialog's viewport. Returning `true` and re-presenting here launches
            // onboarding a second time, which the SDK rejects with
            // "User is already onboarding!". Returning `false` hands nested-flow
            // presentation back to the SDK.
            override fun launchNewLucraFlowEntryPoint(
                entryLucraFlow: LucraUiProvider.LucraFlow,
            ): Boolean = false

            override fun onFlowDismissRequested(entryLucraFlow: LucraUiProvider.LucraFlow) {
                val host = activity ?: return
                host.supportFragmentManager
                    .findFragmentByTag(entryLucraFlow.toString())
                    ?.let { fragment ->
                        if (fragment is DialogFragment) {
                            fragment.dismiss()
                        } else {
                            host.supportFragmentManager
                                .beginTransaction()
                                .remove(fragment)
                                .commit()
                        }
                    }
            }
        },
    )

    /**
     * Builds a [ClientTheme] from the optional `theme` map sent by the Dart
     * `LucraTheme`. The same palette drives light and dark color styles since
     * host apps typically pick saturated brand colors that read well on both
     * surfaces (mirrors the iOS universal theme). Returns `null` when the host
     * app did not configure a theme, so the SDK default applies.
     */
    private fun parseClientTheme(call: MethodCall): ClientTheme? {
        val theme = call.argument<Map<String, Any?>>("theme") ?: return null
        val primary = theme["primary"] as? String ?: return null
        val colors = ColorStyle(
            primary = primary,
            secondary = theme["secondary"] as? String ?: primary,
            tertiary = theme["tertiary"] as? String ?: primary,
            onPrimary = theme["onPrimary"] as? String ?: "#FFFFFF",
            onSecondary = theme["onSecondary"] as? String ?: "#FFFFFF",
            onTertiary = theme["onTertiary"] as? String ?: "#FFFFFF",
        )
        return ClientTheme(
            lightColorStyle = colors,
            darkColorStyle = colors,
        )
    }

    // MARK: Auth

    private fun signIn(call: MethodCall, result: MethodChannel.Result) {
        val externalId = call.argument<String>("externalId")
        if (externalId.isNullOrEmpty()) {
            result.error(
                CODE_MISSING_EXTERNAL_ID,
                "externalId is required to sign in to Lucra.",
                null,
            )
            return
        }
        // The `configure` callback is a recurring user-state observer, not a
        // one-shot completion: the SDK invokes it again on every later user-state
        // change (e.g. queued-until-login first, then again once login finishes).
        // A MethodChannel.Result is strictly one-shot — a second reply is a fatal
        // "Reply already submitted" — so deliver only the first outcome and
        // silently ignore the rest. Never unregister or throw: the SDK owns the
        // observer's lifecycle.
        val replied = java.util.concurrent.atomic.AtomicBoolean(false)
        fun replyOnce(block: (MethodChannel.Result) -> Unit) {
            if (replied.compareAndSet(false, true)) {
                reply(result, block)
            }
        }
        mainScope.launch {
            try {
                LucraClient.waitForLucraClient()
                // Bind the host user to the Lucra user via metadata. The key mirrors
                // the iOS bridge so both platforms link the same external identity.
                LucraClient().configure(
                    SDKUser(metadata = mapOf("externalId" to externalId)),
                ) { sdkResult ->
                    when (sdkResult) {
                        is SDKUserResult.Error -> replyOnce {
                            it.error(
                                CODE_AUTHENTICATION,
                                sdkResult.error.message ?: "Lucra authentication failed.",
                                null,
                            )
                        }
                        // Success, queued-until-login, and other transient states are
                        // all treated as a successful sign-in attempt: the SDK will
                        // finish binding once login completes.
                        else -> replyOnce { it.success(true) }
                    }
                }
            } catch (e: Exception) {
                replyOnce {
                    it.error(CODE_AUTHENTICATION, e.message ?: "Lucra authentication failed.", null)
                }
            }
        }
    }

    /**
     * Best-effort proactive KYC check. Resolves the current Lucra user id via
     * `getSDKUser`, then queries `checkUsersKYCStatus`. Replies with one of
     * `"verified"`, `"unverified"`, or `"unknown"`. Never errors: any failure or
     * missing user resolves to `"unknown"` so the Dart layer can fall back to the
     * SDK's reactive compliance handling instead of blocking the user.
     */
    private fun getKycStatus(result: MethodChannel.Result) {
        val replied = java.util.concurrent.atomic.AtomicBoolean(false)
        fun replyOnce(status: String) {
            if (replied.compareAndSet(false, true)) {
                reply(result) { it.success(status) }
            }
        }
        mainScope.launch {
            try {
                LucraClient.waitForLucraClient()
                LucraClient().getSDKUser { sdkResult ->
                    if (sdkResult is SDKUserResult.Success) {
                        val userId = sdkResult.sdkUser.userId
                        if (userId.isNullOrEmpty()) {
                            replyOnce("unknown")
                        } else {
                            LucraClient().checkUsersKYCStatus(
                                userId,
                                object : LucraClient.LucraKYCStatusListener {
                                    override fun onKYCStatusAvailable(isVerified: Boolean) {
                                        replyOnce(if (isVerified) KYC_VERIFIED else KYC_UNVERIFIED)
                                    }

                                    override fun onKYCStatusCheckFailed(exception: Exception) {
                                        replyOnce("unknown")
                                    }
                                },
                            )
                        }
                    } else {
                        replyOnce("unknown")
                    }
                }
            } catch (e: Exception) {
                replyOnce("unknown")
            }
        }
    }

    /**
     * Best-effort one-shot login check. Resolves the current Lucra user via
     * `getSDKUser`: a non-empty `userId` means the user has a real native
     * session (`"loggedIn"`), an empty/absent user means `"loggedOut"`, and any
     * failure resolves to `"unknown"` so the Dart layer never forces a login CTA.
     */
    private fun getLoginStatus(result: MethodChannel.Result) {
        val replied = java.util.concurrent.atomic.AtomicBoolean(false)
        fun replyOnce(status: String) {
            if (replied.compareAndSet(false, true)) {
                reply(result) { it.success(status) }
            }
        }
        mainScope.launch {
            try {
                LucraClient.waitForLucraClient()
                LucraClient().getSDKUser { sdkResult ->
                    if (sdkResult is SDKUserResult.Success) {
                        val userId = sdkResult.sdkUser.userId
                        replyOnce(if (userId.isNullOrEmpty()) STATUS_LOGGED_OUT else STATUS_LOGGED_IN)
                    } else if (sdkResult is SDKUserResult.NotLoggedIn) {
                        replyOnce(STATUS_LOGGED_OUT)
                    } else {
                        replyOnce("unknown")
                    }
                }
            } catch (e: Exception) {
                replyOnce("unknown")
            }
        }
    }

    /**
     * Best-effort one-shot balance read. Resolves the current Lucra user via
     * `getSDKUser` and replies with `sdkUser.balance` (a `Double` in USD, or
     * `null`). Never errors: any failure or missing user resolves to `null` so
     * the Dart layer treats it as "balance unavailable" rather than zero.
     */
    private fun getBalance(result: MethodChannel.Result) {
        val replied = java.util.concurrent.atomic.AtomicBoolean(false)
        fun replyOnce(balance: Double?) {
            if (replied.compareAndSet(false, true)) {
                reply(result) { it.success(balance) }
            }
        }
        mainScope.launch {
            try {
                LucraClient.waitForLucraClient()
                LucraClient().getSDKUser { sdkResult ->
                    if (sdkResult is SDKUserResult.Success) {
                        replyOnce(sdkResult.sdkUser.balance)
                    } else {
                        replyOnce(null)
                    }
                }
            } catch (e: Exception) {
                replyOnce(null)
            }
        }
    }

    /**
     * Observes the SDK's authenticated user and pushes login-status changes back
     * to Dart via [LOGIN_STATUS_CHANGED] so the UI can react when the user
     * completes login or logs out. Idempotent: only one observer is attached.
     * Only definitive states (`Success` / `NotLoggedIn`) are pushed; transient
     * states (`Loading`, `Error`) are ignored so the UI never flickers. Each
     * `Success` also pushes the user's cash balance via [BALANCE_CHANGED] so the
     * wallet card stays live without polling.
     */
    private fun startObservingUser() {
        if (observingUser) return
        observingUser = true
        try {
            LucraClient().observeSDKUserFlow()
                .onEach { sdkResult ->
                    val status = when (sdkResult) {
                        is SDKUserResult.Success ->
                            if (sdkResult.sdkUser.userId.isNullOrEmpty()) {
                                STATUS_LOGGED_OUT
                            } else {
                                STATUS_LOGGED_IN
                            }
                        is SDKUserResult.NotLoggedIn -> STATUS_LOGGED_OUT
                        else -> null
                    }
                    if (status != null) {
                        mainHandler.post {
                            channel?.invokeMethod(LOGIN_STATUS_CHANGED, status)
                        }
                    }
                    if (sdkResult is SDKUserResult.Success) {
                        val balance = sdkResult.sdkUser.balance
                        mainHandler.post {
                            channel?.invokeMethod(BALANCE_CHANGED, balance)
                        }
                        pushKycStatus(sdkResult.sdkUser.userId)
                    }
                }
                .launchIn(mainScope)
        } catch (e: Exception) {
            observingUser = false
        }
    }

    /**
     * Resolves and pushes the KYC status for [userId] to Dart via
     * [KYC_STATUS_CHANGED] so the join flow can auto-resume once the user
     * finishes verification. Deduped against [lastKycStatus]. A missing user id
     * or a failed check resolves to `"unknown"` (never blocks the user). Mirrors
     * the dedupe + push pattern used for login/balance.
     */
    private fun pushKycStatus(userId: String?) {
        if (userId.isNullOrEmpty()) {
            emitKycStatus("unknown")
            return
        }
        LucraClient().checkUsersKYCStatus(
            userId,
            object : LucraClient.LucraKYCStatusListener {
                override fun onKYCStatusAvailable(isVerified: Boolean) {
                    emitKycStatus(if (isVerified) KYC_VERIFIED else KYC_UNVERIFIED)
                }

                override fun onKYCStatusCheckFailed(exception: Exception) {
                    emitKycStatus("unknown")
                }
            },
        )
    }

    private fun emitKycStatus(status: String) {
        if (status == lastKycStatus) return
        lastKycStatus = status
        mainHandler.post {
            channel?.invokeMethod(KYC_STATUS_CHANGED, status)
        }
    }

    // MARK: Tournaments

    private fun joinTournament(call: MethodCall, result: MethodChannel.Result) {
        val tournamentId = call.argument<String>("tournamentId")
        if (tournamentId.isNullOrEmpty()) {
            result.error(CODE_UNKNOWN, "tournamentId is required.", null)
            return
        }
        // Guard against the SDK callback firing more than once: a
        // MethodChannel.Result is strictly one-shot and a second reply is a
        // fatal "Reply already submitted" (see `signIn`).
        val replied = java.util.concurrent.atomic.AtomicBoolean(false)
        fun replyOnce(block: (MethodChannel.Result) -> Unit) {
            if (replied.compareAndSet(false, true)) {
                reply(result, block)
            }
        }
        mainScope.launch {
            try {
                LucraClient.waitForLucraClient()
                // The Android headless `joinTournament` takes only the tournament id;
                // any backend join code is unused on this platform.
                LucraClient().joinTournament(tournamentId) { outcome ->
                    when (outcome) {
                        is PoolTournament.JoinTournamentResult.Success -> replyOnce {
                            it.success(mapOf("tournamentId" to tournamentId))
                        }
                        is PoolTournament.JoinTournamentResult.Failure -> replyOnce {
                            val (code, message) = mapTournamentFailure(outcome.failure)
                            it.error(code, message, null)
                        }
                    }
                }
            } catch (e: Exception) {
                replyOnce { it.error(CODE_UNKNOWN, e.message ?: "Failed to join.", null) }
            }
        }
    }

    private fun submitUserScore(call: MethodCall, result: MethodChannel.Result) {
        val tournamentId = call.argument<String>("tournamentId")
        val score = call.argument<Number>("score")?.toDouble()
        if (tournamentId.isNullOrEmpty() || score == null) {
            result.error(CODE_UNKNOWN, "tournamentId and score are required.", null)
            return
        }
        // Guard against the SDK callback firing more than once: a
        // MethodChannel.Result is strictly one-shot and a second reply is a
        // fatal "Reply already submitted" (see `signIn`).
        val replied = java.util.concurrent.atomic.AtomicBoolean(false)
        fun replyOnce(block: (MethodChannel.Result) -> Unit) {
            if (replied.compareAndSet(false, true)) {
                reply(result, block)
            }
        }
        mainScope.launch {
            try {
                LucraClient.waitForLucraClient()
                LucraClient().submitUserScore(
                    score = score,
                    tournamentId = tournamentId,
                    isFinal = false,
                    metadata = emptyMap(),
                ) { outcome ->
                    when (outcome) {
                        is PoolTournament.SubmitTournamentScoreResult.SubmitTournamentsScoreOutput ->
                            replyOnce { it.success(null) }
                        is PoolTournament.SubmitTournamentScoreResult.Failure -> replyOnce {
                            val (code, message) = mapTournamentFailure(outcome.failure)
                            it.error(code, message, null)
                        }
                    }
                }
            } catch (e: Exception) {
                replyOnce {
                    it.error(CODE_UNKNOWN, e.message ?: "Failed to submit score.", null)
                }
            }
        }
    }

    private fun getUserTournamentRewards(call: MethodCall, result: MethodChannel.Result) {
        // Lucra Android 6.3.0 does not expose a headless `getUserTournamentRewards`
        // API (it was added in a later release). Rewards are non-critical and the
        // Dart contract tolerates an empty list, so return empty here. Wire this to
        // the real reward API once the Android SDK is bumped to a version that
        // exposes it (mirror the iOS reward mapping at that point).
        result.success(emptyList<Map<String, Any?>>())
    }

    // MARK: Flows

    private fun presentFlow(
        flow: LucraUiProvider.LucraFlow,
        result: MethodChannel.Result,
    ) {
        mainScope.launch {
            try {
                val host = activity
                    ?: throw IllegalStateException(
                        "Lucra flows require a foreground FlutterFragmentActivity host.",
                    )
                LucraClient()
                    .getLucraDialogFragment(flow)
                    .show(host.supportFragmentManager, flow.toString())
                reply(result) { it.success(null) }
            } catch (e: Exception) {
                reply(result) {
                    it.error(CODE_UNKNOWN, e.message ?: "Failed to open Lucra flow.", null)
                }
            }
        }
    }

    private fun signOut(result: MethodChannel.Result) {
        mainScope.launch {
            try {
                val context = activity ?: applicationContext
                if (context != null) LucraClient().logout(context)
            } catch (_: Exception) {
                // Logout should not surface as a hard failure.
            } finally {
                reply(result) { it.success(null) }
            }
        }
    }

    // MARK: Error mapping

    /**
     * Maps a Lucra [PoolTournament.FailedTournamentCall] into a `(code, message)`
     * pair whose `code` matches Dart's `LucraErrorCode`, so the Dart layer
     * surfaces the right recovery flow. Mirrors the iOS error mapping.
     */
    private fun mapTournamentFailure(
        failure: PoolTournament.FailedTournamentCall,
    ): Pair<String, String> = when (failure) {
        is PoolTournament.FailedTournamentCall.UserStateError.NotInitialized ->
            CODE_AUTHENTICATION to "Sign in to Lucra to continue."
        is PoolTournament.FailedTournamentCall.UserStateError.Unverified ->
            CODE_COMPLIANCE_REQUIRED to "Identity verification is required to continue."
        is PoolTournament.FailedTournamentCall.UserStateError.InsufficientFunds ->
            CODE_INSUFFICIENT_FUNDS to "Insufficient funds for this entry."
        is PoolTournament.FailedTournamentCall.UserStateError.DemographicInformationMissing ->
            CODE_COMPLIANCE_REQUIRED to "Additional information is required to continue."
        is PoolTournament.FailedTournamentCall.UserStateError.NotAllowed ->
            CODE_UNKNOWN to "This action is not allowed for your account."
        is PoolTournament.FailedTournamentCall.LocationError ->
            CODE_LOCATION to "Location verification failed."
        is PoolTournament.FailedTournamentCall.APIError ->
            if (isAlreadyJoinedMessage(failure.message)) {
                CODE_ALREADY_JOINED to failure.message
            } else {
                CODE_UNKNOWN to failure.message
            }
        else -> CODE_UNKNOWN to "Something went wrong with Lucra."
    }

    /**
     * The SDK has no typed "already joined" failure, so detect it from the
     * message (e.g. "You already have an open attempt. You can't re-join until
     * all are completed."). Matching stays broad but conservative so a genuine
     * duplicate-join is reconciled to the registered state instead of surfacing
     * a hard error.
     */
    private fun isAlreadyJoinedMessage(message: String?): Boolean {
        val text = message?.lowercase() ?: return false
        return text.contains("already") && (text.contains("attempt") || text.contains("join"))
    }

    /** Invokes [block] with [result] on the main thread (MethodChannel requirement). */
    private fun reply(
        result: MethodChannel.Result,
        block: (MethodChannel.Result) -> Unit,
    ) {
        mainHandler.post { block(result) }
    }
}
