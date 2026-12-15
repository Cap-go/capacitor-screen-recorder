# Capacitor Screen Recorder Plugin: Record the Screen on iOS and Android

<a id="capacitor-screen-recorder"></a>

Record the device screen from your Capacitor app, with optional audio, for bug reports, tutorials and demos.

`@capgo/capacitor-screen-recorder` is a Capacitor plugin for iOS and Android, usable in Ionic and plain Capacitor apps. It uses ReplayKit on iOS and MediaProjection on Android, and can tell you when the OS records the screen (iOS, and Android 15+).

<a href="https://capgo.app/?ref=plugin_screen_recorder"><img src="https://capgo.app/readme-banner.svg?repo=Cap-go/capacitor-screen-recorder" alt="Capgo - Build Capacitor apps with AI, ship updates instantly" /></a>

<div align="center">
  <p><b>Capgo</b>: push fixes to your Capacitor users in minutes, build signed iOS and Android apps without a Mac, and roll back in one click.</p>
  <h2><a href="https://capgo.app/register/?ref=plugin_screen_recorder">➡️ Get started for free</a></h2>
  <p>14-day free trial. No credit card required</p>
</div>

> 🤖 **Building with an AI coding agent?** Install [Capgo skills](https://capgo.app/skills/?ref=plugin_screen_recorder) so Claude Code, Codex, Cursor, Copilot, or Gemini CLI know how to install and use `@capgo/capacitor-screen-recorder` in your Capacitor app: `npx skills add Cap-go/capgo-skills`. Then ask your agent: *"Add @capgo/capacitor-screen-recorder to my Capacitor app and wire it up."* [Agent setup guides](https://capgo.app/agents/?ref=plugin_screen_recorder) · [Hosted MCP](https://capgo.app/docs/ai/mcp/?ref=plugin_screen_recorder)

<p align="center">
  <img src="https://raw.githubusercontent.com/Cap-go/capacitor-screen-recorder/main/assets/github-social-preview.png" alt="@capgo/capacitor-screen-recorder for Capacitor apps" width="300" />
</p>

## Built and maintained with AI

We build, improve and fix our plugins with heavy use of AI, so issues usually get fixed in under a day and pull requests get feedback the same day. A human still reviews, tests and merges 50+ pull requests daily.

- Most plugin issues get a fix pull request the same day, often within a couple of hours, and are usually resolved in one to two days.
- Every pull request goes through our AI review system, usually within minutes.
- Our AI pre-checks tests, code review, conventions and security, then a human reviews, tests and merges.
- A human, Martin, reviews, tests and merges 50+ pull requests every day.
- In the last 90 days, 95% of plugin issues were resolved.

[Learn more about how we build with AI](https://capgo.app/docs/plugins/ai-engineering/)

## Key features

- **Start**: `start()` begins recording after the system consent prompt.
- **Stop**: `stop()` ends the recording and resolves with `{ url }`, the saved file, so you can process or upload it without a manual picker (`content://` MediaStore URI on Android 13+, `file://` elsewhere).
- **Audio**: set `recordAudio` to capture sound with the video.
- **Native capture**: ReplayKit on iOS, saved to the Photos library, and MediaProjection on Android.
- **Capture detection**: `getCaptureState()` and `captureStateChanged` when the OS records the screen (iOS; Android 15+).
- **Platforms**: iOS and Android. Not available on web.

<a id="detect-screen-capture"></a>

## Detect screen recording and screen capture

Know when the OS records or mirrors the screen, so you can hide sensitive content like codes or card numbers. On iOS this covers ReplayKit, the system recorder and AirPlay mirroring. On Android 15+ it reports screen recordings that the OS detects; mirroring tools such as scrcpy may not be reported, so do not rely on it as your only protection. Older Android always reports `false`.

```css
body.hide-sensitive .sensitive {
  visibility: hidden;
}
```

```typescript
import { ScreenRecorder } from '@capgo/capacitor-screen-recorder';

const hideSensitive = (hidden: boolean) => document.body.classList.toggle('hide-sensitive', hidden);

// Subscribe first so a change during the initial read is not missed.
let gotEvent = false;
await ScreenRecorder.addListener('captureStateChanged', ({ isCaptured }) => {
  gotEvent = true;
  hideSensitive(isCaptured);
});

const { isCaptured } = await ScreenRecorder.getCaptureState();
if (!gotEvent) {
  hideSensitive(isCaptured);
}
```

More in the [plugin documentation](https://capgo.app/docs/plugins/screen-recorder/).

## Documentation

Read the full [Capacitor Screen Recorder plugin documentation](https://capgo.app/docs/plugins/screen-recorder/) on the Capgo docs, or start with the [Capacitor Screen Recorder getting started guide](https://capgo.app/docs/plugins/screen-recorder/getting-started/).

<a id="compatibility"></a>

## Capacitor version compatibility

| Plugin version | Capacitor compatibility | Maintained |
| -------------- | ----------------------- | ---------- |
| v9.\*.\* | v9.\*.\* | ✅ |
| v8.\*.\* | v8.\*.\* | On demand |
| v7.\*.\*       | v7.\*.\*                | On demand   |
| v6.\*.\*       | v6.\*.\*                | ❌          |
| v5.\*.\*       | v5.\*.\*                | ❌          |

> **Note:** The major version of this plugin follows the major version of Capacitor. Use the version that matches your Capacitor installation (e.g., plugin v9 for Capacitor 9). Only the latest major version is actively maintained.

Upgrading an existing app from v8? Read [Migrating from v8 to v9](#migrating-from-v8-to-v9) before you run the install command, because v9 needs Capacitor 9 installed in the same step.

<a id="install"></a>

## Install the Capacitor Screen Recorder plugin

You can use our AI-Assisted Setup to install the plugin. Add the Capgo skills to your AI tool using the following command:

```bash
npx skills add https://github.com/cap-go/capacitor-skills --skill capacitor-plugins
```

Then use the following prompt:

```text
Use the `capacitor-plugins` skill from `cap-go/capacitor-skills` to install the `@capgo/capacitor-screen-recorder` plugin in my project.
```

If you prefer Manual Setup, install the plugin by running the following commands and follow the platform-specific instructions below:

```bash
npm install @capgo/capacitor-screen-recorder
npx cap sync
```

<a id="ios"></a>

## iOS setup

add NSPhotoLibraryAddUsageDescription in your info.plist

<a id="android"></a>

## Android setup
increase project's minSdk version to 23, it's required by the dependency HBRecorder

Add these permissions in your `AndroidManifest.xml`:
```xml
<uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32" />
<uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="32" />
<uses-permission android:name="android.permission.WRITE_INTERNAL_STORAGE" />
<uses-permission android:name="android.permission.RECORD_AUDIO" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MICROPHONE" />
```

The plugin manifest already declares the three `FOREGROUND_SERVICE*` permissions, so they are merged into your app automatically. `FOREGROUND_SERVICE_MICROPHONE` is required on Android 14+ when `recordAudio` is true.

### Add JitPack Repository
Add JitPack repository to your Android app's build.gradle (android/app/build.gradle):

```gradle
allprojects {
    repositories {
        google()
        mavenCentral()
        maven { url 'https://jitpack.io/' }
    }
}
```

### Variables

This plugin will use the following project variables (defined in your app's `variables.gradle` file):
- `$kotlinVersion` version of `org.jetbrains.kotlin:kotlin-stdlib-jdk7` (default: `1.7.21`)

If you have compilation issue `Duplicate class androidx.lifecycle.ViewModelLazy`
i found in this the solution who worked for me:
https://stackoverflow.com/questions/73406969/duplicate-class-androidx-lifecycle-viewmodellazy-found-in-modules-lifecycle-view

Add this
```
configurations {
    all {
        exclude group: 'androidx.lifecycle', module: 'lifecycle-runtime-ktx'
        exclude group: 'androidx.lifecycle', module: 'lifecycle-viewmodel-ktx'
    }
}
an
```
line 2 in file `android/app/build.gradle`

## Configuration

No configuration required for this plugin.

## Migrating from v8 to v9

v9 of `@capgo/capacitor-screen-recorder` targets Capacitor 9. Update Capacitor and this plugin together, then sync the native projects:

```bash
npm install @capacitor/core@^9.0.0 @capacitor/cli@^9.0.0 @capacitor/ios@^9.0.0 @capacitor/android@^9.0.0 @capgo/capacitor-screen-recorder@^9.0.0
npx cap sync
```

Capacitor 9 needs Node.js 24+, iOS 16+ (Xcode 27) and Android minSdk 26 / compileSdk 37. Follow the official [Capacitor 9 update guide](https://capacitorjs.com/docs/updating/9-0) for the app side changes.

No plugin API was removed: the JavaScript API of v9 is the same as v8.

<a id="api"></a>

## Capacitor Screen Recorder plugin API

<docgen-index>

* [`start(...)`](#start)
* [`stop()`](#stop)
* [`addListener('onStopped', ...)`](#addlisteneronstopped-)
* [`getCaptureState()`](#getcapturestate)
* [`addListener('captureStateChanged', ...)`](#addlistenercapturestatechanged-)
* [`removeAllListeners()`](#removealllisteners)
* [`getPluginVersion()`](#getpluginversion)
* [Interfaces](#interfaces)
* [Type Aliases](#type-aliases)

</docgen-index>

<docgen-api>
<!--Update the source file JSDoc comments and rerun docgen to update the docs below-->

Capacitor Screen Recorder Plugin for recording the device screen.
Allows you to capture video recordings of the screen with optional audio.

### start(...)

```typescript
start(options?: StartRecordingOptions | undefined) => Promise<void>
```

Start recording the device screen.

Initiates screen recording with optional audio capture. The user will be
prompted to grant screen recording permissions if not already granted.
On iOS, the system recording UI will be displayed. On Android, the recording
starts immediately after permission is granted.

| Param         | Type                                                                    | Description                       |
| ------------- | ----------------------------------------------------------------------- | --------------------------------- |
| **`options`** | <code><a href="#startrecordingoptions">StartRecordingOptions</a></code> | - Recording configuration options |

**Since:** 1.0.0

--------------------


### stop()

```typescript
stop() => Promise<ScreenRecorderStopResult>
```

Stop the current screen recording.

Stops the active screen recording and saves the video to the device's
camera roll or gallery. On iOS, the system will show a preview of the
recording. On Android, the video is saved directly to the gallery.

Resolves with the URI of the saved file so you can process or upload it
without asking the user to pick it again.

**Returns:** <code>Promise&lt;<a href="#screenrecorderstopresult">ScreenRecorderStopResult</a>&gt;</code>

**Since:** 1.0.0

--------------------


### addListener('onStopped', ...)

```typescript
addListener(eventName: 'onStopped', listenerFunc: (event: ScreenRecorderStoppedEvent) => void) => Promise<PluginListenerHandle>
```

Listen for recordings that ended without {@link stop} being called.

| Param              | Type                                                                                                  | Description                                                                                                          |
| ------------------ | ----------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------- |
| **`eventName`**    | <code>'onStopped'</code>                                                                              | - `onStopped`                                                                                                        |
| **`listenerFunc`** | <code>(event: <a href="#screenrecorderstoppedevent">ScreenRecorderStoppedEvent</a>) =&gt; void</code> | - Called with a `ScreenRecorderStoppedEvent` (`url` and optional `error`) when the recording ended outside `stop()`. |

**Returns:** <code>Promise&lt;<a href="#pluginlistenerhandle">PluginListenerHandle</a>&gt;</code>

**Since:** 8.4.0

--------------------


### getCaptureState()

```typescript
getCaptureState() => Promise<ScreenCaptureState>
```

Read whether the OS is currently capturing the device screen.

iOS uses `UIScreen.isCaptured`. Android 15+ (API 35) uses
`WindowManager` screen recording callbacks and needs the
`DETECT_SCREEN_RECORDING` permission, which this plugin declares.
Older Android returns `false`.

**Returns:** <code>Promise&lt;<a href="#screencapturestate">ScreenCaptureState</a>&gt;</code>

**Since:** 9.2.0

--------------------


### addListener('captureStateChanged', ...)

```typescript
addListener(eventName: 'captureStateChanged', listenerFunc: (event: ScreenCaptureStateChangeEvent) => void) => Promise<PluginListenerHandle>
```

Listen for changes to the OS screen capture state, for example when a
recording or mirroring starts or stops, or when this app's windows become
visible or hidden in an ongoing recording (Android 15+).

Emitted on iOS and Android 15+ only. The web implementation never emits
this event, and Android 14 and older never report capture.

| Param              | Type                                                                                                        | Description                                                                                                                 |
| ------------------ | ----------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| **`eventName`**    | <code>'captureStateChanged'</code>                                                                          | - `captureStateChanged`                                                                                                     |
| **`listenerFunc`** | <code>(event: <a href="#screencapturestatechangeevent">ScreenCaptureStateChangeEvent</a>) =&gt; void</code> | - Called with a <a href="#screencapturestatechangeevent">`ScreenCaptureStateChangeEvent`</a> whenever `isCaptured` changes. |

**Returns:** <code>Promise&lt;<a href="#pluginlistenerhandle">PluginListenerHandle</a>&gt;</code>

**Since:** 9.2.0

--------------------


### removeAllListeners()

```typescript
removeAllListeners() => Promise<void>
```

Remove all listeners registered with {@link addListener}.

**Since:** 8.4.0

--------------------


### getPluginVersion()

```typescript
getPluginVersion() => Promise<{ version: string; }>
```

Get the native Capacitor plugin version.

**Returns:** <code>Promise&lt;{ version: string; }&gt;</code>

**Since:** 1.0.0

--------------------


### Interfaces


#### StartRecordingOptions

Options for {@link ScreenRecorderPlugin.start}.

| Prop                   | Type                                                                                                                | Description                                                                                                                                                                                                                                                                                                                                               | Default            | Since |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------ | ----- |
| **`recordAudio`**      | <code>boolean</code>                                                                                                | Whether to record audio along with the screen video.                                                                                                                                                                                                                                                                                                      | <code>false</code> | 1.0.0 |
| **`format`**           | <code><a href="#screenrecordervideoformat">ScreenRecorderVideoFormat</a> \| 'video/mp4' \| 'video/quicktime'</code> | Video container format for the saved recording. Accepts `mp4`, `mov`, or MIME types `video/mp4` and `video/quicktime`. iOS supports both `mp4` and `mov`. Android records MPEG-4 (`.mp4`) regardless of this value.                                                                                                                                       | <code>'mp4'</code> | 8.3.0 |
| **`saveToCameraRoll`** | <code>boolean</code>                                                                                                | Whether to save the recording to the device photo library when {@link ScreenRecorderPlugin.stop} is called. When `false`, the recording is not added to Photos and the file stays in the app Documents directory; use the `url` returned by {@link ScreenRecorderPlugin.stop}. iOS only. Android always publishes finished recordings to the media store. | <code>true</code>  | 9.0.1 |


#### ScreenRecorderStopResult

Result of {@link ScreenRecorderPlugin.stop}.

| Prop      | Type                | Description                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      | Since |
| --------- | ------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----- |
| **`url`** | <code>string</code> | Local URI of the saved recording, ready to read or upload. On Android API 33 and newer, a successfully published recording uses a `content://` MediaStore URI. When publication fails, the plugin returns a `file://` URI to the app-local copy instead. Older Android versions and iOS use `file://` when a path is available. On iOS the file stays on disk after `stop()` resolves, so your app owns it and should delete it when finished. Empty string when no recording was active or the file path could not be resolved. | 9.1.0 |


#### PluginListenerHandle

| Prop         | Type                                      |
| ------------ | ----------------------------------------- |
| **`remove`** | <code>() =&gt; Promise&lt;void&gt;</code> |


#### ScreenRecorderStoppedEvent

Payload for the `onStopped` event.

Fired when a recording ends without {@link ScreenRecorderPlugin.stop} being
called: the user stopped capture from the system UI (Android "Stop sharing"),
the recorder hit a limit (max duration or max file size), or the system
interrupted capture (iOS, for example an incoming call).

| Prop        | Type                | Description                                                                                                                                                                                                                                                                                                                                                         | Since |
| ----------- | ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----- |
| **`url`**   | <code>string</code> | Local URI of the finished recording. On Android API 33 and newer, a successfully published recording uses a `content://` MediaStore URI. When publication fails, the plugin may return a `file://` URI to the app-local copy instead. Older Android versions and iOS use `file://` when a path is available. Empty string when the file path could not be resolved. | 8.4.0 |
| **`error`** | <code>string</code> | Error message when the recording ended with a failure.                                                                                                                                                                                                                                                                                                              | 8.4.0 |


#### ScreenCaptureState

Whether the system is currently recording or mirroring the device screen.

| Prop             | Type                 | Description                                                                                                                                                                                                                                                                                                                                         | Since |
| ---------------- | -------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----- |
| **`isCaptured`** | <code>boolean</code> | `true` when OS-level screen capture is active. On iOS this covers ReplayKit, the system recorder and mirroring. On Android 15+ it is `true` while this app's windows are visible in a screen recording that the OS detects. Android may not report mirroring tools such as scrcpy, so do not use this as the only protection for sensitive content. | 9.2.0 |


#### ScreenCaptureStateChangeEvent

Payload for the `captureStateChanged` event.

| Prop             | Type                 | Since |
| ---------------- | -------------------- | ----- |
| **`isCaptured`** | <code>boolean</code> | 9.2.0 |


### Type Aliases


#### ScreenRecorderVideoFormat

Supported video container formats for screen recordings.

<code>'mp4' | 'mov'</code>

</docgen-api>
