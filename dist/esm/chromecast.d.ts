import type { PluginListenerHandle } from '@capacitor/core';
import type { ChromecastPlugin, InitializeOptions, LoadMediaOptions, SessionStateChangedEvent } from './definitions.js';
type NativeChromecastPlugin = {
    initialize(options: InitializeOptions): Promise<void>;
    show(): Promise<void>;
    hide(): Promise<void>;
    loadMedia(options: LoadMediaOptions): Promise<void>;
    isConnected(): Promise<{
        isConnected: boolean;
    }>;
    addListener(eventName: 'sessionStateChanged', listenerFunc: (event: SessionStateChangedEvent) => void): Promise<PluginListenerHandle>;
    removeAllListeners(): Promise<void>;
};
export declare class ChromecastClient implements ChromecastPlugin {
    private readonly plugin;
    private initializedReceiverApplicationId?;
    private initializePromise?;
    constructor(plugin?: NativeChromecastPlugin);
    initialize(options?: InitializeOptions): Promise<void>;
    show(): Promise<void>;
    hide(): Promise<void>;
    loadMedia(options: LoadMediaOptions): Promise<void>;
    isConnected(): Promise<boolean>;
    addListener(eventName: 'sessionStateChanged', listenerFunc: (event: SessionStateChangedEvent) => void): Promise<PluginListenerHandle>;
    removeAllListeners(): Promise<void>;
}
export declare const createChromecast: () => ChromecastPlugin;
export {};
