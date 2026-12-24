var capacitorChromecast = (function (exports, core) {
    'use strict';

    const RECEIVER_APPLICATION_ID_VALIDATION_MESSAGE = 'Receiver application ID must be an 8-character hexadecimal Google Cast receiver application ID.';
    const RECEIVER_APPLICATION_ID_PATTERN = /^[A-F0-9]{8}$/;
    const createChromecastError = (code, message) => {
        const error = new Error(message);
        error.name = 'ChromecastError';
        error.code = code;
        return error;
    };
    const normalizeReceiverApplicationId = (value) => {
        const normalized = value === null || value === void 0 ? void 0 : value.trim().toUpperCase();
        // No ID given: callers opt into generic (namespace) discovery and provide
        // no receiver application ID filter. Nothing to validate.
        if (!normalized) {
            return undefined;
        }
        if (RECEIVER_APPLICATION_ID_PATTERN.test(normalized)) {
            return normalized;
        }
        throw createChromecastError('INVALID_RECEIVER_APPLICATION_ID', RECEIVER_APPLICATION_ID_VALIDATION_MESSAGE);
    };

    const nativeChromecastPlugin = core.registerPlugin('Chromecast', {
        web: () => Promise.resolve().then(function () { return web; }).then((module) => new module.ChromecastWeb()),
    });
    class ChromecastClient {
        constructor(plugin = nativeChromecastPlugin) {
            this.plugin = plugin;
        }
        async initialize(options) {
            // Empty/omitted ID opts into generic discovery: only a non-empty value is
            // validated, so the generic path is never blocked by ID validation.
            const receiverApplicationId = normalizeReceiverApplicationId(options === null || options === void 0 ? void 0 : options.receiverApplicationId);
            if (this.initializedReceiverApplicationId === receiverApplicationId) {
                return;
            }
            if (this.initializePromise) {
                await this.initializePromise;
                if (this.initializedReceiverApplicationId === receiverApplicationId) {
                    return;
                }
            }
            const initializePromise = this.plugin.initialize(Object.assign({}, (receiverApplicationId ? { receiverApplicationId } : {})));
            this.initializePromise = initializePromise;
            try {
                await initializePromise;
                this.initializedReceiverApplicationId = receiverApplicationId;
            }
            finally {
                if (this.initializePromise === initializePromise) {
                    this.initializePromise = undefined;
                }
            }
        }
        async show() {
            await this.plugin.show();
        }
        async hide() {
            await this.plugin.hide();
        }
        async loadMedia(options) {
            await this.plugin.loadMedia(options);
        }
        async isConnected() {
            const { isConnected } = await this.plugin.isConnected();
            return isConnected;
        }
        addListener(eventName, listenerFunc) {
            return this.plugin.addListener(eventName, listenerFunc);
        }
        async removeAllListeners() {
            await this.plugin.removeAllListeners();
        }
    }
    const createChromecast = () => new ChromecastClient();

    const Chromecast = createChromecast();

    const unsupportedPlatformError = () => createChromecastError('UNSUPPORTED_PLATFORM', 'Chromecast is not supported on the web platform.');
    class ChromecastWeb extends core.WebPlugin {
        async initialize(options) {
            // Optional: generic mode passes no ID; only validate when one is given.
            if (options === null || options === void 0 ? void 0 : options.receiverApplicationId) {
                normalizeReceiverApplicationId(options.receiverApplicationId);
            }
            throw unsupportedPlatformError();
        }
        async show() {
            throw unsupportedPlatformError();
        }
        async hide() {
            // Nothing to hide on web.
        }
        async loadMedia(options) {
            throw unsupportedPlatformError();
        }
        async isConnected() {
            throw unsupportedPlatformError();
        }
    }

    var web = /*#__PURE__*/Object.freeze({
        __proto__: null,
        ChromecastWeb: ChromecastWeb
    });

    exports.Chromecast = Chromecast;
    exports.ChromecastClient = ChromecastClient;

    return exports;

})({}, capacitorExports);
//# sourceMappingURL=plugin.js.map
