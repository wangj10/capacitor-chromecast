import { registerPlugin } from '@capacitor/core';
import { normalizeReceiverApplicationId } from './errors.js';
const nativeChromecastPlugin = registerPlugin('Chromecast', {
    web: () => import('./web.js').then((module) => new module.ChromecastWeb()),
});
export class ChromecastClient {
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
export const createChromecast = () => new ChromecastClient();
//# sourceMappingURL=chromecast.js.map