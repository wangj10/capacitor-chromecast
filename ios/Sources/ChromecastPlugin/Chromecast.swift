//
//  Chromecast.swift
//
//  Receiver semantics (fork.12 contract, preserved):
//  - A non-empty receiverApplicationId (config or JS) initializes discovery
//    filtered to that app ID and persists it for later launches.
//  - An empty/omitted ID is an EXPLICIT opt-in to generic (namespace) discovery:
//    devices are matched by the standard media namespace
//    (urn:x-cast:com.google.cast.media) instead of an app ID. This finds plain
//    _googlecast._tcp broadcasters (AirServer on Mac, various Android TV boxes)
//    that the app-ID-prefixed query misses on iOS. The JS layer relies on this:
//    CastButtonController calls initialize({}) with no ID.
//  - initialize(nil) also clears any stale stored app ID so later
//    show()/loadMedia()/isConnected() are not hijacked into the app-ID branch
//    by leftovers from an earlier ID-based initialization.
//  - GCKCastContext is a one-shot singleton: a mode switch inside one process
//    lifetime is a conflict (CAST_CONNECTION_FAILED), not a silent swap.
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
            return "Google Cast has not been initialized. Call Chromecast.initialize({ receiverApplicationId }) with an 8-character hexadecimal receiver application ID, or call it without an ID to opt into generic namespace discovery."
        case .invalidReceiverApplicationId:
            return "Receiver application ID must be an 8-character hexadecimal Google Cast receiver application ID."
        case .invalidMediaUrl:
            return "Media URL must be a valid absolute HTTP(S) URL."
        case .castNotAvailable:
            return "The native Google Cast device picker is not currently available."
        case .castConnectionFailed:
            return "Google Cast is already initialized with a different receiver application ID or discovery mode. Restart the app before changing it."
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
        static let overlayContainerTag = 9133701
        static let overlaySize: CGFloat = 220
        static let hostViewPollTimeout: TimeInterval = 1.5
        static let hostViewPollInterval: TimeInterval = 0.1
        static let mediaNamespace = "urn:x-cast:com.google.cast.media"
    }

    /// Discovery strategy of the (one-shot) shared cast context.
    /// Equatable so a mode switch inside one process lifetime is detected as a conflict.
    private enum DiscoveryMode: Equatable {
        case applicationID(String)
        case namespaces

        var logDescription: String {
            switch self {
            case .applicationID(let appId):
                return "applicationID(\(appId))"
            case .namespaces:
                return "namespaces(\(Constants.mediaNamespace))"
            }
        }
    }

    private static let receiverIdRegex: NSRegularExpression = {
        // Guaranteed valid compile-time 8-hex pattern for Google Cast Receiver App IDs.
        try! NSRegularExpression(pattern: "^[A-F0-9]{8}$")
    }()

    private let userDefaults: UserDefaults

    /// Discovery mode of the shared cast context for this process; nil before first initialization.
    private var activeDiscoveryMode: DiscoveryMode?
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

    /// Called from plugin load(): restores the persisted receiver ID (app-ID mode)
    /// or starts generic discovery so cast is live before the first show().
    /// Invalid config values are logged here and surface as errors through initialize().
    func prepare(configuredReceiverApplicationId: String?) throws {
        if let mode = resolveConfiguredOrStoredDiscoveryMode(configuredReceiverApplicationId: configuredReceiverApplicationId, persistResolvedId: true) {
            try ensureCastContextInitialized(mode: mode)
        } else {
            // No stored/config ID: generic mode is the default, not an error.
            try ensureCastContextInitialized(mode: .namespaces)
        }
    }

    /// Explicit JS call. Empty/omitted ID opts into generic discovery and clears
    /// any stale stored app ID (fork.12 contract; the JS layer relies on it).
    func initialize(receiverApplicationId: String?) throws {
        let trimmed = receiverApplicationId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            let normalized = try Self.validateReceiverApplicationId(trimmed)
            storeReceiverApplicationId(normalized)
            try ensureCastContextInitialized(mode: .applicationID(normalized))
            return
        }

        // Explicit generic opt-in: drop any stale app ID so later
        // show()/loadMedia()/isConnected() resolve to generic mode too.
        userDefaults.removeObject(forKey: Constants.receiverApplicationIdKey)
        try ensureCastContextInitialized(mode: .namespaces)
    }

    func show(configuredReceiverApplicationId: String?) throws {
        if let mode = resolveConfiguredOrStoredDiscoveryMode(configuredReceiverApplicationId: configuredReceiverApplicationId, persistResolvedId: true) {
            try ensureCastContextInitialized(mode: mode)
        } else {
            // Generic mode: never block the picker on a missing ID or a config flag.
            try ensureCastContextInitialized(mode: .namespaces)
        }

        // Cold-start tolerance: the scene / key window may still be coming up
        // (foregroundActive transition) when JS fires show() right after app
        // launch. Poll briefly on the main thread instead of failing dead.
        guard waitForActiveHostView(timeout: Constants.hostViewPollTimeout) != nil else {
            print("[ChromecastPlugin] activeHostView FAILED: no host view became available within \(Constants.hostViewPollTimeout)s")
            throw ChromecastPluginError.castNotAvailable
        }

        let presentOverlay = { [weak self] in
            guard let self, let hostView = self.activeHostView() else { return }
            self.presentCastOverlay(in: hostView)
        }
        if Thread.isMainThread {
            presentOverlay()
        } else {
            DispatchQueue.main.async(execute: presentOverlay)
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

        // Receiver ID is only required for launching the receiver app in app-ID
        // mode. In generic mode the session is already live on the connected
        // device; blocking media loading on a missing ID would dead-end the
        // whole flow after a successful connection.
        if let mode = resolveConfiguredOrStoredDiscoveryMode(configuredReceiverApplicationId: configuredReceiverApplicationId, persistResolvedId: true) {
            try ensureCastContextInitialized(mode: mode)
        } else {
            try ensureCastContextInitialized(mode: .namespaces)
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
        // Generic mode: same contract as show()/loadMedia(); an unconnected
        // context is just an isConnected=false result, never notInitialized.
        if let mode = resolveConfiguredOrStoredDiscoveryMode(configuredReceiverApplicationId: configuredReceiverApplicationId, persistResolvedId: true) {
            try ensureCastContextInitialized(mode: mode)
        } else {
            try ensureCastContextInitialized(mode: .namespaces)
        }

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

    // MARK: Discovery mode resolution

    /// Resolution order: explicit config ID > active mode (already initialized context)
    /// > stored ID (persisted app-ID initialization from an earlier session).
    /// Returns nil for generic (namespace) discovery. persistResolvedId=true
    /// writes a resolved app ID so later sessions restore app-ID mode; that
    /// write only happens on the plugin's public entry points, never from
    /// internal reads.
    private func resolveConfiguredOrStoredDiscoveryMode(
        configuredReceiverApplicationId: String?,
        persistResolvedId: Bool
    ) -> DiscoveryMode? {
        let trimmed = configuredReceiverApplicationId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            guard let normalized = try? Self.validateReceiverApplicationId(trimmed) else {
                // Invalid config ID: generic mode is the safe fallback, the
                // invalid value surfaces via initialize()'s validation instead.
                return nil
            }
            if persistResolvedId {
                storeReceiverApplicationId(normalized)
            }
            return .applicationID(normalized)
        }

        if let activeDiscoveryMode {
            return activeDiscoveryMode
        }

        guard let stored = userDefaults.string(forKey: Constants.receiverApplicationIdKey),
              let normalized = try? Self.validateReceiverApplicationId(stored) else {
            return nil
        }
        return .applicationID(normalized)
    }

    // MARK: Cast context lifecycle

    private func ensureCastContextInitialized(mode: DiscoveryMode) throws {
        if GCKCastContext.isSharedInstanceInitialized() {
            if let activeDiscoveryMode, activeDiscoveryMode != mode {
                print("[ChromecastPlugin] discovery mode conflict: active=\(activeDiscoveryMode.logDescription), requested=\(mode.logDescription)")
                throw ChromecastPluginError.castConnectionFailed
            }
            if activeDiscoveryMode == nil {
                // Context was initialized outside this wrapper (e.g. from an
                // earlier code path): adopt the requested mode only if consistent.
                activeDiscoveryMode = mode
            }
            attachSessionListenerIfNeeded()
            return
        }

        let criteria: GCKDiscoveryCriteria
        switch mode {
        case .applicationID(let appId):
            criteria = GCKDiscoveryCriteria(applicationID: appId)
        case .namespaces:
            criteria = GCKDiscoveryCriteria(namespaces: [Constants.mediaNamespace])
        }
        print("[ChromecastPlugin] initializing GCKCastContext with \(mode.logDescription)")
        let options = GCKCastOptions(discoveryCriteria: criteria)
        options.physicalVolumeButtonsWillControlDeviceVolume = true
        GCKCastContext.setSharedInstanceWith(options)
        activeDiscoveryMode = mode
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
