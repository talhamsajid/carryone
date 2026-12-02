package app.carryone;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.provider.Telephony;
import android.telephony.SmsMessage;
import android.telephony.SubscriptionManager;

import java.util.LinkedHashMap;
import java.util.Map;

public final class SmsReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null || !Telephony.Sms.Intents.SMS_RECEIVED_ACTION.equals(intent.getAction())) {
            return;
        }
        SmsMessage[] parts = Telephony.Sms.Intents.getMessagesFromIntent(intent);
        if (parts == null || parts.length == 0) {
            return;
        }

        int subId = intent.getIntExtra(
                "subscription",
                intent.getIntExtra(SubscriptionManager.EXTRA_SUBSCRIPTION_INDEX, -1)
        );
        if (subId <= 0) {
            subId = SubscriptionManager.getDefaultSmsSubscriptionId();
        }

        Map<String, StringBuilder> groupedBodies = new LinkedHashMap<>();
        Map<String, Long> groupedTimestamps = new LinkedHashMap<>();
        for (SmsMessage part : parts) {
            if (part == null) {
                continue;
            }
            String addr = part.getDisplayOriginatingAddress();
            if (addr == null || addr.trim().isEmpty()) {
                addr = part.getOriginatingAddress();
            }
            if (addr == null || addr.trim().isEmpty()) {
                continue;
            }
            addr = addr.trim();
            String text = part.getDisplayMessageBody();
            if (text == null) {
                text = part.getMessageBody();
            }
            if (text == null) {
                text = "";
            }
            groupedBodies.computeIfAbsent(addr, k -> new StringBuilder()).append(text);
            groupedTimestamps.putIfAbsent(addr, part.getTimestampMillis());
        }

        for (Map.Entry<String, StringBuilder> entry : groupedBodies.entrySet()) {
            String addr = entry.getKey();
            String body = entry.getValue().toString();
            long ts = groupedTimestamps.getOrDefault(addr, System.currentTimeMillis());

            Intent svc = new Intent(context, SyncForegroundService.class);
            svc.setAction(SyncForegroundService.ACTION_SMS_RECEIVED);
            svc.putExtra("address", addr);
            svc.putExtra("body", body);
            svc.putExtra("sub_id", subId);
            svc.putExtra("timestamp_ms", ts);
            context.startForegroundService(svc);
        }
    }
}
