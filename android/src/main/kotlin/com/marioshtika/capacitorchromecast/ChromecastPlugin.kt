package com.marioshtika.capacitorchromecast

import android.content.Context
import android.net.Uri
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.view.ContextThemeWrapper
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.fragment.app.FragmentActivity
import androidx.mediarouter.app.MediaRouteButton
import com.getcapacitor.JSObject
import com.getcapacitor.Plugin
import com.getcapacitor.PluginCall
import com.getcapacitor.annotation.CapacitorPlugin
import com.getcapacitor.PluginMethod
import com.google.android.gms.cast.MediaInfo
import com.google.android.gms.cast.MediaLoadRequestData
import com.google.android.gms.cast.framework.CastButtonFactory
import com.google.android.gms.cast.framework.CastContext
import com.google.android.gms.cast.framework.CastSession
import com.google.android.gms.cast.framework.SessionManagerListener

@CapacitorPlugin(name = "Chromecast")
class ChromecastPlugin : Plugin() {
    private class CastSessionNotConnectedException(message: String) : IllegalStateException(message)

    companion object {
        private const val EVENT_SESSION_STATE_CHANGED = "sessionStateChanged"
        private const val INITIALIZED_WITH_DIFFERENT_RECEIVER_MESSAGE =
            "Google Cast is already initialized with a different receiver application ID. Restart the app before changing it."
        private const val CAST_NOT_AVAILABLE_MESSAGE =
            "The native Google Cast device picker is not currently available."
        private const val INVALID_MEDIA_URL_MESSAGE =
            "Media URL must be a valid absolute HTTP(S) URL."
        private const val CAST_SESSION_NOT_CONNECTED_MESSAGE =
            "No active Google Cast session is connected. Call Chromecast.show() and connect to a device first."
    }

    private var activeReceiverApplicationId: String? = null
    private var castContext: CastContext? = null
    private var sessionManagerListener: SessionManagerListener<CastSession>? = null
    private var mediaRouteButton: MediaRouteButton? = null

    override fun load() {
        super.load()

        activity?.runOnUiThread {
            runCatching {
                resolveConfiguredReceiverApplicationId()?.let { receiverApplicationId ->
                    val pluginContext = pluginContext() ?: return@let
                    ChromecastConfiguration.setReceiverApplicationId(pluginContext, receiverApplicationId)
                    initializeCastContextIfNeeded(receiverApplicationId)
                }
            }
        }
    }

    @PluginMethod
    fun initialize(call: PluginCall) {
        // An empty/omitted ID falls back to Google's default media receiver
        // (CC1AD845): the standard Cast logic. Only a non-empty invalid value
        // is rejected.
        val receiverApplicationId = try {
            call.getString("receiverApplicationId")
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?.let { ChromecastConfiguration.requireReceiverApplicationId(it) }
                ?: ChromecastConfiguration.DEFAULT_RECEIVER_APPLICATION_ID
        } catch (exception: IllegalArgumentException) {
            call.reject(exception.message, "INVALID_RECEIVER_APPLICATION_ID")
            return
        }

        val activity = activity
        if (activity == null) {
            call.reject(CAST_NOT_AVAILABLE_MESSAGE, "CAST_NOT_AVAILABLE")
            return
        }

        activity.runOnUiThread {
            try {
                initializeCastContextIfNeeded(receiverApplicationId)
                call.resolve()
            } catch (exception: IllegalArgumentException) {
                call.reject(exception.message, "INVALID_RECEIVER_APPLICATION_ID")
            } catch (exception: IllegalStateException) {
                call.reject(exception.message, "CAST_CONNECTION_FAILED")
            } catch (exception: Exception) {
                call.reject("Failed to initialize Google Cast.", "CAST_CONNECTION_FAILED", exception)
            }
        }
    }

    @PluginMethod
    fun show(call: PluginCall) {
        val activity = activity
        if (activity == null) {
            call.reject(CAST_NOT_AVAILABLE_MESSAGE, "CAST_NOT_AVAILABLE")
            return
        }

        activity.runOnUiThread {
            try {
                val receiverApplicationId = resolveReceiverApplicationIdForUse()
                initializeCastContextIfNeeded(receiverApplicationId)
                showNativeDevicePicker(call)
            } catch (exception: IllegalArgumentException) {
                call.reject(exception.message, "INVALID_RECEIVER_APPLICATION_ID")
            } catch (exception: IllegalStateException) {
                call.reject(exception.message, "CAST_CONNECTION_FAILED")
            } catch (exception: Exception) {
                call.reject("Failed to open the Google Cast device picker.", "CAST_NOT_AVAILABLE", exception)
            }
        }
    }

    @PluginMethod
    fun loadMedia(call: PluginCall) {
        val mediaUrl = call.getString("url")
            ?.trim()
            ?.takeIf { it.isNotEmpty() && isSupportedMediaUrl(it) }

        if (mediaUrl == null) {
            call.reject(INVALID_MEDIA_URL_MESSAGE, "INVALID_MEDIA_URL")
            return
        }

        val activity = activity
        if (activity == null) {
            call.reject(CAST_NOT_AVAILABLE_MESSAGE, "CAST_NOT_AVAILABLE")
            return
        }

        activity.runOnUiThread {
            try {
                val receiverApplicationId = resolveReceiverApplicationIdForUse()
                val resolvedCastContext = initializeCastContextIfNeeded(receiverApplicationId)
                val currentCastSession = resolvedCastContext.sessionManager.currentCastSession
                    ?: throw CastSessionNotConnectedException(CAST_SESSION_NOT_CONNECTED_MESSAGE)
                val remoteMediaClient = currentCastSession.remoteMediaClient
                    ?: throw CastSessionNotConnectedException(CAST_SESSION_NOT_CONNECTED_MESSAGE)

                val mediaInfo = MediaInfo.Builder(mediaUrl)
                    .setStreamType(MediaInfo.STREAM_TYPE_BUFFERED)
                    .build()
                val loadRequestData = MediaLoadRequestData.Builder()
                    .setMediaInfo(mediaInfo)
                    .build()
                val currentBridge = bridge
                if (currentBridge == null) {
                    call.reject(CAST_NOT_AVAILABLE_MESSAGE, "CAST_NOT_AVAILABLE")
                    return@runOnUiThread
                }
                val loadRequest = remoteMediaClient.load(loadRequestData)
                val callbackId = call.callbackId
                currentBridge.saveCall(call)
                loadRequest.setResultCallback { result ->
                    val savedCall = currentBridge.getSavedCall(callbackId)
                    if (savedCall == null) {
                        currentBridge.releaseCall(callbackId)
                        return@setResultCallback
                    }

                    if (result.status.isSuccess) {
                        savedCall.resolve()
                    } else {
                        savedCall.reject("Failed to load media on the connected Google Cast device.", "MEDIA_LOAD_FAILED")
                    }

                    currentBridge.releaseCall(callbackId)
                }
            } catch (exception: IllegalArgumentException) {
                call.reject(exception.message, "INVALID_RECEIVER_APPLICATION_ID")
            } catch (exception: CastSessionNotConnectedException) {
                call.reject(exception.message, "CAST_SESSION_NOT_CONNECTED")
            } catch (exception: IllegalStateException) {
                call.reject(exception.message, "CAST_CONNECTION_FAILED")
            } catch (exception: Exception) {
                call.reject("Failed to load media on the connected Google Cast device.", "MEDIA_LOAD_FAILED", exception)
            }
        }
    }

    @PluginMethod
    fun isConnected(call: PluginCall) {
        val activity = activity
        if (activity == null) {
            call.reject(CAST_NOT_AVAILABLE_MESSAGE, "CAST_NOT_AVAILABLE")
            return
        }

        activity.runOnUiThread {
            try {
                resolveConfiguredReceiverApplicationId()?.let { receiverApplicationId ->
                    initializeCastContextIfNeeded(receiverApplicationId)
                }

                val result = JSObject().apply {
                    put("isConnected", castContext?.sessionManager?.currentCastSession != null)
                }
                call.resolve(result)
            } catch (exception: IllegalArgumentException) {
                call.reject(exception.message, "INVALID_RECEIVER_APPLICATION_ID")
            } catch (exception: IllegalStateException) {
                call.reject(exception.message, "CAST_CONNECTION_FAILED")
            } catch (exception: Exception) {
                call.reject("Failed to check the Google Cast connection status.", "CAST_CONNECTION_FAILED", exception)
            }
        }
    }

    override fun handleOnDestroy() {
        dismissDevicePickerOverlay()
        detachSessionManagerListener()
        super.handleOnDestroy()
    }

    /**
     * Presents a user-visible overlay containing the Cast-factory-backed
     * MediaRouteButton. Programmatic performClick() on a hidden route button
     * no longer opens the route chooser dialog, so the user taps the real
     * button (which reliably opens the native device list).
     */
    private fun showNativeDevicePicker(call: PluginCall) {
        val fragmentActivity = activity as? FragmentActivity
        if (fragmentActivity == null) {
            call.reject(CAST_NOT_AVAILABLE_MESSAGE, "CAST_NOT_AVAILABLE")
            return
        }

        val rootView = fragmentActivity.findViewById<ViewGroup>(android.R.id.content)
        if (rootView == null) {
            call.reject(CAST_NOT_AVAILABLE_MESSAGE, "CAST_NOT_AVAILABLE")
            return
        }

        dismissDevicePickerOverlay()

        val themedContext = ContextThemeWrapper(fragmentActivity, androidx.mediarouter.R.style.Theme_MediaRouter)
        val button = MediaRouteButton(themedContext).apply {
            val side = 220
            val density = resources.displayMetrics.density
            val sizePx = (side * density).toInt()
            val background = GradientDrawable().apply {
                setColor(Color.argb(190, 0, 0, 0))
                cornerRadius = 16 * density
            }
            setBackgroundDrawable(background)
            val params = FrameLayout.LayoutParams(sizePx, sizePx)
            params.gravity = android.view.Gravity.CENTER
            layoutParams = params
        }

        CastButtonFactory.setUpMediaRouteButton(fragmentActivity, button)
        rootView.addView(button)
        mediaRouteButton = button

        call.resolve()
    }

    @PluginMethod
    fun hide(call: PluginCall) {
        dismissDevicePickerOverlay()
        call.resolve()
    }

    private fun dismissDevicePickerOverlay() {
        val button = mediaRouteButton ?: return
        button.parent?.let { parent ->
            (parent as? ViewGroup)?.removeView(button)
        }
        mediaRouteButton = null
    }

    private fun initializeCastContextIfNeeded(receiverApplicationId: String): CastContext {
        val pluginContext = pluginContext() ?: throw IllegalStateException(CAST_NOT_AVAILABLE_MESSAGE)
        val normalizedReceiverApplicationId = ChromecastConfiguration.requireReceiverApplicationId(receiverApplicationId)

        activeReceiverApplicationId?.let {
            if (it != normalizedReceiverApplicationId) {
                throw IllegalStateException(INITIALIZED_WITH_DIFFERENT_RECEIVER_MESSAGE)
            }
        }

        ChromecastConfiguration.setReceiverApplicationId(pluginContext, normalizedReceiverApplicationId)

        if (castContext == null) {
            castContext = CastContext.getSharedInstance(activity ?: pluginContext)
            activeReceiverApplicationId = normalizedReceiverApplicationId
        }

        attachSessionManagerListener(castContext ?: throw IllegalStateException(CAST_NOT_AVAILABLE_MESSAGE))
        return castContext ?: throw IllegalStateException(CAST_NOT_AVAILABLE_MESSAGE)
    }

    /**
     * Read-only resolution. Order: stored ID > valid config ID > Google's
     * default media receiver (CC1AD845). Never writes: persistence happens
     * only in load() (config startup) and initialize() (explicit JS call), so
     * a failing show()/loadMedia() cannot pollute the stored state.
     *
     * Persistence note vs iOS: the two platforms keep separate stores
     * (SharedPreferences vs UserDefaults). initialize({}) on Android persists
     * CC1AD845, while iOS's initialize(nil) clears the store and resolves the
     * default at read time — both converge to CC1AD845, the states just look
     * different when inspected from native side.
     */
    private fun resolveReceiverApplicationIdForUse(): String {
        val pluginContext = pluginContext() ?: throw IllegalStateException(CAST_NOT_AVAILABLE_MESSAGE)

        ChromecastConfiguration.getReceiverApplicationId(pluginContext)?.let { return it }

        return resolveConfiguredReceiverApplicationId()
            ?: ChromecastConfiguration.DEFAULT_RECEIVER_APPLICATION_ID
    }

    private fun resolveConfiguredReceiverApplicationId(): String? {
        val rawReceiverApplicationId = bridge?.config
            ?.getPluginConfiguration("Chromecast")
            ?.getString("receiverApplicationId")
            ?.takeIf { it.isNotBlank() }
            ?: return null

        return ChromecastConfiguration.requireReceiverApplicationId(rawReceiverApplicationId)
    }

    private fun attachSessionManagerListener(castContext: CastContext) {
        if (sessionManagerListener != null) {
            return
        }

        val listener = object : SessionManagerListener<CastSession> {
            override fun onSessionStarting(session: CastSession) {
                notifySessionStateChanged("connecting")
            }

            override fun onSessionStarted(session: CastSession, sessionId: String) {
                notifySessionStateChanged("connected")
            }

            override fun onSessionStartFailed(session: CastSession, error: Int) {
                notifySessionStateChanged("disconnected")
            }

            override fun onSessionResuming(session: CastSession, sessionId: String) {
                notifySessionStateChanged("connecting")
            }

            override fun onSessionResumed(session: CastSession, wasSuspended: Boolean) {
                notifySessionStateChanged("connected")
            }

            override fun onSessionResumeFailed(session: CastSession, error: Int) {
                notifySessionStateChanged("disconnected")
            }

            override fun onSessionSuspended(session: CastSession, reason: Int) {
                notifySessionStateChanged("disconnected")
            }

            override fun onSessionEnding(session: CastSession) = Unit

            override fun onSessionEnded(session: CastSession, error: Int) {
                notifySessionStateChanged("disconnected")
            }
        }
        sessionManagerListener = listener

        castContext.sessionManager.addSessionManagerListener(
            listener,
            CastSession::class.java,
        )
    }

    private fun detachSessionManagerListener() {
        val existingCastContext = castContext ?: return
        val listener = sessionManagerListener ?: return

        existingCastContext.sessionManager.removeSessionManagerListener(listener, CastSession::class.java)
        sessionManagerListener = null
    }

    private fun notifySessionStateChanged(state: String) {
        val payload = JSObject().apply {
            put("state", state)
        }
        notifyListeners(EVENT_SESSION_STATE_CHANGED, payload)
    }

    private fun pluginContext(): Context? = context ?: activity?.applicationContext

    private fun isSupportedMediaUrl(value: String): Boolean {
        return runCatching {
            val parsedUri = Uri.parse(value)
            val scheme = parsedUri.scheme?.lowercase()
            val hasHost = !parsedUri.host.isNullOrBlank()
            parsedUri.isAbsolute && hasHost && (scheme == "http" || scheme == "https")
        }.getOrDefault(false)
    }
}
