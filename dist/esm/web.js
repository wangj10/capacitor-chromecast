import { WebPlugin } from '@capacitor/core';
import { createChromecastError, normalizeReceiverApplicationId } from './errors.js';
const unsupportedPlatformError = () => createChromecastError('UNSUPPORTED_PLATFORM', 'Chromecast is not supported on the web platform.');
export class ChromecastWeb extends WebPlugin {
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
        void options;
        throw unsupportedPlatformError();
    }
    async isConnected() {
        throw unsupportedPlatformError();
    }
}
//# sourceMappingURL=web.js.map