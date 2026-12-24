export type ChromecastErrorCode = 'NOT_INITIALIZED' | 'INVALID_RECEIVER_APPLICATION_ID' | 'INVALID_MEDIA_URL' | 'CAST_NOT_AVAILABLE' | 'CAST_CONNECTION_FAILED' | 'CAST_SESSION_NOT_CONNECTED' | 'MEDIA_LOAD_FAILED' | 'UNSUPPORTED_PLATFORM';
export declare const RECEIVER_APPLICATION_ID_VALIDATION_MESSAGE = "Receiver application ID must be an 8-character hexadecimal Google Cast receiver application ID.";
export declare const createChromecastError: (code: ChromecastErrorCode, message: string) => Error & {
    code: ChromecastErrorCode;
};
export declare const normalizeReceiverApplicationId: (value: string | null | undefined) => string | undefined;
