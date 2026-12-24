# Capacitor Chromecast

A Capacitor plugin that opens Google Cast / Chromecast native picker from JavaScript or TypeScript.

## Compatibility

| Plugin version | Capacitor compatibility | Maintained |
| -------------- | ----------------------- | ---------- |
| v8.\*.\*       | v8.\*.\*                | ✅         |

## Supported platforms

| Platform | Support | Minimum version            |
| -------- | ------- | -------------------------- |
| iOS      | ✅      | iOS 15                     |
| Android  | ✅      | API level 24 (Android 7.0) |
| Web      | ❌      | —                          |

Chromecast functionality is provided by the native iOS and Android implementations. Calls on the web platform reject with an `UNSUPPORTED_PLATFORM` error.

## Install

```bash
npm install @capnative/capacitor-chromecast
npx cap sync
```

## Initialization

You must provide your Google Cast receiver application ID either in JavaScript or in Capacitor config.

### JavaScript initialization

```typescript
import { Chromecast } from '@capnative/capacitor-chromecast';

await Chromecast.initialize({
  receiverApplicationId: 'YOUR_RECEIVER_APPLICATION_ID',
});
```

### Capacitor config initialization

You can either modify your `capacitor.config.ts` file

```typescript
import { CapacitorConfig } from '@capacitor/cli';

export default CapacitorConfig({
  plugins: {
    Chromecast: {
      receiverApplicationId: 'YOUR_RECEIVER_APPLICATION_ID',
    },
  },
});
```

or your `capacitor.config.json` file

```json
{
  "plugins": {
    "Chromecast": {
      "receiverApplicationId": "YOUR_RECEIVER_APPLICATION_ID"
    }
  }
}
```

The receiver application ID must be an 8-character hexadecimal Google Cast application ID.

## Basic usage

```typescript
import { Chromecast } from '@capnative/capacitor-chromecast';

await Chromecast.initialize({
  receiverApplicationId: 'YOUR_RECEIVER_APPLICATION_ID',
});

await Chromecast.addListener('sessionStateChanged', async (event) => {
  if (event.state === 'connected') {
    await Chromecast.loadMedia({
      url: 'https://example.com/video.mp4',
    });
  }
});

await Chromecast.show();
```

## iOS setup

Google Cast discovery on iOS requires local-network and Bonjour declarations in the consuming app's `Info.plist`.
Add:

```xml
<key>NSLocalNetworkUsageDescription</key>
<string>This app uses Google Cast to discover and connect to nearby devices.</string>
<key>NSBonjourServices</key>
<array>
  <string>_googlecast._tcp</string>
  <string>_YOUR_RECEIVER_APPLICATION_ID._googlecast._tcp</string>
</array>
```

If you use the full Bluetooth-enabled Google Cast SDK in your app setup, Google may also require Bluetooth-related usage descriptions. Review the latest Google Cast iOS setup guidance for your chosen SDK distribution.

## API

<docgen-index>

* [`initialize(...)`](#initialize)
* [`show()`](#show)
* [`hide()`](#hide)
* [`loadMedia(...)`](#loadmedia)
* [`isConnected()`](#isconnected)
* [`addListener('sessionStateChanged', ...)`](#addlistenersessionstatechanged-)
* [`removeAllListeners()`](#removealllisteners)
* [Interfaces](#interfaces)
* [Type Aliases](#type-aliases)

</docgen-index>

<docgen-api>
<!--Update the source file JSDoc comments and rerun docgen to update the docs below-->

### initialize(...)

```typescript
initialize(options?: InitializeOptions | undefined) => Promise<void>
```

Initializes the native Google Cast SDK with your receiver application ID.

Call this once during application startup, or configure the same value in
`capacitor.config.*` under `plugins.Chromecast.receiverApplicationId`.

| Param         | Type                                                            |
| ------------- | --------------------------------------------------------------- |
| **`options`** | <code><a href="#initializeoptions">InitializeOptions</a></code> |

--------------------


### show()

```typescript
show() => Promise<void>
```

Opens the official native Google Cast device picker.

--------------------


### hide()

```typescript
hide() => Promise<void>
```

Dismisses the native cast device picker overlay if present.

--------------------


### loadMedia(...)

```typescript
loadMedia(options: LoadMediaOptions) => Promise<void>
```

Loads media from a URL on the currently connected Chromecast device.

| Param         | Type                                                          |
| ------------- | ------------------------------------------------------------- |
| **`options`** | <code><a href="#loadmediaoptions">LoadMediaOptions</a></code> |

--------------------


### isConnected()

```typescript
isConnected() => Promise<boolean>
```

Returns whether there is an active Chromecast device connection.

**Returns:** <code>Promise&lt;boolean&gt;</code>

--------------------


### addListener('sessionStateChanged', ...)

```typescript
addListener(eventName: 'sessionStateChanged', listenerFunc: (event: SessionStateChangedEvent) => void) => Promise<PluginListenerHandle>
```

| Param              | Type                                                                                              |
| ------------------ | ------------------------------------------------------------------------------------------------- |
| **`eventName`**    | <code>'sessionStateChanged'</code>                                                                |
| **`listenerFunc`** | <code>(event: <a href="#sessionstatechangedevent">SessionStateChangedEvent</a>) =&gt; void</code> |

**Returns:** <code>Promise&lt;<a href="#pluginlistenerhandle">PluginListenerHandle</a>&gt;</code>

--------------------


### removeAllListeners()

```typescript
removeAllListeners() => Promise<void>
```

--------------------


### Interfaces


#### InitializeOptions

| Prop                        | Type                | Description                                                                                                                                                                                                                                                                                                                                                          |
| --------------------------- | ------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **`receiverApplicationId`** | <code>string</code> | Google Cast receiver application ID from the Google Cast Developer Console. This must be an 8-character hexadecimal application ID such as `CC1AD845`. Optional: when omitted (or when configured as a generic discovery mode), discovery matches devices by the standard media namespace (`urn:x-cast:com.google.cast.media`) instead of a receiver application ID. |


#### LoadMediaOptions

| Prop      | Type                | Description                                                           |
| --------- | ------------------- | --------------------------------------------------------------------- |
| **`url`** | <code>string</code> | Absolute URL of the media to load on the connected Chromecast device. |


#### PluginListenerHandle

| Prop         | Type                                      |
| ------------ | ----------------------------------------- |
| **`remove`** | <code>() =&gt; Promise&lt;void&gt;</code> |


#### SessionStateChangedEvent

| Prop        | Type                                                  |
| ----------- | ----------------------------------------------------- |
| **`state`** | <code><a href="#sessionstate">SessionState</a></code> |


### Type Aliases


#### SessionState

<code>'connecting' | 'connected' | 'disconnected'</code>

</docgen-api>

## Future media-casting capabilities

The repository is structured so future Cast functionality can be added without breaking the simple `show()` API. Likely follow-up APIs include:

- `getSession()`
- `disconnect()`
- `play()`
- `pause()`
- `stop()`
- `seek()`
- `setVolume()`
- `getMediaStatus()`
