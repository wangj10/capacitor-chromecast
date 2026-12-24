import { WebPlugin } from '@capacitor/core';
import type { ChromecastPlugin, InitializeOptions, LoadMediaOptions } from './definitions.js';
export declare class ChromecastWeb extends WebPlugin implements ChromecastPlugin {
    initialize(options?: InitializeOptions): Promise<void>;
    show(): Promise<void>;
    hide(): Promise<void>;
    loadMedia(options: LoadMediaOptions): Promise<void>;
    isConnected(): Promise<boolean>;
}
