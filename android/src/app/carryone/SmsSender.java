package app.carryone;

import android.Manifest;
import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.telephony.SmsManager;

import java.util.ArrayList;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

public final class SmsSender {
    public interface Callback {
        void onResult(String requestId, boolean ok, String error);
    }

    private static final String ACTION_SMS_SENT = "app.carryone.SMS_SENT";
    private final Context context;
    private final Callback callback;
    private final Map<String, Integer> remainingParts = new ConcurrentHashMap<>();
    private final Map<String, Boolean> failedParts = new ConcurrentHashMap<>();
    private final BroadcastReceiver sentReceiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context ctx, Intent intent) {
            if (intent == null) {
                return;
            }
            String requestId = intent.getStringExtra("request_id");
            if (requestId == null) {
                return;
            }
            int code = getResultCode();
            if (code != Activity.RESULT_OK) {
                failedParts.put(requestId, Boolean.TRUE);
            }
            Integer rem = remainingParts.get(requestId);
            if (rem == null) {
                return;
            }
            int next = rem - 1;
            if (next <= 0 || code != Activity.RESULT_OK) {
                remainingParts.remove(requestId);
                boolean failed = Boolean.TRUE.equals(failedParts.remove(requestId)) || code != Activity.RESULT_OK;
                callback.onResult(
                        requestId,
                        !failed,
                        failed ? ("sms send failed (resultCode=" + code + ")") : null
                );
            } else {
                remainingParts.put(requestId, next);
            }
        }
    };

    public SmsSender(Context context, Callback callback) {
        this.context = context.getApplicationContext();
        this.callback = callback;
        IntentFilter filter = new IntentFilter(ACTION_SMS_SENT);
        this.context.registerReceiver(sentReceiver, filter, Context.RECEIVER_NOT_EXPORTED);
    }

    public void unregister() {
        try {
            context.unregisterReceiver(sentReceiver);
        } catch (Exception ignored) {
        }
    }

    public void send(String requestId, int subId, String to, String body) {
        if (context.checkSelfPermission(Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) {
            callback.onResult(requestId, false, "SEND_SMS permission not granted");
            return;
        }
        try {
            SmsManager rootManager = context.getSystemService(SmsManager.class);
            if (rootManager == null) {
                callback.onResult(requestId, false, "SmsManager unavailable");
                return;
            }
            SmsManager smsManager = subId > 0 ? rootManager.createForSubscriptionId(subId) : rootManager;
            ArrayList<String> parts = smsManager.divideMessage(body);
            if (parts == null || parts.isEmpty()) {
                callback.onResult(requestId, false, "empty sms body");
                return;
            }

            remainingParts.put(requestId, parts.size());
            failedParts.remove(requestId);

            if (parts.size() == 1) {
                PendingIntent pi = buildSentIntent(requestId, 0);
                smsManager.sendTextMessage(to, null, body, pi, null);
            } else {
                ArrayList<PendingIntent> pis = new ArrayList<>(parts.size());
                for (int i = 0; i < parts.size(); i++) {
                    pis.add(buildSentIntent(requestId, i));
                }
                smsManager.sendMultipartTextMessage(to, null, parts, pis, null);
            }
        } catch (Exception e) {
            remainingParts.remove(requestId);
            failedParts.remove(requestId);
            callback.onResult(requestId, false, e.getClass().getSimpleName() + ": " + e.getMessage());
        }
    }

    private PendingIntent buildSentIntent(String requestId, int partIndex) {
        Intent intent = new Intent(ACTION_SMS_SENT);
        intent.setPackage(context.getPackageName());
        intent.putExtra("request_id", requestId);
        int reqCode = (requestId + ":" + partIndex).hashCode();
        return PendingIntent.getBroadcast(
                context,
                reqCode,
                intent,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_ONE_SHOT
        );
    }
}
