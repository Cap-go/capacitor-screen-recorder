package ee.forgr.plugin.screenrecorder;

import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import dev.bmcreations.scrcast.config.Options;

@CapacitorPlugin(name = "ScreenRecorder")
public class ScreenRecorderPlugin extends Plugin {

    private final String pluginVersion = "9.1.0";

    private CapgoScrCast videoRecorder;
    private CapgoScrCast audioRecorder;
    private CapgoScrCast pendingRecorder = null;
    private CapgoScrCast activeRecorder = null;
    private ScreenCaptureDetector captureDetector;

    @Override
    public void load() {
        captureDetector = new ScreenCaptureDetector(getContext());
        captureDetector.start((captured) -> {
            final JSObject data = new JSObject();
            data.put("isCaptured", captured);
            notifyListeners("captureStateChanged", data);
            return kotlin.Unit.INSTANCE;
        });
        videoRecorder = CapgoScrCast.use(this.bridge.getActivity(), false);
        audioRecorder = CapgoScrCast.use(this.bridge.getActivity(), true);
        final Options options = new Options();
        videoRecorder.updateOptions(options);
        audioRecorder.updateOptions(options);

        final CapgoScrCast.ExternalStopListener externalStopListener = new CapgoScrCast.ExternalStopListener() {
            @Override
            public void onExternalStop(final String path, final String error) {
                activeRecorder = null;
                pendingRecorder = null;
                final JSObject ret = new JSObject();
                ret.put("url", RecordingUrl.toJavaScriptUrl(path));
                if (error != null) {
                    ret.put("error", error);
                }
                notifyListeners("onStopped", ret);
            }
        };
        videoRecorder.setExternalStopListener(externalStopListener);
        audioRecorder.setExternalStopListener(externalStopListener);
    }

    @PluginMethod
    public void start(final PluginCall call) {
        boolean keptAlive = false;
        CapgoScrCast startRecorder = null;
        try {
            final boolean recordAudio = call.getBoolean("recordAudio", false);
            final String format = call.getString("format");
            startRecorder = recordAudio ? audioRecorder : videoRecorder;
            final CapgoScrCast recorder = startRecorder;
            final Options configuredOptions = VideoFormatResolver.INSTANCE.applyTo(recorder.getOptions(), format);
            recorder.updateOptions(configuredOptions);
            recorder.updateVideoFormat(format);

            call.setKeepAlive(true);
            keptAlive = true;
            final boolean started = recorder.record(
                new CapgoScrCast.StartListener() {
                    @Override
                    public void onStarted() {
                        if (pendingRecorder == recorder) {
                            pendingRecorder = null;
                        }
                        activeRecorder = recorder;
                        call.resolve();
                        call.release(bridge);
                    }

                    @Override
                    public void onFailed(final Throwable error) {
                        if (pendingRecorder == recorder) {
                            pendingRecorder = null;
                        }
                        if (activeRecorder == recorder) {
                            activeRecorder = null;
                        }
                        final Exception exception = error instanceof Exception ? (Exception) error : new Exception(error);
                        call.reject("Could not start screen recording", exception);
                        call.release(bridge);
                    }
                }
            );
            if (!started) {
                call.reject("Could not start screen recording", new IllegalStateException("A screen recording is already in progress"));
                call.release(bridge);
            } else {
                pendingRecorder = recorder;
            }
        } catch (final Exception e) {
            if (startRecorder != null && pendingRecorder == startRecorder) {
                pendingRecorder = null;
            }
            call.reject("Could not start screen recording", e);
            if (keptAlive) {
                call.release(bridge);
            }
        }
    }

    @PluginMethod
    public void stop(final PluginCall call) {
        boolean keptAlive = false;
        try {
            final CapgoScrCast recorder = activeRecorder != null ? activeRecorder : pendingRecorder;
            if (recorder == null) {
                final JSObject ret = new JSObject();
                ret.put("url", "");
                call.resolve(ret);
                return;
            }
            call.setKeepAlive(true);
            keptAlive = true;
            final boolean accepted = recorder.stopRecording(
                new CapgoScrCast.StopListener() {
                    @Override
                    public void onStopped(final String path) {
                        clearRecorder(recorder);
                        final JSObject ret = new JSObject();
                        ret.put("url", RecordingUrl.toJavaScriptUrl(path));
                        call.resolve(ret);
                        call.release(bridge);
                    }

                    @Override
                    public void onFailed(final Throwable error) {
                        clearRecorder(recorder);
                        final Exception exception = error instanceof Exception ? (Exception) error : new Exception(error);
                        call.reject("Could not stop screen recording", exception);
                        call.release(bridge);
                    }
                }
            );
            if (!accepted) {
                call.reject("Could not stop screen recording", new IllegalStateException("Stop already in progress"));
                call.release(bridge);
            }
        } catch (final Exception e) {
            call.reject("Could not stop screen recording", e);
            if (keptAlive) {
                call.release(bridge);
            }
        }
    }

    private void clearRecorder(final CapgoScrCast recorder) {
        if (activeRecorder == recorder) {
            activeRecorder = null;
        }
        if (pendingRecorder == recorder) {
            pendingRecorder = null;
        }
    }

    @Override
    protected void handleOnDestroy() {
        if (captureDetector != null) {
            captureDetector.stop();
        }
        super.handleOnDestroy();
    }

    @PluginMethod
    public void getCaptureState(final PluginCall call) {
        final JSObject ret = new JSObject();
        ret.put("isCaptured", captureDetector != null && captureDetector.isScreenCaptured());
        call.resolve(ret);
    }

    @PluginMethod
    public void getPluginVersion(final PluginCall call) {
        try {
            final JSObject ret = new JSObject();
            ret.put("version", this.pluginVersion);
            call.resolve(ret);
        } catch (final Exception e) {
            call.reject("Could not get plugin version", e);
        }
    }
}
