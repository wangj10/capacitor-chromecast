import Foundation
import GoogleCast
import UIKit

enum ChromecastPluginError: String, Error {
    case notInitialized = "NOT_INITIALIZED"
    case invalidReceiverApplicationId = "INVALID_RECEIVER_APPLICATION_ID"
    case invalidMediaUrl = "INVALID_MEDIA_URL"
    case castNotAvailable = "CAST_NOT_AVAILABLE"
    case castConnectionFailed = "CAST_CONNECTION_FAILED"
    case castSessionNotConnected = "CAST_SESSION_NOT_CONNECTED"
    case mediaLoadFailed = "MEDIA_LOAD_FAILED"
    case unsupportedPlatform = "UNSUPPORTED_PLATFORM"

    var code: String {
        rawValue
    }

    var message: String {
        switch self {
        case .notInitialized:
            return "Google Cast has not been initialized. Call Chromecast.initialize(...) or configure plugins.Chromecast.receiverApplicationId in capacitor.config.*."
        case .invalidReceiverApplicationId:
            return "Receiver application ID must be an 8-character hexadecimal Google Cast receiver application ID."
        case .invalidMediaUrl:
            return "Media URL must be a valid absolute HTTP(S) URL."
        case .castNotAvailable:
            return "The native Google Cast device picker is not currently available."
        case .castConnectionFailed:
            return "Google Cast is already initialized with a different receiver application ID. Restart the app before changing it."
        case .castSessionNotConnected:
            return "No active Google Cast session is connected. Call Chromecast.show() and connect to a device first."
        case .mediaLoadFailed:
            return "Failed to load media on the connected Google Cast device."
        case .unsupportedPlatform:
            return "Chromecast is not supported on the web platform."
        }
    }
}

final class Chromecast: NSObject, GCKSessionManagerListener {
    private enum Constants {
        static let defaultsSuiteName = "capacitor.chromecast"
        static let receiverApplicationIdKey = "receiverApplicationId"
        static let temporaryCastButtonTag = 9133701
    }

    private let userDefaults: UserDefaults
    private var activeReceiverApplicationId: String?
    private var sessionListenerAttached = false
    private var mediaLoadRequestDelegates: [Int: MediaLoadRequestDelegate] = [:]
    private weak var activeCastButtonOverlay: UIView?

    /** Test opt-in: discover by media namespace instead of receiver app ID (see initializeCastContextIfNeeded). */
    var discoveryByNamespaces = false

    var sessionStateChangedHandler: ((String) -> Void)?

    override init() {
        userDefaults = UserDefaults(suiteName: Constants.defaultsSuiteName) ?? .standard
        super.init()
    }

    deinit {
        if sessionListenerAttached, GCKCastContext.isSharedInstanceInitialized() {
            GCKCastContext.sharedInstance().sessionManager.remove(self)
        }
    }

    func prepare(configuredReceiverApplicationId: String?) throws {
        if let configuredReceiverApplicationId, !configuredReceiverApplicationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalizedReceiverApplicationId = try Self.validateReceiverApplicationId(configuredReceiverApplicationId)
            storeReceiverApplicationId(normalizedReceiverApplicationId)
        }

        if let receiverApplicationId = try resolveReceiverApplicationId(configuredReceiverApplicationId: configuredReceiverApplicationId) {
            try initializeCastContextIfNeeded(receiverApplicationId: receiverApplicationId)
        } else if discoveryByNamespaces {
            // Generic mode: initialize the context without a receiver ID so
            // discovery (and show/isConnected) never dead-ends here.
            try initializeCastContext(receiverApplicationId: nil)
        } else {
            // Intentional no-op fallback: neither a configured receiver ID nor
            // namespace discovery. Log it so a silent skip is visible when
            // auditing capacitor.config wiring at app start.
            print("[ChromecastPlugin] prepare skipped: no receiverApplicationId configured and discoveryByNamespaces=false; waiting for an explicit initialize(...)")
        }
    }

    func initialize(receiverApplicationId: String?) throws {
        // Empty/omitted ID opts into generic discovery: nothing to validate or
        // store, the cast context initializes from the config discovery mode.
        guard let receiverApplicationId, !receiverApplicationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // Clear any previously stored receiver ID so show/isConnected/
            // loadMedia do not get hijacked into the app-ID branch by stale
            // UserDefaults from an earlier ID-based initialization.
            userDefaults.removeObject(forKey: Constants.receiverApplicationIdKey)
            activeReceiverApplicationId = nil
            try initializeCastContext(receiverApplicationId: nil)
            attachSessionListenerIfNeeded()
            return
        }

        let normalizedReceiverApplicationId = try Self.validateReceiverApplicationId(receiverApplicationId)
        try initializeCastContextIfNeeded(receiverApplicationId: normalizedReceiverApplicationId)
    }

    func show(configuredReceiverApplicationId: String?) throws {
        // Generic mode: no stored/config ID. The cast context can already run
        // from namespace discovery; never block the picker on a missing ID.
        if let receiverApplicationId = try resolveReceiverApplicationId(configuredReceiverApplicationId: configuredReceiverApplicationId) {
            try initializeCastContextIfNeeded(receiverApplicationId: receiverApplicationId)
        } else if discoveryByNamespaces {
            try initializeCastContext(receiverApplicationId: nil)
        } else {
            throw ChromecastPluginError.notInitialized
        }

        // Cold-start tolerance: the scene / key window may still be coming up
        // (foregroundActive transition) when JS fires show() right after app
        // launch. Poll briefly on the main thread instead of failing dead.
        guard let hostView = waitForActiveHostView(timeout: 1.5) else {
            print("[ChromecastPlugin] activeHostView FAILED: no host view became available within 1.5s (cold start race)")
            throw ChromecastPluginError.castNotAvailable
        }

        // Present the cast button as a visible, centered overlay. Triggering
        // a hidden GCKUICastButton via sendActions no longer opens the device
        // chooser on recent iOS versions, so the user taps the real button.
        dismissCastButtonOverlay()

        let side: CGFloat = 220
        let overlay = UIView(frame: CGRect(
            x: hostView.bounds.midX - side / 2,
            y: hostView.bounds.midY - side / 2,
            width: side,
            height: side
        ))
        overlay.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        overlay.layer.cornerRadius = 16
        overlay.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
        overlay.tag = Constants.temporaryCastButtonTag

        let castButton = GCKUICastButton()
        castButton.frame = overlay.bounds
        castButton.tintColor = .white
        castButton.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.addSubview(castButton)

        hostView.addSubview(overlay)
        activeCastButtonOverlay = overlay
    }

    func hide() {
        if Thread.isMainThread {
            dismissCastButtonOverlay()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.dismissCastButtonOverlay()
            }
        }
    }

    func loadMedia(
        url: String,
        configuredReceiverApplicationId: String?,
        completion: @escaping (ChromecastPluginError?) -> Void
    ) throws {
        let trimmedUrl = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let mediaUrl = URL(string: trimmedUrl),
            let scheme = mediaUrl.scheme?.lowercased(),
            let host = mediaUrl.host,
            !host.isEmpty,
            (scheme == "http" || scheme == "https")
        else {
            throw ChromecastPluginError.invalidMediaUrl
        }

        // Receiver ID is only required for launching the receiver app in
        // app-ID mode. In generic (namespace) mode the session is already live
        // on the connected device; blocking media loading on a missing ID
        // would make the whole flow dead-end after a successful connection.
        if let receiverApplicationId = try resolveReceiverApplicationId(configuredReceiverApplicationId: configuredReceiverApplicationId) {
            try initializeCastContextIfNeeded(receiverApplicationId: receiverApplicationId)
        } else if discoveryByNamespaces || GCKCastContext.isSharedInstanceInitialized() {
            // Generic mode (or any existing context): ensure discovery runs,
            // then continue with the session below.
            try initializeCastContext(receiverApplicationId: nil)
        } else {
            throw ChromecastPluginError.notInitialized
        }

        guard
            GCKCastContext.isSharedInstanceInitialized(),
            let currentCastSession = GCKCastContext.sharedInstance().sessionManager.currentCastSession,
            let remoteMediaClient = currentCastSession.remoteMediaClient
        else {
            throw ChromecastPluginError.castSessionNotConnected
        }

        let mediaInformationBuilder = GCKMediaInformationBuilder(contentURL: mediaUrl)
        mediaInformationBuilder.streamType = .buffered

        let requestDataBuilder = GCKMediaLoadRequestDataBuilder()
        requestDataBuilder.mediaInformation = mediaInformationBuilder.build()
        let request = remoteMediaClient.loadMedia(with: requestDataBuilder.build())
        let requestIdentifier = Int(request.requestID)

        guard requestIdentifier != Int(kGCKInvalidRequestID) else {
            throw ChromecastPluginError.mediaLoadFailed
        }

        let delegate = MediaLoadRequestDelegate { [weak self] error in
            // GCKRequest delegate callbacks have no documented thread guarantee;
            // the delegate map is main-thread-confined elsewhere, so hop over.
            let finish = {
                self?.mediaLoadRequestDelegates.removeValue(forKey: requestIdentifier)
                completion(error)
            }
            if Thread.isMainThread {
                finish()
            } else {
                DispatchQueue.main.async(execute: finish)
            }
        }
        mediaLoadRequestDelegates[requestIdentifier] = delegate
        request.delegate = delegate
    }

    func isConnected(configuredReceiverApplicationId: String?) throws -> Bool {
        if let receiverApplicationId = try resolveReceiverApplicationId(configuredReceiverApplicationId: configuredReceiverApplicationId) {
            try initializeCastContextIfNeeded(receiverApplicationId: receiverApplicationId)
        }

        guard GCKCastContext.isSharedInstanceInitialized() else {
            return false
        }

        return GCKCastContext.sharedInstance().sessionManager.currentCastSession != nil
    }

    static func validateReceiverApplicationId(_ value: String?) throws -> String {
        let normalizedValue = value?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        let fullRange = NSRange(location: 0, length: normalizedValue.utf16.count)
        let regex = try! NSRegularExpression(pattern: "^[A-F0-9]{8}$")

        guard !normalizedValue.isEmpty, regex.firstMatch(in: normalizedValue, options: [], range: fullRange) != nil else {
            throw ChromecastPluginError.invalidReceiverApplicationId
        }

        return normalizedValue
    }

    private func resolveReceiverApplicationId(configuredReceiverApplicationId: String?) throws -> String? {
        if let configuredReceiverApplicationId, !configuredReceiverApplicationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalizedReceiverApplicationId = try Self.validateReceiverApplicationId(configuredReceiverApplicationId)
            storeReceiverApplicationId(normalizedReceiverApplicationId)
            return normalizedReceiverApplicationId
        }

        guard let storedReceiverApplicationId = userDefaults.string(forKey: Constants.receiverApplicationIdKey) else {
            return nil
        }

        return try Self.validateReceiverApplicationId(storedReceiverApplicationId)
    }

    private func initializeCastContextIfNeeded(receiverApplicationId: String) throws {
        let normalizedReceiverApplicationId = try Self.validateReceiverApplicationId(receiverApplicationId)

        // Context is set once per process. Switching between the generic
        // (namespace) mode and a fixed app ID inside one lifetime cannot swap
        // the discovery strategy: GCKCastContext is a one-shot singleton. A
        // generic-mode context (activeReceiverApplicationId == nil) that is
        // later asked to use a specific ID is a mode conflict, not a device
        // swap — surface it with a distinct log instead of a misleading
        // CAST_CONNECTION_FAILED for both cases.
        if let activeReceiverApplicationId {
            if activeReceiverApplicationId != normalizedReceiverApplicationId {
                print("[ChromecastPlugin] receiver ID conflict: initialized with \(activeReceiverApplicationId), requested \(normalizedReceiverApplicationId)")
                throw ChromecastPluginError.castConnectionFailed
            }
        } else if GCKCastContext.isSharedInstanceInitialized() {
            print("[ChromecastPlugin] discovery mode conflict: context already runs in generic (namespace) mode; a fixed app ID requires an app restart")
            throw ChromecastPluginError.castConnectionFailed
        }

        storeReceiverApplicationId(normalizedReceiverApplicationId)

        try initializeCastContext(receiverApplicationId: normalizedReceiverApplicationId)

        activeReceiverApplicationId = normalizedReceiverApplicationId
        attachSessionListenerIfNeeded()
    }

    /// Creates the shared cast context. A nil receiver ID means generic mode:
    /// discovery uses the config's discoveryByNamespaces switch (no app-ID filter).
    private func initializeCastContext(receiverApplicationId: String?) throws {
        if !GCKCastContext.isSharedInstanceInitialized() {
            let discoveryCriteria: GCKDiscoveryCriteria
            if discoveryByNamespaces || receiverApplicationId == nil {
                // Generic mode: match devices by the standard media namespace
                // instead of the receiver app ID. Discovers devices that broadcast
                // the plain _googlecast._tcp service (e.g. AirServer on a Mac)
                // which the app-ID-prefixed query misses on iOS.
                discoveryCriteria = GCKDiscoveryCriteria(namespaces: ["urn:x-cast:com.google.cast.media"])
                print("[ChromecastPlugin] discovery mode: namespaces (urn:x-cast:com.google.cast.media) — app-ID filter OFF")
            } else {
                discoveryCriteria = GCKDiscoveryCriteria(applicationID: receiverApplicationId!)
                print("[ChromecastPlugin] discovery mode: applicationID (\(receiverApplicationId!))")
            }
            let options = GCKCastOptions(discoveryCriteria: discoveryCriteria)
            options.physicalVolumeButtonsWillControlDeviceVolume = true
            GCKCastContext.setSharedInstanceWith(options)
        }
    }

    private func attachSessionListenerIfNeeded() {
        guard !sessionListenerAttached, GCKCastContext.isSharedInstanceInitialized() else {
            return
        }

        GCKCastContext.sharedInstance().sessionManager.add(self)
        sessionListenerAttached = true
    }

    private func activeHostView() -> UIView? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windowScene = scenes.first { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

        let hostWindow = windowScene?.windows.first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first(where: \.isKeyWindow)

        if hostWindow == nil {
            let sceneStates = scenes.map { "\($0.activationState.rawValue)" }.joined(separator: ",")
            print("[ChromecastPlugin] activeHostView FAILED: no key window found — scene count=\(scenes.count), states=[\(sceneStates)] (0=unattached 1=foregroundActive 2=foregroundInactive 3=background), windows per scene=\(scenes.map { String($0.windows.count) }.joined(separator: ","))")
        }

        return hostWindow?.rootViewController?.view
    }

    /// Polls the main run loop briefly for a usable host view. A synchronous
    /// lookup can fail during the cold-start window (scene not yet foreground
    /// active / key window not set); polling covers that race without making
    /// the JS side retry.
    private func waitForActiveHostView(timeout: TimeInterval) -> UIView? {
        if Thread.isMainThread {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if let hostView = activeHostView() {
                    return hostView
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            return activeHostView()
        } else {
            return DispatchQueue.main.sync {
                self.waitForActiveHostView(timeout: timeout)
            }
        }
    }

    private func dismissCastButtonOverlay() {
        activeCastButtonOverlay?.removeFromSuperview()
        activeCastButtonOverlay = nil
    }

    private func storeReceiverApplicationId(_ receiverApplicationId: String) {
        userDefaults.set(receiverApplicationId, forKey: Constants.receiverApplicationIdKey)
    }

    func sessionManager(_ sessionManager: GCKSessionManager, willStart session: GCKSession) {
        sessionStateChangedHandler?("connecting")
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKSession) {
        sessionStateChangedHandler?("connected")
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didResumeSession session: GCKSession) {
        sessionStateChangedHandler?("connected")
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKSession, withError error: Error?) {
        sessionStateChangedHandler?("disconnected")
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didFailToStartSessionWithError error: Error) {
        sessionStateChangedHandler?("disconnected")
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didFailToResumeSession session: GCKSession, withError error: Error?) {
        sessionStateChangedHandler?("disconnected")
    }
}

private final class MediaLoadRequestDelegate: NSObject, GCKRequestDelegate {
    private let completion: (ChromecastPluginError?) -> Void

    init(completion: @escaping (ChromecastPluginError?) -> Void) {
        self.completion = completion
    }

    func requestDidComplete(_ request: GCKRequest) {
        completion(nil)
    }

    func request(_ request: GCKRequest, didFailWithError error: GCKError) {
        completion(.mediaLoadFailed)
    }
}
