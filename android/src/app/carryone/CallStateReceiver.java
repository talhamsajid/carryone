package app.carryone;

import android.Manifest;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.telephony.SubscriptionManager;
import android.telephony.TelephonyManager;

import java.util.List;

public final class CallStateReceiver extends BroadcastReceiver {
    private static String lastState = "";
    private static String activeCallId = null;
    private static String lastNumber = "";
    private static long ringStartMs = 0L;
    private static long offhookStartMs = 0L;
    private static long sessionSeq = 0L;

    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null || !TelephonyManager.ACTION_PHONE_STATE_CHANGED.equals(intent.getAction())) {
            return;
        }
        String rawState = intent.getStringExtra(TelephonyManager.EXTRA_STATE);
        if (rawState == null) {
            return;
        }
        if (TelephonyManager.EXTRA_STATE_RINGING.equals(rawState)
                && !intent.hasExtra(TelephonyManager.EXTRA_INCOMING_NUMBER)
                && context.checkSelfPermission(Manifest.permission.READ_CALL_LOG) == PackageManager.PERMISSION_GRANTED) {
            return;
        }
        String rawNumber = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER);
        String cleanNumber = rawNumber != null ? rawNumber.trim() : "";

        String emitCallId;
        String emitState;
        String emitNumber;
        long emitTimestampMs;
        long emitDurationSec = 0L;

        synchronized (CallStateReceiver.class) {
            long now = System.currentTimeMillis();
            if (TelephonyManager.EXTRA_STATE_RINGING.equals(rawState)) {
                if (activeCallId == null || !TelephonyManager.EXTRA_STATE_RINGING.equals(lastState)) {
                    sessionSeq += 1;
                    activeCallId = "phone_" + now + "_" + sessionSeq;
                    ringStartMs = now;
                    offhookStartMs = 0L;
                    lastNumber = cleanNumber;
                } else {
                    if (cleanNumber.isEmpty() || cleanNumber.equals(lastNumber)) {
                        return;
                    }
                    lastNumber = cleanNumber;
                }
                emitCallId = activeCallId;
                emitState = "ringing";
                emitNumber = lastNumber;
                emitTimestampMs = ringStartMs;
            } else if (TelephonyManager.EXTRA_STATE_OFFHOOK.equals(rawState)) {
                if (activeCallId == null) {
                    sessionSeq += 1;
                    activeCallId = "phone_" + now + "_" + sessionSeq;
                    ringStartMs = now;
                }
                if (offhookStartMs == 0L) {
                    offhookStartMs = now;
                }
                if (!cleanNumber.isEmpty()) {
                    lastNumber = cleanNumber;
                }
                emitCallId = activeCallId;
                emitState = "offhook";
                emitNumber = lastNumber;
                emitTimestampMs = ringStartMs > 0L ? ringStartMs : now;
            } else if (TelephonyManager.EXTRA_STATE_IDLE.equals(rawState)) {
                if (activeCallId == null) {
                    lastState = rawState;
                    return;
                }
                if (!cleanNumber.isEmpty() && lastNumber.isEmpty()) {
                    lastNumber = cleanNumber;
                }
                emitCallId = activeCallId;
                emitState = "idle";
                emitNumber = lastNumber;
                emitTimestampMs = ringStartMs > 0L ? ringStartMs : now;
                emitDurationSec = offhookStartMs > 0L ? Math.max(0L, (now - offhookStartMs) / 1000L) : 0L;
                activeCallId = null;
                lastNumber = "";
                ringStartMs = 0L;
                offhookStartMs = 0L;
            } else {
                return;
            }
            lastState = rawState;
        }

        int subId = resolveCallSubId(context, intent, emitState);
        Intent svc = new Intent(context, SyncForegroundService.class);
        svc.setAction(SyncForegroundService.ACTION_CALL_EVENT);
        svc.putExtra("call_id", emitCallId);
        svc.putExtra("state", emitState);
        svc.putExtra("number", emitNumber);
        svc.putExtra("sub_id", subId);
        svc.putExtra("timestamp_ms", emitTimestampMs);
        svc.putExtra("duration_sec", emitDurationSec);
        context.startForegroundService(svc);
    }

    @SuppressWarnings("deprecation")
    private static int resolveCallSubId(Context context, Intent intent, String emitState) {
        int subId = intent.getIntExtra("subscription",
                intent.getIntExtra(SubscriptionManager.EXTRA_SUBSCRIPTION_INDEX, -1));
        if (subId >= 0) {
            return subId;
        }
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED) {
            TelephonyManager tm = context.getSystemService(TelephonyManager.class);
            if (tm != null) {
                int targetState = "ringing".equals(emitState)
                        ? TelephonyManager.CALL_STATE_RINGING
                        : ("offhook".equals(emitState) ? TelephonyManager.CALL_STATE_OFFHOOK : -1);
                if (targetState >= 0) {
                    List<SimDirectory.SimEntry> sims = SimDirectory.listActiveSims(context);
                    for (SimDirectory.SimEntry sim : sims) {
                        try {
                            if (tm.createForSubscriptionId(sim.subId).getCallStateForSubscription() == targetState) {
                                return sim.subId;
                            }
                        } catch (Exception ignored) {
                        }
                    }
                }
            }
        }
        return SubscriptionManager.getDefaultVoiceSubscriptionId();
    }
}
