export const RECEIVER_APPLICATION_ID_VALIDATION_MESSAGE = 'Receiver application ID must be an 8-character hexadecimal Google Cast receiver application ID.';
const RECEIVER_APPLICATION_ID_PATTERN = /^[A-F0-9]{8}$/;
export const createChromecastError = (code, message) => {
    const error = new Error(message);
    error.name = 'ChromecastError';
    error.code = code;
    return error;
};
export const normalizeReceiverApplicationId = (value) => {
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
//# sourceMappingURL=errors.js.map