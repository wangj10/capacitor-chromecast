import { WebPlugin } from '@capacitor/core';
import { createChromecastError, normalizeReceiverApplicationId } from './errors.js';
const unsupportedPlatformError = () => createChromecastError('UNSUPPORTED_PLATFORM', 'Chromecast is not supported on the web platform.');
export class ChromecastWeb extends WebPlugin {
    async initialize(options) {
        normalizeReceiverApplicationId(options.receiverApplicationId);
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