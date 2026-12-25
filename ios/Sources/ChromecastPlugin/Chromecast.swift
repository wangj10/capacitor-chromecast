//
//  Chromecast.swift
//
//  Receiver semantics (standard Google Cast logic, fork.14):
//  - A non-empty receiverApplicationId (config or JS) initializes discovery
//    filtered to that app ID and persists it for later launches.
//  - An empty/omitted ID falls back to Google's default media receiver
//    application ID (CC1AD845): the standard Cast receiver that plays plain
//    HLS/MP4 without a custom receiver app. The JS layer relies on this —
//    CastButtonController calls initialize({}) with no ID.
//  - initialize(nil) also clears any stale stored app ID so later
//    show()/loadMedia()/isConnected() resolve to the default receiver too,
//    not to a leftover from an earlier ID-based initialization.
//  - GCKCastContext is a one-shot singleton: switching receiver IDs inside
//    one process lifetime is a conflict (CAST_CONNECTION_FAILED), not a
//    silent swap.
//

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
            return "Google Cast has not been initialized. Call Chromecast.initialize({ receiverApplicationId }) with an 8-character hexadecimal receiver application ID, or call it without an ID to use Google's default media receiver (CC1AD845)."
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
        /// Google's default media receiver: plays plain HLS/MP4 without a custom receiver app.
        static let defaultReceiverApplicationId = "CC1AD845"
        static let overlayContainerTag = 9133701
        static let overlaySize: CGFloat = 220
        static let hostViewPollTimeout: TimeInterval = 1.5
        static let hostViewPollInterval: TimeInterval = 0.1
    }

    private static let receiverIdRegex: NSRegularExpression = {
        // Guaranteed valid compile-time 8-hex pattern for Google Cast Receiver App IDs.
        try! NSRegularExpression(pattern: "^[A-F0-9]{8}$")
    }()

    private let userDefaults: UserDefaults

    /// Receiver app ID of the (one-shot) shared cast context; nil before first initialization.
    private var activeReceiverApplicationId: String?
    private var sessionListenerAttached = false
    private var mediaLoadRequestDelegates: [Int: MediaLoadRequestDelegate] = [:]
    private weak var activeOverlayBackdrop: UIView?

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

    // MARK: Plugin entry points

    /// Called from plugin load(): persists a valid configured receiver ID
    /// (the only startup write — it pins app-ID mode for this installation)
    /// or starts discovery with the default receiver so cast is live before
    /// the first show(). An invalid config ID logs here (initialize() is where
    /// it surfaces as INVALID_RECEIVER_APPLICATION_ID for the JS side).
    func prepare(configuredReceiverApplicationId: String?) throws {
        let trimmed = configuredReceiverApplicationId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            if let normalized = try? Self.validateReceiverApplicationId(trimmed) {
                storeReceiverApplicationId(normalized)
            } else {
                print("[ChromecastPlugin] invalid receiverApplicationId in capacitor.config (\"\(trimmed)\"): not persisted, falling back to the default receiver chain")
            }
        }

        try ensureCastContextInitialized(receiverApplicationId: resolveReceiverApplicationIdForUse(configuredReceiverApplicationId: configuredReceiverApplicationId))
    }

    /// Explicit JS call. Empty/omitted ID falls back to Google's default media
    /// receiver (CC1AD845) and clears any stale stored app ID (the JS layer
    /// relies on this: CastButtonController calls initialize({})).
    func initialize(receiverApplicationId: String?) throws {
        let trimmed = receiverApplicationId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            let normalized = try Self.validateReceiverApplicationId(trimmed)
            storeReceiverApplicationId(normalized)
            try ensureCastContextInitialized(receiverApplicationId: normalized)
            return
        }

        // No ID: explicit default-receiver mode. Drop any stale app ID so later
        // show()/loadMedia()/isConnected() resolve to the default receiver too.
        userDefaults.removeObject(forKey: Constants.receiverApplicationIdKey)
        try ensureCastContextInitialized(receiverApplicationId: Constants.defaultReceiverApplicationId)
    }

    func show(configuredReceiverApplicationId: String?) throws {
        try ensureCastContextInitialized(receiverApplicationId: resolveReceiverApplicationIdForUse(configuredReceiverApplicationId: configuredReceiverApplicationId))

        // Cold-start tolerance: the scene / key window may still be coming up
        // (foregroundActive transition) when JS fires show() right after app
        // launch. Poll briefly on the main thread instead of failing dead.
        guard let hostView = waitForActiveHostView(timeout: Constants.hostViewPollTimeout) else {
            print("[ChromecastPlugin] activeHostView FAILED: no host view became available within \(Constants.hostViewPollTimeout)s")
            throw ChromecastPluginError.castNotAvailable
        }

        // Reuse the polled host view: querying activeHostView() a second time
        // here could silently fail (key window flapping between the guard and
        // the overlay presentation) after show() already resolved to JS.
        if Thread.isMainThread {
            presentCastOverlay(in: hostView)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.presentCastOverlay(in: hostView)
            }
        }
    }

    func hide() {
        runOnMain { [weak self] in
            self?.dismissCastButtonOverlay()
        }
    }

    func loadMedia(
        url: String,
        configuredReceiverApplicationId: String?,
        completion: @escaping (ChromecastPluginError?) -> Void
    ) throws {
        // The request-delegate map below is main-thread-confined (see the
        // cleanup hop): the wrapper dispatches every entry point to main, so
        // pin that contract instead of relying on the convention silently.
        dispatchPrecondition(condition: .onQueue(.main))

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

        try ensureCastContextInitialized(receiverApplicationId: resolveReceiverApplicationIdForUse(configuredReceiverApplicationId: configuredReceiverApplicationId))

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
            // the delegate map is main-thread-confined, so hop over.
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
        try ensureCastContextInitialized(receiverApplicationId: resolveReceiverApplicationIdForUse(configuredReceiverApplicationId: configuredReceiverApplicationId))

        guard GCKCastContext.isSharedInstanceInitialized() else {
            return false
        }
        return GCKCastContext.sharedInstance().sessionManager.currentCastSession != nil
    }

    // MARK: Receiver ID validation

    static func validateReceiverApplicationId(_ value: String?) throws -> String {
        let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        let range = NSRange(location: 0, length: normalized.utf16.count)
        guard !normalized.isEmpty, receiverIdRegex.firstMatch(in: normalized, options: [], range: range) != nil else {
            throw ChromecastPluginError.invalidReceiverApplicationId
        }
        return normalized
    }

    // MARK: Receiver ID resolution

    /// Read-only resolution. Order: valid config ID > active ID (already
    /// initialized context) > stored ID (persisted from an earlier app-ID
    /// initialization) > Google's default media receiver (CC1AD845).
    /// Never writes and never fails: persistence happens only in prepare()
    /// (config startup) and initialize() (explicit JS call), so a failing
    /// show()/loadMedia() cannot pollute the stored state; an invalid config
    /// ID is logged by prepare() and initialize() reports it as an error.
    private func resolveReceiverApplicationIdForUse(configuredReceiverApplicationId: String?) -> String {
        let trimmed = configuredReceiverApplicationId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty, let normalized = try? Self.validateReceiverApplicationId(trimmed) {
            return normalized
        }

        if let activeReceiverApplicationId {
            return activeReceiverApplicationId
        }

        if let stored = userDefaults.string(forKey: Constants.receiverApplicationIdKey),
           let normalized = try? Self.validateReceiverApplicationId(stored) {
            return normalized
        }

        return Constants.defaultReceiverApplicationId
    }

    // MARK: Cast context lifecycle

    private func ensureCastContextInitialized(receiverApplicationId: String) throws {
        if GCKCastContext.isSharedInstanceInitialized() {
            if let activeReceiverApplicationId, activeReceiverApplicationId != receiverApplicationId {
                print("[ChromecastPlugin] receiver ID conflict: active=\(activeReceiverApplicationId), requested=\(receiverApplicationId)")
                throw ChromecastPluginError.castConnectionFailed
            }
            if activeReceiverApplicationId == nil {
                // Context was initialized outside this wrapper (e.g. from an
                // earlier code path): adopt the requested ID only if consistent.
                activeReceiverApplicationId = receiverApplicationId
            }
            attachSessionListenerIfNeeded()
            return
        }

        print("[ChromecastPlugin] initializing GCKCastContext with receiver application ID \(receiverApplicationId)")
        let criteria = GCKDiscoveryCriteria(applicationID: receiverApplicationId)
        let options = GCKCastOptions(discoveryCriteria: criteria)
        options.physicalVolumeButtonsWillControlDeviceVolume = true
        GCKCastContext.setSharedInstanceWith(options)
        activeReceiverApplicationId = receiverApplicationId
        attachSessionListenerIfNeeded()
    }

    private func attachSessionListenerIfNeeded() {
        guard !sessionListenerAttached, GCKCastContext.isSharedInstanceInitialized() else {
            return
        }
        GCKCastContext.sharedInstance().sessionManager.add(self)
        sessionListenerAttached = true
    }

    // MARK: Overlay

    private func activeHostView() -> UIView? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windowScene = scenes.first { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        let hostWindow = windowScene?.windows.first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        if hostWindow == nil {
            let states = scenes.map { String($0.activationState.rawValue) }.joined(separator: ",")
            print("[ChromecastPlugin] activeHostView FAILED: scenes=\(scenes.count), states=[\(states)]")
        }
        return hostWindow?.rootViewController?.view
    }

    private func waitForActiveHostView(timeout: TimeInterval) -> UIView? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let hostView = activeHostView() {
                return hostView
            }
            RunLoop.main.run(until: Date().addingTimeInterval(Constants.hostViewPollInterval))
        }
        return activeHostView()
    }

    private func presentCastOverlay(in hostView: UIView) {
        dismissCastButtonOverlay()

        let backdrop = UIControl(frame: hostView.bounds)
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.tag = Constants.overlayContainerTag
        backdrop.addTarget(self, action: #selector(handleBackdropTapped), for: .touchUpInside)

        let card = UIView(frame: CGRect(
            x: backdrop.bounds.midX - Constants.overlaySize / 2,
            y: backdrop.bounds.midY - Constants.overlaySize / 2,
            width: Constants.overlaySize,
            height: Constants.overlaySize
        ))
        card.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        card.layer.cornerRadius = 16
        card.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]

        let castButton = GCKUICastButton(frame: card.bounds)
        castButton.tintColor = .white
        castButton.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        card.addSubview(castButton)

        backdrop.addSubview(card)
        hostView.addSubview(backdrop)
        activeOverlayBackdrop = backdrop
    }

    @objc private func handleBackdropTapped() {
        dismissCastButtonOverlay()
    }

    private func dismissCastButtonOverlay() {
        activeOverlayBackdrop?.removeFromSuperview()
        activeOverlayBackdrop = nil
    }

    // MARK: Persistence

    private func storeReceiverApplicationId(_ receiverApplicationId: String) {
        userDefaults.set(receiverApplicationId, forKey: Constants.receiverApplicationIdKey)
    }

    // MARK: Session state emission

    private func emitSessionState(_ state: String) {
        runOnMain { [weak self] in
            self?.sessionStateChangedHandler?(state)
        }
    }

    private func runOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    // MARK: GCKSessionManagerListener

    func sessionManager(_ sessionManager: GCKSessionManager, willStart session: GCKSession) {
        emitSessionState("connecting")
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKSession) {
        emitSessionState("connected")
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didResumeSession session: GCKSession) {
        emitSessionState("connected")
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKSession, withError error: Error?) {
        emitSessionState("disconnected")
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didFailToStartSessionWithError error: Error) {
        emitSessionState("disconnected")
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didFailToResumeSession session: GCKSession, withError error: Error?) {
        emitSessionState("disconnected")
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
