package com.ryanheise.just_audio;

import android.content.Context;
import androidx.annotation.NonNull;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngine.EngineLifecycleListener;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;

/**
 * JustAudioPlugin
 */
public class JustAudioPlugin implements FlutterPlugin {
    private MethodChannel channel;
    private MethodChannel dspChannel;
    private MainMethodCallHandler methodCallHandler;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        Context applicationContext = binding.getApplicationContext();
        BinaryMessenger messenger = binding.getBinaryMessenger();
        methodCallHandler = new MainMethodCallHandler(applicationContext, messenger);

        channel = new MethodChannel(messenger, "com.ryanheise.just_audio.methods");
        channel.setMethodCallHandler(methodCallHandler);
        // Sonda: settings of the sound chain (SondaDsp), shared by every player.
        dspChannel = new MethodChannel(messenger, "sonda/dsp");
        dspChannel.setMethodCallHandler(JustAudioPlugin::onDspCall);
        @SuppressWarnings("deprecation")
        FlutterEngine engine = binding.getFlutterEngine();
        engine.addEngineLifecycleListener(new EngineLifecycleListener() {
            @Override
            public void onPreEngineRestart() {
                methodCallHandler.dispose();
            }

            @Override
            public void onEngineWillDestroy() {
            }
        });
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        methodCallHandler.dispose();
        methodCallHandler = null;

        channel.setMethodCallHandler(null);
        dspChannel.setMethodCallHandler(null);
    }

    private static void onDspCall(MethodCall call, Result result) {
        if (!"update".equals(call.method)) {
            result.notImplemented();
            return;
        }
        try {
            Boolean eq = call.argument("eq");
            java.util.List<?> gains = call.argument("gains");
            double[] g = new double[5];
            if (gains != null) {
                for (int i = 0; i < 5 && i < gains.size(); i++) g[i] = ((Number) gains.get(i)).doubleValue();
            }
            Number preamp = call.argument("preampDb");
            Number realce = call.argument("realce");
            Number realceHz = call.argument("realceHz");
            float[] ir44 = call.argument("ir44");
            float[] ir48 = call.argument("ir48");
            Number taps44 = call.argument("taps44");
            Number taps48 = call.argument("taps48");
            SondaDsp.update(
                eq != null && eq,
                g,
                preamp == null ? 0 : preamp.doubleValue(),
                realce == null ? 0 : realce.doubleValue(),
                realceHz == null ? 16000 : realceHz.doubleValue(),
                split(ir44, taps44),
                split(ir48, taps48));
            result.success(null);
        } catch (Exception e) {
            result.error("dsp", e.toString(), null);
        }
    }

    /** One flat array of 4 filters (LL, LR, RL, RR) to [4][taps]. */
    private static float[][] split(float[] flat, Number taps) {
        if (flat == null || taps == null) return null;
        int n = taps.intValue();
        if (n <= 0 || flat.length < 4 * n) return null;
        float[][] out = new float[4][n];
        for (int f = 0; f < 4; f++) System.arraycopy(flat, f * n, out[f], 0, n);
        return out;
    }
}
