import { WebPlugin } from '@capacitor/core';

import type { ChromecastPlugin, InitializeOptions, LoadMediaOptions } from './definitions.js';
import { createChromecastError, normalizeReceiverApplicationId } from './errors.js';

const unsupportedPlatformError = () =>
  createChromecastError('UNSUPPORTED_PLATFORM', 'Chromecast is not supported on the web platform.');

export class ChromecastWeb extends WebPlugin implements ChromecastPlugin {
  async initialize(options?: InitializeOptions): Promise<void> {
    // Optional: generic mode passes no ID; only validate when one is given.
    if (options?.receiverApplicationId) {
      normalizeReceiverApplicationId(options.receiverApplicationId);
    }
    throw unsupportedPlatformError();
  }

  async show(): Promise<void> {
    throw unsupportedPlatformError();
  }

  async hide(): Promise<void> {
    // Nothing to hide on web.
  }

  async loadMedia(options: LoadMediaOptions): Promise<void> {
    void options;
    throw unsupportedPlatformError();
  }

  async isConnected(): Promise<boolean> {
    throw unsupportedPlatformError();
  }
}
