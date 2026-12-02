package app.carryone;

import android.app.Notification;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.service.notification.NotificationListenerService;
import android.service.notification.StatusBarNotification;
import android.util.Log;

import org.json.JSONObject;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.Iterator;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

public final class SyncNotificationListener extends NotificationListenerService {
    public interface EventCallback {
        void onNotificationForwarded(String notifId, JSONObject payload);
        void onNotificationRemovedByAndroid(String notifId);
        void onMissedCallRemovedByAndroid(String numberHint);
    }

    private static final String TAG = "CarryOne";
    private static volatile SyncNotificationListener sInstance;
    private static volatile EventCallback sCallback;

    private static final Map<String, Notification.Action> sMarkReadActions = new ConcurrentHashMap<>();
    private static final Map<String, Long> sRemoteDismissedKeys = new ConcurrentHashMap<>();
    private static final Set<String> sForwardedNotifIds = ConcurrentHashMap.newKeySet();

    public static void setEventCallback(EventCallback callback) {
        sCallback = callback;
    }

    public static boolean isListenerBound() {
        return sInstance != null;
    }

    public static void syncActiveNotifications() {
        SyncNotificationListener inst = sInstance;
        if (inst == null) {
            return;
        }
        try {
            StatusBarNotification[] active = inst.getActiveNotifications();
            if (active == null) {
                return;
            }
            for (StatusBarNotification sbn : active) {
                inst.processPosted(sbn);
            }
        } catch (Exception e) {
            Log.w(TAG, "active notif scan error: " + e.getClass().getSimpleName());
        }
    }

    public static String dismissFromRemote(String sbnKey, boolean invokeMarkRead) {
        SyncNotificationListener inst = sInstance;
        if (inst == null) {
            return "NotificationListener not connected";
        }
        if (sbnKey == null || sbnKey.isEmpty()) {
            return "missing sbnKey";
        }
        long now = System.currentTimeMillis();
        pruneRemoteDismissCache(now);
        sRemoteDismissedKeys.put(sbnKey, now);

        Notification.Action markAction = sMarkReadActions.remove(sbnKey);
        if (markAction == null && invokeMarkRead) {
            try {
                StatusBarNotification[] active = inst.getActiveNotifications();
                if (active != null) {
                    for (StatusBarNotification sbn : active) {
                        if (sbn != null && sbnKey.equals(sbn.getKey())) {
                            markAction = findMarkReadAction(sbn.getNotification());
                            break;
                        }
                    }
                }
            } catch (Exception ignored) {
            }
        }

        if (invokeMarkRead && markAction != null && markAction.actionIntent != null) {
            try {
                markAction.actionIntent.send();
            } catch (Exception e) {
                Log.w(TAG, "markRead pending intent skipped: " + e.getClass().getSimpleName());
            }
        }

        try {
            inst.cancelNotification(sbnKey);
        } catch (Exception e) {
            return "cancelNotification failed: " + e.getClass().getSimpleName();
        }
        sForwardedNotifIds.remove(NotificationId.fromSbnKey(sbnKey));
        return null;
    }

    public static String dismissCallNotificationFromRemote(String number) {
        SyncNotificationListener inst = sInstance;
        if (inst == null) {
            return "NotificationListener not connected";
        }
        try {
            StatusBarNotification[] active = inst.getActiveNotifications();
            if (active == null || active.length == 0) {
                return null;
            }
            long now = System.currentTimeMillis();
            pruneRemoteDismissCache(now);

            String targetDigits = normalizeLast10(number);
            List<StatusBarNotification> missedItems = new ArrayList<>();
            List<StatusBarNotification> missedSummaries = new ArrayList<>();

            for (StatusBarNotification sbn : active) {
                if (!isMissedCallNotification(sbn)) {
                    continue;
                }
                Notification n = sbn.getNotification();
                if ((n.flags & Notification.FLAG_GROUP_SUMMARY) != 0) {
                    missedSummaries.add(sbn);
                } else {
                    missedItems.add(sbn);
                }
            }

            List<StatusBarNotification> matched = new ArrayList<>();
            if (targetDigits.isEmpty()) {
                matched.addAll(missedItems);
            } else {
                for (StatusBarNotification sbn : missedItems) {
                    if (matchesCallerHint(sbn, targetDigits)) {
                        matched.add(sbn);
                    }
                }
            }

            Set<String> cancelledKeys = new HashSet<>();
            Set<String> affectedPkgs = new HashSet<>();
            for (StatusBarNotification sbn : matched) {
                String key = sbn.getKey();
                if (key == null || key.isEmpty()) {
                    continue;
                }
                sRemoteDismissedKeys.put(key, now);
                inst.cancelNotification(key);
                cancelledKeys.add(key);
                affectedPkgs.add(sbn.getPackageName());
            }

            for (String pkg : affectedPkgs) {
                boolean anyRemainingForPkg = false;
                for (StatusBarNotification sbn : missedItems) {
                    if (pkg.equals(sbn.getPackageName()) && !cancelledKeys.contains(sbn.getKey())) {
                        anyRemainingForPkg = true;
                        break;
                    }
                }
                if (!anyRemainingForPkg) {
                    for (StatusBarNotification sum : missedSummaries) {
                        if (pkg.equals(sum.getPackageName()) && sum.getKey() != null) {
                            sRemoteDismissedKeys.put(sum.getKey(), now);
                            inst.cancelNotification(sum.getKey());
                        }
                    }
                }
            }
            return null;
        } catch (Exception e) {
            return "dismiss call notif failed: " + e.getClass().getSimpleName();
        }
    }

    @Override
    public void onListenerConnected() {
        super.onListenerConnected();
        sInstance = this;
        syncActiveNotifications();
    }

    @Override
    public void onListenerDisconnected() {
        if (sInstance == this) {
            sInstance = null;
        }
        super.onListenerDisconnected();
    }

    @Override
    public void onNotificationPosted(StatusBarNotification sbn) {
        processPosted(sbn);
    }

    @Override
    public void onNotificationRemoved(StatusBarNotification sbn) {
        if (sbn == null) {
            return;
        }
        String sbnKey = sbn.getKey();
        if (sbnKey == null) {
            return;
        }
        sMarkReadActions.remove(sbnKey);

        long now = System.currentTimeMillis();
        pruneRemoteDismissCache(now);
        Long remoteTs = sRemoteDismissedKeys.remove(sbnKey);
        if (remoteTs != null && (now - remoteTs) <= 15_000L) {
            return;
        }

        String notifId = NotificationId.fromSbnKey(sbnKey);
        if (sForwardedNotifIds.remove(notifId)) {
            EventCallback cb = sCallback;
            if (cb != null) {
                cb.onNotificationRemovedByAndroid(notifId);
            }
        }

        Notification notif = sbn.getNotification();
        if (notif != null
                && isMissedCallNotification(sbn)
                && (notif.flags & Notification.FLAG_GROUP_SUMMARY) == 0) {
            EventCallback cb = sCallback;
            if (cb != null) {
                cb.onMissedCallRemovedByAndroid(extractCallerHint(sbn));
            }
        }
    }

    private void processPosted(StatusBarNotification sbn) {
        if (sbn == null || !sbn.isClearable()) {
            return;
        }
        String pkg = sbn.getPackageName();
        if (pkg == null || pkg.isEmpty() || getPackageName().equals(pkg)) {
            return;
        }
        Notification notif = sbn.getNotification();
        if (notif == null) {
            return;
        }
        if ((notif.flags & Notification.FLAG_ONGOING_EVENT) != 0
                || (notif.flags & Notification.FLAG_GROUP_SUMMARY) != 0) {
            return;
        }
        if (!AllowedAppsStore.isAllowed(this, pkg)) {
            return;
        }

        Bundle extras = notif.extras;
        String title = "";
        String text = "";
        if (extras != null) {
            CharSequence t = extras.getCharSequence(Notification.EXTRA_TITLE);
            if (t != null) {
                title = t.toString().trim();
            }
            CharSequence big = extras.getCharSequence(Notification.EXTRA_BIG_TEXT);
            CharSequence body = extras.getCharSequence(Notification.EXTRA_TEXT);
            if (big != null && !big.toString().trim().isEmpty()) {
                text = big.toString().trim();
            } else if (body != null && !body.toString().trim().isEmpty()) {
                text = body.toString().trim();
            } else {
                CharSequence[] lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES);
                if (lines != null && lines.length > 0) {
                    StringBuilder sb = new StringBuilder();
                    for (CharSequence line : lines) {
                        if (line != null && !line.toString().trim().isEmpty()) {
                            if (sb.length() > 0) {
                                sb.append('\n');
                            }
                            sb.append(line.toString().trim());
                        }
                    }
                    text = sb.toString();
                }
            }
        }
        if (title.isEmpty() && text.isEmpty()) {
            return;
        }

        String sbnKey = sbn.getKey();
        if (sbnKey == null || sbnKey.isEmpty()) {
            return;
        }
        String appName = resolveAppName(pkg);
        Notification.Action markAction = findMarkReadAction(notif);
        boolean hasMarkRead = markAction != null;
        if (hasMarkRead) {
            sMarkReadActions.put(sbnKey, markAction);
        } else {
            sMarkReadActions.remove(sbnKey);
        }

        String notifId = NotificationId.fromSbnKey(sbnKey);
        sForwardedNotifIds.add(notifId);

        try {
            JSONObject payload = new JSONObject();
            payload.put("notifId", notifId);
            payload.put("sbnKey", sbnKey);
            payload.put("packageName", pkg);
            payload.put("appName", appName);
            payload.put("title", title);
            payload.put("text", text);
            payload.put("postTimeMs", sbn.getPostTime());
            payload.put("dismissed", false);
            payload.put("dismissedBy", "");
            payload.put("hasMarkReadAction", hasMarkRead);

            EventCallback cb = sCallback;
            if (cb != null) {
                cb.onNotificationForwarded(notifId, payload);
            } else {
                Intent svc = new Intent(this, SyncForegroundService.class);
                svc.setAction(SyncForegroundService.ACTION_NOTIFICATION_EVENT);
                svc.putExtra("notif_id", notifId);
                svc.putExtra("payload", payload.toString());
                startForegroundService(svc);
            }
        } catch (Exception e) {
            Log.w(TAG, "notif serialize error: " + e.getClass().getSimpleName());
        }
    }

    private String resolveAppName(String pkg) {
        try {
            PackageManager pm = getPackageManager();
            ApplicationInfo ai = pm.getApplicationInfo(pkg, 0);
            CharSequence label = pm.getApplicationLabel(ai);
            if (label != null && !label.toString().trim().isEmpty()) {
                return label.toString().trim();
            }
        } catch (Exception ignored) {
        }
        return pkg;
    }

    private static Notification.Action findMarkReadAction(Notification notif) {
        if (notif == null || notif.actions == null) {
            return null;
        }
        for (Notification.Action action : notif.actions) {
            if (action == null) {
                continue;
            }
            if (action.getSemanticAction() == Notification.Action.SEMANTIC_ACTION_MARK_AS_READ) {
                return action;
            }
            if (action.title != null) {
                String lower = action.title.toString().trim().toLowerCase(Locale.US);
                if ("read".equals(lower) || lower.contains("mark as read") || lower.contains("mark read")) {
                    return action;
                }
            }
        }
        return null;
    }

    private static void pruneRemoteDismissCache(long now) {
        Iterator<Map.Entry<String, Long>> it = sRemoteDismissedKeys.entrySet().iterator();
        while (it.hasNext()) {
            Map.Entry<String, Long> e = it.next();
            if (now - e.getValue() > 15_000L) {
                it.remove();
            }
        }
    }

    private static boolean isMissedCallNotification(StatusBarNotification sbn) {
        if (sbn == null || !sbn.isClearable()) {
            return false;
        }
        Notification n = sbn.getNotification();
        if (n == null || (n.flags & Notification.FLAG_ONGOING_EVENT) != 0) {
            return false;
        }
        if (Notification.CATEGORY_MISSED_CALL.equals(n.category)) {
            return true;
        }
        String channelId = n.getChannelId();
        if (channelId != null) {
            String lowerCh = channelId.toLowerCase(Locale.US);
            if (lowerCh.contains("missed_call") || lowerCh.contains("missedcall")) {
                return true;
            }
        }
        String tag = sbn.getTag();
        if (tag != null && tag.toLowerCase(Locale.US).contains("missedcall")) {
            return true;
        }
        String pkg = sbn.getPackageName();
        return "com.google.android.dialer".equals(pkg)
                || "com.android.server.telecom".equals(pkg)
                || "com.android.dialer".equals(pkg)
                || "com.oplus.dialer".equals(pkg);
    }

    private static String extractCallerHint(StatusBarNotification sbn) {
        Notification n = sbn.getNotification();
        if (n == null) {
            return "";
        }
        String sc = n.getShortcutId();
        if (sc != null && !sc.isEmpty()) {
            String digits = normalizeLast10(sc);
            if (!digits.isEmpty()) {
                return digits;
            }
        }
        Bundle extras = n.extras;
        if (extras != null) {
            CharSequence t = extras.getCharSequence(Notification.EXTRA_TITLE);
            CharSequence b = extras.getCharSequence(Notification.EXTRA_TEXT);
            String combined = ((t != null ? t.toString() : "") + " " + (b != null ? b.toString() : "")).trim();
            String digits = normalizeLast10(combined);
            if (!digits.isEmpty()) {
                return digits;
            }
        }
        return "";
    }

    private static boolean matchesCallerHint(StatusBarNotification sbn, String targetDigits) {
        if (targetDigits == null || targetDigits.isEmpty()) {
            return false;
        }
        Notification n = sbn.getNotification();
        if (n == null) {
            return false;
        }
        String scDigits = normalizeLast10(n.getShortcutId());
        if (!scDigits.isEmpty() && (scDigits.equals(targetDigits)
                || scDigits.endsWith(targetDigits) || targetDigits.endsWith(scDigits))) {
            return true;
        }
        Bundle extras = n.extras;
        if (extras != null) {
            CharSequence t = extras.getCharSequence(Notification.EXTRA_TITLE);
            CharSequence b = extras.getCharSequence(Notification.EXTRA_TEXT);
            String tDigits = normalizeLast10(t != null ? t.toString() : "");
            String bDigits = normalizeLast10(b != null ? b.toString() : "");
            if ((!tDigits.isEmpty() && (tDigits.endsWith(targetDigits) || targetDigits.endsWith(tDigits)))
                    || (!bDigits.isEmpty() && (bDigits.endsWith(targetDigits) || targetDigits.endsWith(bDigits)))) {
                return true;
            }
        }
        return false;
    }

    private static String normalizeLast10(String raw) {
        if (raw == null || raw.isEmpty()) {
            return "";
        }
        StringBuilder digits = new StringBuilder();
        for (int i = 0; i < raw.length(); i++) {
            char c = raw.charAt(i);
            if (c >= '0' && c <= '9') {
                digits.append(c);
            }
        }
        if (digits.length() < 7) {
            return "";
        }
        if (digits.length() > 10) {
            return digits.substring(digits.length() - 10);
        }
        return digits.toString();
    }
}
