package app.carryone;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.ContentValues;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.database.Cursor;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.provider.CallLog;
import android.telecom.TelecomManager;
import android.util.Log;

import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class SyncForegroundService extends Service implements FirebaseClient.Listener {
    public static final String ACTION_SMS_RECEIVED = "app.carryone.ACTION_SMS_RECEIVED";
    public static final String ACTION_CALL_EVENT = "app.carryone.ACTION_CALL_EVENT";
    public static final String ACTION_SYNC_NOW = "app.carryone.ACTION_SYNC_NOW";
    public static final String ACTION_SYNC_ALLOWED_APPS = "app.carryone.ACTION_SYNC_ALLOWED_APPS";
    public static final String ACTION_NOTIFICATION_EVENT = "app.carryone.ACTION_NOTIFICATION_EVENT";

    private static final String TAG = "CarryOne";
    private static final String CHANNEL_ID = "cloud_sync_service";
    private static final int NOTIFICATION_ID = 101;

    public interface StatusListener {
        void onStatusUpdated();
    }

    private static volatile boolean sConnected = false;
    private static volatile String sStatusText = "Starting Firebase sync...";
    private static volatile long sLastSyncMs = 0L;
    private static volatile StatusListener sStatusListener;

    private FirebaseClient firebaseClient;
    private SmsSender smsSender;
    private CallLogObserver callLogObserver;
    private ExecutorService ioExecutor;
    private final Map<String, String> activeMissedCalls = new ConcurrentHashMap<>();
    private volatile String activePhoneCallId = null;
    private volatile long activePhoneCallTsMs = 0L;

    public static boolean isCloudConnected() {
        return sConnected;
    }

    public static String getStatusText() {
        return sStatusText;
    }

    public static long getLastSyncMs() {
        return sLastSyncMs;
    }

    public static void setStatusListener(StatusListener listener) {
        sStatusListener = listener;
    }

    @Override
    public void onCreate() {
        super.onCreate();
        createNotificationChannel();
        startForeground(
                NOTIFICATION_ID,
                buildNotification(sStatusText),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
        );

        ioExecutor = Executors.newSingleThreadExecutor();
        firebaseClient = new FirebaseClient(this, this);

        smsSender = new SmsSender(this, (cmdId, ok, error) -> ioExecutor.execute(() -> {
            firebaseClient.patchCommandStatus(cmdId, ok ? "done" : "failed", error != null ? error : "");
            if (ok) {
                try {
                    Thread.sleep(800L);
                    List<SimDirectory.SimEntry> sims = SimDirectory.listActiveSims(this);
                    JSONObject recent = SmsHistoryReader.readRecentSmsMap(this, sims, 5);
                    firebaseClient.patchMessages(recent);
                } catch (Exception ignored) {
                }
            }
        }));

        SyncNotificationListener.setEventCallback(new SyncNotificationListener.EventCallback() {
            @Override
            public void onNotificationForwarded(String notifId, JSONObject payload) {
                ioExecutor.execute(() -> firebaseClient.putNotification(notifId, payload));
            }

            @Override
            public void onNotificationRemovedByAndroid(String notifId) {
                ioExecutor.execute(() -> firebaseClient.patchNotificationDismissed(notifId, "android"));
            }

            @Override
            public void onMissedCallRemovedByAndroid(String numberHint) {
                ioExecutor.execute(() -> markMatchingMissedCallsDismissedByAndroid(numberHint));
            }
        });

        firebaseClient.start();

        Handler mainHandler = new Handler(Looper.getMainLooper());
        callLogObserver = new CallLogObserver(this, mainHandler, (callId, callJson) -> ioExecutor.execute(() -> {
            trackMissedCallIfNeeded(callId, callJson);
            firebaseClient.putCall(callId, callJson);
            String phoneId = activePhoneCallId;
            if (phoneId != null && Math.abs(callJson.optLong("timestampMs", 0L) - activePhoneCallTsMs) < 180_000L) {
                activePhoneCallId = null;
                firebaseClient.deleteCall(phoneId);
            }
        }));
        try {
            getContentResolver().registerContentObserver(CallLog.Calls.CONTENT_URI, true, callLogObserver);
        } catch (Exception e) {
            Log.w(TAG, "CallLog observer skipped: " + e.getClass().getSimpleName());
        }
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null) {
            String action = intent.getAction();
            if (ACTION_SMS_RECEIVED.equals(action)) {
                handleIncomingSmsIntent(intent);
            } else if (ACTION_CALL_EVENT.equals(action)) {
                handleCallEventIntent(intent);
            } else if (ACTION_SYNC_NOW.equals(action)) {
                pushAllSync(100, 50);
            } else if (ACTION_SYNC_ALLOWED_APPS.equals(action)) {
                pushAllowedAppsAndRescan();
            } else if (ACTION_NOTIFICATION_EVENT.equals(action)) {
                String notifId = intent.getStringExtra("notif_id");
                String raw = intent.getStringExtra("payload");
                if (notifId != null && raw != null) {
                    ioExecutor.execute(() -> {
                        try {
                            firebaseClient.putNotification(notifId, new JSONObject(raw));
                        } catch (Exception ignored) {
                        }
                    });
                }
            }
        }
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        SyncNotificationListener.setEventCallback(null);
        if (callLogObserver != null) {
            try {
                getContentResolver().unregisterContentObserver(callLogObserver);
            } catch (Exception ignored) {
            }
        }
        if (smsSender != null) {
            smsSender.unregister();
        }
        if (firebaseClient != null) {
            firebaseClient.stop();
        }
        if (ioExecutor != null) {
            ioExecutor.shutdownNow();
        }
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public void onConnectionChanged(boolean connected, String detail) {
        sConnected = connected;
        sStatusText = detail;
        NotificationManager nm = getSystemService(NotificationManager.class);
        if (nm != null) {
            nm.notify(NOTIFICATION_ID, buildNotification(detail));
        }
        notifyUi();
        if (connected) {
            pushAllSync(100, 50);
        }
    }

    @Override
    public void onSyncHistoryRequested(String cmdId, int smsLimit, int callLimit) {
        ioExecutor.execute(() -> {
            syncDeviceAndHistory(smsLimit, callLimit);
            firebaseClient.patchCommandStatus(cmdId, "done", "");
        });
    }

    @Override
    public void onSendSmsRequested(String cmdId, int subId, String to, String body) {
        ioExecutor.execute(() -> smsSender.send(cmdId, subId, to, body));
    }

    @Override
    public void onDismissNotificationRequested(String cmdId, String notifId, String sbnKey, boolean invokeMarkRead) {
        ioExecutor.execute(() -> {
            String err = SyncNotificationListener.dismissFromRemote(sbnKey, invokeMarkRead);
            String effectiveId = (notifId != null && !notifId.isEmpty())
                    ? notifId
                    : NotificationId.fromSbnKey(sbnKey);
            if (err == null) {
                if (!effectiveId.isEmpty()) {
                    firebaseClient.patchNotificationDismissed(effectiveId, "ios");
                }
                firebaseClient.patchCommandStatus(cmdId, "done", "");
            } else {
                firebaseClient.patchCommandStatus(cmdId, "failed", err);
            }
        });
    }

    @Override
    public void onDismissCallRequested(String cmdId, String callId, String number) {
        ioExecutor.execute(() -> {
            String err = SyncNotificationListener.dismissCallNotificationFromRemote(number);
            markCallLogRead(callId, number);
            if (callId != null && !callId.isEmpty()) {
                activeMissedCalls.remove(callId);
                firebaseClient.patchCallDismissed(callId, "ios");
            }
            if (err == null) {
                firebaseClient.patchCommandStatus(cmdId, "done", "");
            } else {
                firebaseClient.patchCommandStatus(cmdId, "failed", err);
            }
        });
    }

    @Override
    @SuppressWarnings("deprecation")
    public void onRejectCallRequested(String cmdId, String callId) {
        ioExecutor.execute(() -> {
            if (checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) != PackageManager.PERMISSION_GRANTED) {
                firebaseClient.patchCommandStatus(cmdId, "failed", "missing ANSWER_PHONE_CALLS permission");
                return;
            }
            TelecomManager tm = getSystemService(TelecomManager.class);
            if (tm == null) {
                firebaseClient.patchCommandStatus(cmdId, "failed", "TelecomManager unavailable");
                return;
            }
            try {
                boolean ended = tm.endCall();
                if (callId != null && !callId.isEmpty()) {
                    firebaseClient.patchCallRejected(callId, "ios");
                }
                firebaseClient.patchCommandStatus(cmdId, "done", ended ? "" : "no active ringing call");
            } catch (Exception e) {
                firebaseClient.patchCommandStatus(cmdId, "failed", e.getClass().getSimpleName());
            }
        });
    }

    @Override
    public void onSetAllowedAppRequested(String cmdId, String packageName, String appName, boolean enabled) {
        ioExecutor.execute(() -> {
            AllowedAppsStore.setAllowed(this, packageName, appName, enabled);
            firebaseClient.putAllowedApps(AllowedAppsStore.toFirebaseJson(this));
            if (enabled) {
                SyncNotificationListener.syncActiveNotifications();
            }
            firebaseClient.patchCommandStatus(cmdId, "done", "");
            notifyUi();
        });
    }

    @Override
    public void onReloadAllowedAppsRequested(String cmdId) {
        ioExecutor.execute(() -> {
            JSONObject remote = firebaseClient.fetchAllowedApps();
            if (remote != null) {
                AllowedAppsStore.applyRemoteJson(this, remote);
            } else {
                AllowedAppsStore.applyRemoteJson(this, new JSONObject());
            }
            SyncNotificationListener.syncActiveNotifications();
            firebaseClient.patchCommandStatus(cmdId, "done", "");
            notifyUi();
        });
    }

    private void pushAllSync(int smsLimit, int callLimit) {
        ioExecutor.execute(() -> syncDeviceAndHistory(smsLimit, callLimit));
    }

    private void pushAllowedAppsAndRescan() {
        ioExecutor.execute(() -> {
            firebaseClient.putAllowedApps(AllowedAppsStore.toFirebaseJson(this));
            SyncNotificationListener.syncActiveNotifications();
            notifyUi();
        });
    }

    private void syncDeviceAndHistory(int smsLimit, int callLimit) {
        try {
            firebaseClient.putDeviceStatusNow();

            JSONObject remoteApps = firebaseClient.fetchAllowedApps();
            if (remoteApps != null && remoteApps.length() > 0) {
                AllowedAppsStore.applyRemoteJson(this, remoteApps);
            } else if (AllowedAppsStore.getEnabledCount(this) > 0) {
                firebaseClient.putAllowedApps(AllowedAppsStore.toFirebaseJson(this));
            }

            List<SimDirectory.SimEntry> sims = SimDirectory.listActiveSims(this);
            JSONObject messages = SmsHistoryReader.readRecentSmsMap(this, sims, smsLimit);
            JSONObject calls = SmsHistoryReader.readRecentCallsMap(this, sims, callLimit);

            refreshTrackedMissedCalls(calls);
            firebaseClient.patchMessages(messages);
            firebaseClient.patchCalls(calls);
            SyncNotificationListener.syncActiveNotifications();

            firebaseClient.pruneCollection("messages", "timestampMs", 200);
            firebaseClient.pruneCollection("calls", "timestampMs", 100);
            firebaseClient.pruneCollection("notifications", "postTimeMs", 100);

            sLastSyncMs = System.currentTimeMillis();
            notifyUi();
        } catch (Exception e) {
            Log.w(TAG, "sync error: " + e.getClass().getSimpleName());
        }
    }

    private void handleIncomingSmsIntent(Intent intent) {
        String address = intent.getStringExtra("address");
        String body = intent.getStringExtra("body");
        int subId = intent.getIntExtra("sub_id", -1);
        long ts = intent.getLongExtra("timestamp_ms", System.currentTimeMillis());
        if (address == null || body == null) {
            return;
        }
        ioExecutor.execute(() -> {
            try {
                List<SimDirectory.SimEntry> sims = SimDirectory.listActiveSims(this);
                SimDirectory.SimEntry sim = SimDirectory.resolveBySubId(sims, subId);
                String contactName = ContactLookup.lookupDisplayName(this, address);
                String otp = OtpDetector.extract(body);
                String msgId = NotificationId.liveMessageKey(ts, address, body);

                JSONObject sms = new JSONObject();
                sms.put("androidId", 0);
                sms.put("subId", sim.subId);
                sms.put("slotIndex", sim.slotIndex);
                sms.put("carrier", sim.carrier);
                sms.put("address", address);
                sms.put("contactName", contactName != null ? contactName : "");
                sms.put("body", body);
                sms.put("otpCode", otp != null ? otp : "");
                sms.put("timestampMs", ts);
                sms.put("direction", "incoming");
                sms.put("read", false);

                firebaseClient.putMessage(msgId, sms);
                sLastSyncMs = System.currentTimeMillis();
                notifyUi();
            } catch (Exception ignored) {
            }
        });
    }

    private void handleCallEventIntent(Intent intent) {
        String callId = intent.getStringExtra("call_id");
        String state = intent.getStringExtra("state");
        String number = intent.getStringExtra("number");
        int subId = intent.getIntExtra("sub_id", -1);
        long ts = intent.getLongExtra("timestamp_ms", System.currentTimeMillis());
        long duration = intent.getLongExtra("duration_sec", 0L);
        if (callId == null || state == null) {
            return;
        }
        if (callId.startsWith("phone_")) {
            activePhoneCallId = callId;
            activePhoneCallTsMs = ts;
        }
        ioExecutor.execute(() -> {
            try {
                List<SimDirectory.SimEntry> sims = SimDirectory.listActiveSims(this);
                SimDirectory.SimEntry sim = SimDirectory.resolveBySubId(sims, subId);
                String cleanNumber = number != null ? number.trim() : "";
                String contactName = ContactLookup.lookupDisplayName(this, cleanNumber);

                JSONObject call = new JSONObject();
                call.put("callId", callId);
                call.put("subId", sim.subId);
                call.put("slotIndex", sim.slotIndex);
                call.put("carrier", sim.carrier);
                call.put("number", cleanNumber);
                call.put("contactName", contactName != null ? contactName : "");
                call.put("state", state);
                call.put("timestampMs", ts);
                call.put("durationSec", duration);
                call.put("dismissed", false);
                call.put("dismissedBy", "");

                firebaseClient.putCall(callId, call);
                sLastSyncMs = System.currentTimeMillis();
                notifyUi();
            } catch (Exception ignored) {
            }
        });
    }

    private void refreshTrackedMissedCalls(JSONObject callsMap) {
        activeMissedCalls.clear();
        if (callsMap == null) {
            return;
        }
        Iterator<String> keys = callsMap.keys();
        while (keys.hasNext()) {
            String cid = keys.next();
            JSONObject callJson = callsMap.optJSONObject(cid);
            if (callJson != null) {
                trackMissedCallIfNeeded(cid, callJson);
            }
        }
    }

    private void trackMissedCallIfNeeded(String callId, JSONObject callJson) {
        if (callId == null || callJson == null) {
            return;
        }
        String state = callJson.optString("state", "");
        boolean dismissed = callJson.optBoolean("dismissed", false);
        if ("missed".equals(state) && !dismissed) {
            activeMissedCalls.put(callId, normalizeLast10(callJson.optString("number", "")));
        } else {
            activeMissedCalls.remove(callId);
        }
    }

    private void markMatchingMissedCallsDismissedByAndroid(String numberHint) {
        String hintDigits = normalizeLast10(numberHint);
        List<String> matchedIds = new ArrayList<>();
        for (Map.Entry<String, String> entry : activeMissedCalls.entrySet()) {
            if (hintDigits.isEmpty() || hintDigits.equals(entry.getValue())) {
                matchedIds.add(entry.getKey());
            }
        }
        for (String cid : matchedIds) {
            activeMissedCalls.remove(cid);
            firebaseClient.patchCallDismissed(cid, "android");
        }
    }

    private void markCallLogRead(String callId, String number) {
        if (checkSelfPermission(Manifest.permission.WRITE_CALL_LOG) != PackageManager.PERMISSION_GRANTED) {
            return;
        }
        ContentValues cv = new ContentValues();
        cv.put(CallLog.Calls.IS_READ, 1);
        cv.put(CallLog.Calls.NEW, 0);
        try {
            if (callId != null && callId.startsWith("log_")) {
                long rowId = Long.parseLong(callId.substring(4));
                if (rowId > 0L) {
                    getContentResolver().update(
                            CallLog.Calls.CONTENT_URI,
                            cv,
                            CallLog.Calls._ID + " = ?",
                            new String[]{String.valueOf(rowId)}
                    );
                }
            }
            String targetDigits = normalizeLast10(number);
            if (!targetDigits.isEmpty()) {
                List<String> rowIds = new ArrayList<>();
                try (Cursor c = getContentResolver().query(
                        CallLog.Calls.CONTENT_URI,
                        new String[]{CallLog.Calls._ID, CallLog.Calls.NUMBER},
                        CallLog.Calls.TYPE + " = ? AND (" + CallLog.Calls.IS_READ + " = 0 OR " + CallLog.Calls.NEW + " = 1)",
                        new String[]{String.valueOf(CallLog.Calls.MISSED_TYPE)},
                        null
                )) {
                    if (c != null) {
                        while (c.moveToNext()) {
                            long rid = c.getLong(0);
                            String num = c.getString(1);
                            if (targetDigits.equals(normalizeLast10(num))) {
                                rowIds.add(String.valueOf(rid));
                            }
                        }
                    }
                }
                for (String rid : rowIds) {
                    getContentResolver().update(
                            CallLog.Calls.CONTENT_URI,
                            cv,
                            CallLog.Calls._ID + " = ?",
                            new String[]{rid}
                    );
                }
            }
        } catch (Exception e) {
            Log.w(TAG, "markCallLogRead skipped: " + e.getClass().getSimpleName());
        }
    }

    private static String normalizeLast10(String raw) {
        if (raw == null || raw.isEmpty()) {
            return "";
        }
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < raw.length(); i++) {
            char c = raw.charAt(i);
            if (c >= '0' && c <= '9') {
                sb.append(c);
            }
        }
        if (sb.length() < 7) {
            return "";
        }
        return sb.length() > 10 ? sb.substring(sb.length() - 10) : sb.toString();
    }

    private void notifyUi() {
        StatusListener listener = sStatusListener;
        if (listener != null) {
            new Handler(Looper.getMainLooper()).post(listener::onStatusUpdated);
        }
    }

    private void createNotificationChannel() {
        NotificationManager nm = getSystemService(NotificationManager.class);
        if (nm == null) {
            return;
        }
        NotificationChannel ch = new NotificationChannel(
                CHANNEL_ID,
                getString(R.string.channel_name),
                NotificationManager.IMPORTANCE_LOW
        );
        ch.setShowBadge(false);
        nm.createNotificationChannel(ch);
    }

    private Notification buildNotification(String detail) {
        Intent openIntent = new Intent(this, MainActivity.class);
        PendingIntent pi = PendingIntent.getActivity(
                this,
                0,
                openIntent,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT
        );
        return new Notification.Builder(this, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_sync)
                .setContentTitle(getString(R.string.app_name))
                .setContentText(detail)
                .setContentIntent(pi)
                .setOngoing(true)
                .build();
    }
}
