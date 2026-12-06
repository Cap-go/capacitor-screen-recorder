import type { PluginListenerHandle } from '@capacitor/core';

/**
 * Result of {@link ScreenRecorderPlugin.stop}.
 *
 * @since 9.1.0
 */
export interface ScreenRecorderStopResult {
  /**
   * Local URI of the saved recording, ready to read or upload.
   *
   * On Android API 33 and newer, a successfully published recording uses a
   * `content://` MediaStore URI. When publication fails, the plugin returns a
   * `file://` URI to the app-local copy instead. Older Android versions and
   * iOS use `file://` when a path is available.
   *
   * On iOS the file stays on disk after `stop()` resolves, so your app owns it
   * and should delete it when finished.
   *
   * Empty string when no recording was active or the file path could not be resolved.
   *
   * @since 9.1.0
   */
  url: string;
}

/**
 * Payload for the `onStopped` event.
 *
 * Fired when a recording ends without {@link ScreenRecorderPlugin.stop} being
 * called: the user stopped capture from the system UI (Android "Stop sharing"),
 * the recorder hit a limit (max duration or max file size), or the system
 * interrupted capture (iOS, for example an incoming call).
 *
 * @since 8.4.0
 */
export interface ScreenRecorderStoppedEvent {
  /**
   * Local URI of the finished recording.
   *
   * On Android API 33 and newer, a successfully published recording uses a
   * `content://` MediaStore URI. When publication fails, the plugin may return
   * a `file://` URI to the app-local copy instead. Older Android versions and
   * iOS use `file://` when a path is available.
   *
   * Empty string when the file path could not be resolved.
   *
   * @since 8.4.0
   */
  url: string;

  /**
   * Error message when the recording ended with a failure.
   *
   * @since 8.4.0
   */
  error?: string;
}

/**
 * Supported video container formats for screen recordings.
 *
 * @since 8.3.0
 */
export type ScreenRecorderVideoFormat = 'mp4' | 'mov';

/**
 * Whether the system is currently recording or mirroring the device screen.
 *
 * @since 9.2.0
 */
export interface ScreenCaptureState {
  /**
   * `true` when OS-level screen capture is active. On iOS this covers ReplayKit,
   * the system recorder and mirroring. On Android 15+ it is `true` while this
   * app's windows are visible in a screen recording that the OS detects.
   * Android may not report mirroring tools such as scrcpy, so do not use this
   * as the only protection for sensitive content.
   *
   * @since 9.2.0
   */
  isCaptured: boolean;
}

/**
 * Payload for the `captureStateChanged` event.
 *
 * @since 9.2.0
 */
export interface ScreenCaptureStateChangeEvent {
  /**
   * @since 9.2.0
   */
  isCaptured: boolean;
}

/**
 * Options for {@link ScreenRecorderPlugin.start}.
 *
 * @since 8.3.0
 */
export interface StartRecordingOptions {
  /**
   * Whether to record audio along with the screen video.
   *
   * @default false
   * @since 1.0.0
   */
  recordAudio?: boolean;

  /**
   * Video container format for the saved recording.
   *
   * Accepts `mp4`, `mov`, or MIME types `video/mp4` and `video/quicktime`.
   * iOS supports both `mp4` and `mov`. Android records MPEG-4 (`.mp4`) regardless of this value.
   *
   * @default 'mp4'
   * @since 8.3.0
   * @example 'mov'
   */
  format?: ScreenRecorderVideoFormat | 'video/mp4' | 'video/quicktime';

  /**
   * Whether to save the recording to the device photo library when {@link ScreenRecorderPlugin.stop} is called.
   * When `false`, the recording is not added to Photos and the file stays in the app
   * Documents directory; use the `url` returned by {@link ScreenRecorderPlugin.stop}.
   *
   * iOS only. Android always publishes finished recordings to the media store.
   *
   * @default true
   * @since 9.0.1
   */
  saveToCameraRoll?: boolean;
}

/**
 * Capacitor Screen Recorder Plugin for recording the device screen.
 * Allows you to capture video recordings of the screen with optional audio.
 *
 * @since 1.0.0
 */
export interface ScreenRecorderPlugin {
  /**
   * Start recording the device screen.
   *
   * Initiates screen recording with optional audio capture. The user will be
   * prompted to grant screen recording permissions if not already granted.
   * On iOS, the system recording UI will be displayed. On Android, the recording
   * starts immediately after permission is granted.
   *
   * @param options - Recording configuration options
   * @param options.recordAudio - Whether to record audio along with the screen video. Defaults to false.
   * @param options.format - Video container format for the saved recording. Defaults to `mp4`.
   * @param options.saveToCameraRoll - Save to Photos on stop (iOS). Defaults to true.
   * @returns Promise that resolves when recording starts
   * @throws Error if recording fails to start or permissions are denied
   * @since 1.0.0
   * @example
   * ```typescript
   * // Start recording without audio
   * await ScreenRecorder.start();
   *
   * // Start recording with audio
   * await ScreenRecorder.start({ recordAudio: true });
   *
   * // Start recording as MOV on iOS
   * await ScreenRecorder.start({ format: 'mov' });
   * ```
   */
  start(options?: StartRecordingOptions): Promise<void>;

  /**
   * Stop the current screen recording.
   *
   * Stops the active screen recording and saves the video to the device's
   * camera roll or gallery. On iOS, the system will show a preview of the
   * recording. On Android, the video is saved directly to the gallery.
   *
   * Resolves with the URI of the saved file so you can process or upload it
   * without asking the user to pick it again.
   *
   * @returns Promise that resolves with the local recording URI once the video is saved
   * @throws Error if stopping the recording fails
   * @since 1.0.0
   * @example
   * ```typescript
   * const { url } = await ScreenRecorder.stop();
   * if (url) {
   *   await uploadRecording(url);
   * }
   * ```
   */
  stop(): Promise<ScreenRecorderStopResult>;

  /**
   * Listen for recordings that ended without {@link stop} being called.
   *
   * @param eventName - `onStopped`
   * @param listenerFunc - Called with a `ScreenRecorderStoppedEvent`
   * (`url` and optional `error`) when the recording ended outside `stop()`.
   * @since 8.4.0
   */
  addListener(
    eventName: 'onStopped',
    listenerFunc: (event: ScreenRecorderStoppedEvent) => void,
  ): Promise<PluginListenerHandle>;

  /**
   * Read whether the OS is currently capturing the device screen.
   *
   * iOS uses `UIScreen.isCaptured`. Android 15+ (API 35) uses
   * `WindowManager` screen recording callbacks and needs the
   * `DETECT_SCREEN_RECORDING` permission, which this plugin declares.
   * Older Android returns `false`.
   *
   * @since 9.2.0
   */
  getCaptureState(): Promise<ScreenCaptureState>;

  /**
   * Listen for changes to the OS screen capture state, for example when a
   * recording or mirroring starts or stops, or when this app's windows become
   * visible or hidden in an ongoing recording (Android 15+).
   *
   * Emitted on iOS and Android 15+ only. The web implementation never emits
   * this event, and Android 14 and older never report capture.
   *
   * @param eventName - `captureStateChanged`
   * @param listenerFunc - Called with a `ScreenCaptureStateChangeEvent` whenever `isCaptured` changes.
   * @since 9.2.0
   */
  addListener(
    eventName: 'captureStateChanged',
    listenerFunc: (event: ScreenCaptureStateChangeEvent) => void,
  ): Promise<PluginListenerHandle>;

  /**
   * Remove all listeners registered with {@link addListener}.
   *
   * @since 8.4.0
   */
  removeAllListeners(): Promise<void>;

  /**
   * Get the native Capacitor plugin version.
   *
   * @returns Promise that resolves with the plugin version
   * @throws Error if getting the version fails
   * @since 1.0.0
   * @example
   * ```typescript
   * const { version } = await ScreenRecorder.getPluginVersion();
   * console.log('Plugin version:', version);
   * ```
   */
  getPluginVersion(): Promise<{ version: string }>;
}
