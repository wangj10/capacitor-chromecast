import Capacitor
import Foundation

@objc(ChromecastPlugin)
public class ChromecastPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "ChromecastPlugin"
    public let jsName = "Chromecast"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "initialize", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "show", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "hide", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "loadMedia", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "isConnected", returnType: CAPPluginReturnPromise)
    ]

    private let implementation = Chromecast()

    public override func load() {
        // Test opt-in: switch discovery from receiver app ID to media namespace,
        // which finds plain _googlecast._tcp broadcasters (AirServer on Mac).
        implementation.discoveryByNamespaces = self.getConfig().getBoolean("discoveryByNamespaces", false)

        implementation.sessionStateChangedHandler = { [weak self] state in
            // GCKSessionManager listener callbacks have no documented thread
            // guarantee: hop to main before notifying so state emission and
            // listener access are consistently main-thread-confined.
            let emit: () -> Void = { self?.notifyListeners("sessionStateChanged", data: ["state": state]) }
            if Thread.isMainThread {
                emit()
            } else {
                DispatchQueue.main.async(execute: emit)
            }
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            do {
                try self.implementation.prepare(configuredReceiverApplicationId: self.getConfig().getString("receiverApplicationId"))
            } catch {
                print("ChromecastPlugin configuration warning: \(error)")
            }
        }
    }

    @objc func initialize(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            do {
                let receiverApplicationId = call.getString("receiverApplicationId")
                try self.implementation.initialize(receiverApplicationId: receiverApplicationId)
                print("[ChromecastPlugin] initialize OK (receiver \(receiverApplicationId ?? "<generic: namespace discovery>"))")
                call.resolve()
            } catch let error as ChromecastPluginError {
                print("[ChromecastPlugin] initialize FAILED (\(error.code)): \(error.message)")
                call.reject(error.message, error.code)
            } catch {
                print("[ChromecastPlugin] initialize FAILED (unexpected): \(error)")
                call.reject("Failed to initialize Google Cast.", ChromecastPluginError.castConnectionFailed.code, error)
            }
        }
    }

    @objc func show(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            do {
                try self.implementation.show(configuredReceiverApplicationId: self.getConfig().getString("receiverApplicationId"))
                print("[ChromecastPlugin] show OK: cast button overlay added to host view")
                call.resolve()
            } catch let error as ChromecastPluginError {
                print("[ChromecastPlugin] show FAILED (\(error.code)): \(error.message)")
                call.reject(error.message, error.code)
            } catch {
                print("[ChromecastPlugin] show FAILED (unexpected): \(error)")
                call.reject("Failed to open the Google Cast device picker.", ChromecastPluginError.castNotAvailable.code, error)
            }
        }
    }

    @objc func hide(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            self.implementation.hide()
            call.resolve()
        }
    }

    @objc func loadMedia(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            do {
                try self.implementation.loadMedia(
                    url: call.getString("url") ?? "",
                    configuredReceiverApplicationId: self.getConfig().getString("receiverApplicationId")
                ) { error in
                    guard let error else {
                        call.resolve()
                        return
                    }
                    call.reject(error.message, error.code)
                }
            } catch let error as ChromecastPluginError {
                call.reject(error.message, error.code)
            } catch {
                call.reject(ChromecastPluginError.mediaLoadFailed.message, ChromecastPluginError.mediaLoadFailed.code, error)
            }
        }
    }

    @objc func isConnected(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            do {
                let isConnected = try self.implementation.isConnected(
                    configuredReceiverApplicationId: self.getConfig().getString("receiverApplicationId")
                )
                call.resolve(["isConnected": isConnected])
            } catch let error as ChromecastPluginError {
                call.reject(error.message, error.code)
            } catch {
                call.reject("Failed to check the Google Cast connection status.", ChromecastPluginError.castNotAvailable.code, error)
            }
        }
    }
}
