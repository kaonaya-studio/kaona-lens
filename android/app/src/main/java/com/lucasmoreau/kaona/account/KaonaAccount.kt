package com.lucasmoreau.kaona.account

import android.app.Activity
import android.app.Application
import android.content.Context
import android.os.Build
import android.os.Bundle
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.AppLanguage
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.app.Prefs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * The Kaona ID this phone is signed in with, if any.
 *
 * Signing in is by a six-digit code sent by e-mail, as in the other Kaona
 * apps: there is no password to keep. What is kept is the session, encrypted,
 * and the address it belongs to, to show it.
 */
object KaonaAccount {
    data class User(val email: String?, val handle: String) {
        val label: String get() = email ?: handle.ifEmpty { "Kaona ID" }
    }

    /** What a synchronisation brought to this phone, for the camera to take up. */
    data class Pulled(val camera: Boolean, val recipes: Boolean, val looks: Boolean)

    private lateinit var context: Context
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val userState = MutableStateFlow<User?>(null)
    val user: StateFlow<User?> get() = userState
    private val syncingState = MutableStateFlow(false)
    val isSyncing: StateFlow<Boolean> get() = syncingState
    private val noteState = MutableStateFlow<String?>(null)
    /** What the last synchronisation did, or why it did not happen. */
    val syncNote: StateFlow<String?> get() = noteState
    private val lastSyncState = MutableStateFlow(0L)
    val lastSync: StateFlow<Long> get() = lastSyncState
    private val pulledFlow = MutableSharedFlow<Pulled>(extraBufferCapacity = 4)
    val pulled: SharedFlow<Pulled> get() = pulledFlow

    private var lastAutomaticSync = 0L

    val isSignedIn: Boolean get() = userState.value != null

    /** Called once at launch. With no session there is nothing to do, and nothing is asked of the network. */
    fun init(application: Application) {
        context = application
        KaonaApi.Session.init(application)
        if (KaonaApi.Session.token != null) {
            userState.value = User(Prefs.store.getString("kaona.account.email", null),
                Prefs.store.getString("kaona.account.handle", "") ?: "")
            lastSyncState.value = Prefs.store.getLong("kaona.account.lastSync", 0L)
        }
        application.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            // Coming back to the app: what changed elsewhere, at most every ten minutes.
            override fun onActivityStarted(activity: Activity) {
                if (!isSignedIn || System.currentTimeMillis() - lastAutomaticSync < 600_000) return
                lastAutomaticSync = System.currentTimeMillis()
                scope.launch {
                    refresh()
                    sync()
                }
            }
            // Leaving it: what changed here.
            override fun onActivityStopped(activity: Activity) { if (isSignedIn) sync() }
            override fun onActivityCreated(activity: Activity, state: Bundle?) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        })
    }

    // Signing in and out. All of these block: call them off the main thread.

    /** Asks for a code to be sent to this address. */
    suspend fun requestCode(email: String) = withContext(Dispatchers.IO) {
        // Said to be Kaona Lens, in its language: the mail then carries a link
        // that opens this app, beside the code.
        // A secret only this app knows, sent with the request and needed with
        // the mail's link: an app that catches the link - any app can declare
        // kaonalens:// - cannot sign in with it.
        val nonce = ByteArray(32).also { java.security.SecureRandom().nextBytes(it) }
            .let { android.util.Base64.encodeToString(it, android.util.Base64.URL_SAFE or android.util.Base64.NO_PADDING or android.util.Base64.NO_WRAP) }
        KaonaApi.call("POST", "/v1/auth/magic-link", body = JSONObject().put("email", email)
            .put("app", "lens").put("lang", AppLanguage.current.tag).put("nonce", nonce))
        // What a sign-in link must match to be taken: this request, from this phone.
        Prefs.store.edit().putString(PENDING_EMAIL, email.trim().lowercase())
            .putLong(PENDING_AT, System.currentTimeMillis()).putString(PENDING_NONCE, nonce).apply()
        Unit
    }

    private const val PENDING_EMAIL = "kaona.account.pendingEmail"
    private const val PENDING_AT = "kaona.account.pendingAt"
    private const val PENDING_NONCE = "kaona.account.pendingNonce"
    /** A little more than the code lives on the server, fifteen minutes. */
    private const val PENDING_MS = 20 * 60 * 1000L

    /** The address a code was asked for on this phone, if that was recent enough for its link to still be good. */
    private fun pendingEmail(): String? {
        val at = Prefs.store.getLong(PENDING_AT, 0L)
        if (System.currentTimeMillis() - at > PENDING_MS) return null
        return Prefs.store.getString(PENDING_EMAIL, null)?.takeIf { it.isNotEmpty() }
    }

    private fun clearPending() {
        Prefs.store.edit().remove(PENDING_EMAIL).remove(PENDING_AT).remove(PENDING_NONCE).apply()
    }

    // A notice waits until something shows it: a link opened from a cold start
    // is refused in onCreate, before the camera's model exists to collect it.
    private val noticeFlow = MutableSharedFlow<String>(replay = 1, extraBufferCapacity = 4)

    /** Called once a notice has been shown, so a model made later does not show it again. */
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    fun noticeShown() = noticeFlow.resetReplayCache()
    /** What the account has to say while its own screen is not open - a sign-in by the mail's link. */
    val notices: SharedFlow<String> get() = noticeFlow

    /**
     * The link of the sign-in mail, touched on this phone: the session opens
     * without the code being typed. Says how it went, wherever the app is.
     */
    fun signIn(link: android.net.Uri) {
        if (link.scheme != "kaonalens" || link.host != "login") return
        val token = link.getQueryParameter("token")?.takeIf { it.isNotEmpty() } ?: return
        // Any web page can hand the phone a link of this kind, with a token for
        // an account of its choosing: one is taken only while this phone is
        // waiting for it, and never over an account already signed in.
        if (isSignedIn) {
            Diagnostics.log("account: a sign-in link arrived while signed in, ignored")
            noticeFlow.tryEmit(L.t("Already signed in to Kaona ID. Sign out first to use another account."))
            return
        }
        val expected = pendingEmail()
        if (expected == null) {
            Diagnostics.log("account: a sign-in link arrived that was not asked for, ignored")
            noticeFlow.tryEmit(L.t("This sign-in link was not asked for on this phone. Ask for a code in Settings › Kaona ID."))
            return
        }
        scope.launch {
            val message = try {
                val answer = JSONObject(KaonaApi.call("POST", "/v1/auth/magic-link/verify",
                    body = JSONObject().put("token", token).put("nonce", Prefs.store.getString(PENDING_NONCE, "") ?: "")
                        .put("device", "Kaona Lens · ${Build.MODEL}")))
                val session = answer.optString("token").ifEmpty { throw KaonaApi.Failure(0) }
                val email = answer.optJSONObject("user")?.optString("email")?.lowercase()
                if (email != expected) {
                    // A link for another address than the one asked for: the session it opened is closed at once.
                    runCatching { KaonaApi.call("POST", "/v1/auth/logout", session) }
                    Diagnostics.log("account: a sign-in link for another address, refused")
                    throw SecurityException()
                }
                clearPending()
                KaonaApi.Session.token = session
                // A session just opened, perhaps on another account than the last one:
                // what this phone remembered of an account is not carried into it.
                AccountSync.forget()
                adopt(answer.optJSONObject("user"))
                Diagnostics.log("account: signed in by the link")
                sync()
                L.f("Signed in as %@", userState.value?.label ?: "Kaona ID")
            } catch (e: KaonaApi.Failure) {
                if (e.status == 400) L.t("This sign-in link has expired or was already used. Ask for a new code.") else e.message
            } catch (e: SecurityException) {
                L.t("This sign-in link is for another address than the one you entered. Nothing was changed.")
            }
            noticeFlow.tryEmit(message)
        }
    }

    /** Opens the session with the code from the e-mail. */
    suspend fun signIn(email: String, code: String) = withContext(Dispatchers.IO) {
        val answer = JSONObject(KaonaApi.call("POST", "/v1/auth/magic-link/verify",
            body = JSONObject().put("email", email).put("code", code).put("device", "Kaona Lens · ${Build.MODEL}")))
        val token = answer.optString("token").ifEmpty { throw KaonaApi.Failure(0) }
        // A session just opened, perhaps on another account than the last one:
        // what this phone remembered of an account is not carried into it.
        AccountSync.forget()
        KaonaApi.Session.token = token
        clearPending()
        adopt(answer.optJSONObject("user"))
        Diagnostics.log("account: signed in")
        sync()
    }

    /** Checks the session is still good. */
    fun refresh() {
        val token = KaonaApi.Session.token ?: return
        try {
            adopt(JSONObject(KaonaApi.call("GET", "/v1/auth/me", token)).optJSONObject("user"))
        } catch (e: KaonaApi.Failure) {
            if (e.status == 401) {
                forget()
                Diagnostics.log("account: the session had ended")
            }
        }
    }

    suspend fun signOut() = withContext(Dispatchers.IO) {
        KaonaApi.Session.token?.let { token -> runCatching { KaonaApi.call("POST", "/v1/auth/logout", token) } }
        forget()
        Diagnostics.log("account: signed out")
    }

    /**
     * Deletes the account and everything kept with it on the server. What is
     * on this phone - photographs, looks, recipes - stays.
     */
    suspend fun deleteAccount() = withContext(Dispatchers.IO) {
        val token = KaonaApi.Session.token ?: return@withContext
        KaonaApi.call("DELETE", "/v1/me", token)
        forget()
        Diagnostics.log("account: deleted")
    }

    private fun adopt(fields: JSONObject?) {
        val email = fields?.optString("email")?.takeIf { it.isNotEmpty() && !fields.isNull("email") }
        val handle = fields?.optString("handle").orEmpty()
        Prefs.store.edit().putString("kaona.account.email", email).putString("kaona.account.handle", handle).apply()
        userState.value = User(email, handle)
    }

    private fun forget() {
        KaonaApi.Session.token = null
        Prefs.store.edit().remove("kaona.account.email").remove("kaona.account.handle").remove("kaona.account.lastSync").apply()
        AccountSync.forget()
        userState.value = null
        lastSyncState.value = 0L
        noteState.value = null
    }

    // Another Kaona app, signed in from this one.

    /**
     * What a pairing code belongs to, as kaona-api tells it (POST /v1/auth/device-code/lookup).
     * [device] is the name the other device gave itself - its own words, never proof.
     * What the server adds of its own: when the code was asked for, and whether
     * it was asked from another network than this phone's.
     */
    data class Pairing(
        val device: String,
        /** When the code was asked for, in the server's milliseconds; null when it does not say. */
        val requestedAt: Long?,
        /** When the code expires, likewise. */
        val expiresAt: Long?,
        /**
         * True only when the server answered `sameNetwork: false`. It never
         * answers true (two people behind one relay share an address), so
         * anything else - null, missing - says nothing, and is never shown as
         * reassuring.
         */
        val otherNetwork: Boolean,
    ) {
        /**
         * Whole minutes since the code was asked for; null when the server did
         * not say, or when this phone's clock is too far from the server's for
         * the figure to mean anything (older than the code can live).
         */
        fun ageMinutes(now: Long = System.currentTimeMillis()): Long? {
            val at = requestedAt ?: return null
            val age = (now - at).coerceAtLeast(0L)
            val lifetime = expiresAt?.let { it - at }?.takeIf { it > 0 } ?: PAIRING_LIFETIME_MS
            if (age > lifetime + 60_000L) return null
            return age / 60_000L
        }
    }

    /** How long a pairing code lives on the server, when it does not say. */
    private const val PAIRING_LIFETIME_MS = 5 * 60 * 1000L

    /** What a pairing code belongs to, with what the server knows of it. */
    suspend fun lookUp(code: String): Pairing = withContext(Dispatchers.IO) {
        val token = KaonaApi.Session.token ?: throw KaonaApi.Failure(401)
        val answer = JSONObject(KaonaApi.call("POST", "/v1/auth/device-code/lookup", token, JSONObject().put("code", code)))
        fun millis(key: String): Long? =
            if (answer.has(key) && !answer.isNull(key)) answer.optLong(key, 0L).takeIf { it > 0 } else null
        Pairing(
            device = text(answer, "device"),
            requestedAt = millis("requestedAt"),
            expiresAt = millis("expiresAt"),
            // Only a JSON false counts: a null, a missing field or anything else says nothing.
            otherNetwork = answer.opt("sameNetwork") == false,
        )
    }

    /** A string field, "" when missing or null (optString would give "null"). */
    private fun text(fields: JSONObject, key: String): String =
        if (fields.has(key) && !fields.isNull(key)) fields.optString(key) else ""

    /** Signs that device in to this account. */
    suspend fun approve(code: String) = withContext(Dispatchers.IO) {
        val token = KaonaApi.Session.token ?: throw KaonaApi.Failure(401)
        KaonaApi.call("POST", "/v1/auth/device-code/approve", token, JSONObject().put("code", code))
        Diagnostics.log("account: another device signed in from here")
    }

    // The devices this account is open on (kaona-api GET/DELETE /v1/me/sessions):
    // to see them, and to sign out one approved by mistake. Never a token, only
    // each session's id, its device's name and its dates.

    /** One open session of the account. [device] is already cleaned for display. */
    data class DeviceSession(val id: String, val device: String, val lastSeenAt: Long, val current: Boolean)

    /** The server's session ids; anything else is never put in a path. */
    private val SESSION_ID = Regex("^s_[A-Za-z0-9_-]{1,40}$")

    suspend fun sessions(): List<DeviceSession> = withContext(Dispatchers.IO) {
        authorized { token ->
            val list = JSONObject(KaonaApi.call("GET", "/v1/me/sessions", token)).optJSONArray("sessions")
            (0 until (list?.length() ?: 0)).mapNotNull { index ->
                val fields = list?.optJSONObject(index) ?: return@mapNotNull null
                val id = text(fields, "id").takeIf { SESSION_ID.matches(it) } ?: return@mapNotNull null
                DeviceSession(id, deviceLabel(text(fields, "device")), fields.optLong("lastSeenAt", 0L),
                    fields.optBoolean("current", false))
            }
        }
    }

    /** Signs out one session of the account, on whatever device it is. */
    suspend fun signOut(session: String) = withContext(Dispatchers.IO) {
        require(SESSION_ID.matches(session))
        authorized { token -> KaonaApi.call("DELETE", "/v1/me/sessions/$session", token) }
        Diagnostics.log("account: a device was signed out from here")
    }

    /** Signs out every session but this phone's. Returns how many were. */
    suspend fun signOutOthers(): Int = withContext(Dispatchers.IO) {
        val revoked = authorized { token -> JSONObject(KaonaApi.call("DELETE", "/v1/me/sessions", token)).optInt("revoked", 0) }
        Diagnostics.log("account: $revoked other devices signed out from here")
        revoked
    }

    /** A call with the session; a 401 means it has ended here too, and the account is forgotten. */
    private inline fun <T> authorized(work: (String) -> T): T {
        val token = KaonaApi.Session.token ?: throw KaonaApi.Failure(401)
        try {
            return work(token)
        } catch (e: KaonaApi.Failure) {
            if (e.status == 401) forget()
            throw e
        }
    }

    /**
     * A device's name as another device chose it: control, invisible and
     * direction characters out - a name must not pass for another - and 60
     * characters at most.
     */
    internal fun deviceLabel(raw: String): String {
        val kept = raw.map { c ->
            val type = Character.getType(c)
            if (Character.isISOControl(c) || type == Character.FORMAT.toInt() || type == Character.LINE_SEPARATOR.toInt() ||
                type == Character.PARAGRAPH_SEPARATOR.toInt()) ' ' else c
        }.joinToString("")
        val clean = kept.trim().replace(Regex("\\s+"), " ")
        return if (clean.length > 60) clean.take(59) + "…" else clean
    }

    /** The code inside a Kaona pairing QR code (`KAONA-PAIR:ABCD-EFGH`), or null. */
    fun pairingCode(text: String): String? {
        val prefix = "KAONA-PAIR:"
        if (!text.uppercase().startsWith(prefix)) return null
        return text.drop(prefix.length).trim().takeIf { it.isNotEmpty() && it.length <= 20 }
    }

    /** Brings this phone and the account level, in the background. Asking twice while one runs does nothing. */
    fun sync() {
        val token = KaonaApi.Session.token ?: return
        if (!isSignedIn || !syncingState.compareAndSet(false, true)) return
        scope.launch {
            val outcome = AccountSync.run(context, token)
            syncingState.value = false
            when (outcome) {
                is AccountSync.Outcome.Done -> {
                    val now = System.currentTimeMillis()
                    lastSyncState.value = now
                    Prefs.store.edit().putLong("kaona.account.lastSync", now).apply()
                    noteState.value = outcome.summary
                    if (outcome.pulled.camera || outcome.pulled.recipes || outcome.pulled.looks) pulledFlow.tryEmit(outcome.pulled)
                }
                AccountSync.Outcome.SignedOut -> forget()
                is AccountSync.Outcome.Failed -> noteState.value = outcome.message
            }
        }
    }
}
