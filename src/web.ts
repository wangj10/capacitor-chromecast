import { WebPlugin } from '@capacitor/core';

import type { ChromecastPlugin, InitializeOptions, LoadMediaOptions } from './definitions.js';
import { createChromecastError, normalizeReceiverApplicationId } from './errors.js';

const unsupportedPlatformError = () =>
  createChromecastError('UNSUPPORTED_PLATFORM', 'Chromecast is not supported on the web platform.');

export class ChromecastWeb extends WebPlugin implements ChromecastPlugin {
  async initialize(options?: InitializeOptions): Promise<void> {
    // Optional: only validate when an ID is given; an omitted ID falls back
    // to Google's default media receiver (CC1AD845) on the native side.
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
