package app.carryone;

import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.os.BatteryManager;
import android.util.Log;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import javax.net.ssl.HttpsURLConnection;

public final class FirebaseClient {
    public interface Listener {
        void onConnectionChanged(boolean connected, String detail);
        void onSyncHistoryRequested(String cmdId, int smsLimit, int callLimit);
        void onSendSmsRequested(String cmdId, int subId, String to, String body);
        void onDismissNotificationRequested(String cmdId, String notifId, String sbnKey, boolean invokeMarkRead);
        void onDismissCallRequested(String cmdId, String callId, String number);
        void onRejectCallRequested(String cmdId, String callId);
        void onSetAllowedAppRequested(String cmdId, String packageName, String appName, boolean enabled);
        void onReloadAllowedAppsRequested(String cmdId);
    }

    private static final String TAG = "CarryOne";
    private static final String SMS_CMD_PREFS = "executed_sms_cmds";
    private static final long STALE_COMMAND_MS = 86_400_000L;

    private final Context context;
    private final Listener listener;
    private final Object tokenLock = new Object();
    private final Set<String> inFlightCmds = ConcurrentHashMap.newKeySet();
    private final ExecutorService heartbeatExecutor = Executors.newSingleThreadExecutor();

    private volatile boolean running = false;
    private volatile boolean connected = false;
    private Thread sseThread;
    private Thread heartbeatThread;
    private volatile HttpsURLConnection activeSseConn;

    private TokenStore.FirebaseConfig cachedConfig;
    private String idToken;
    private long tokenExpiresAtMs = 0L;

    public FirebaseClient(Context context, Listener listener) {
        this.context = context.getApplicationContext();
        this.listener = listener;
    }

    public synchronized void start() {
        if (running) {
            return;
        }
        running = true;
        sseThread = new Thread(this::runSseLoop, "firebase-sse-loop");
        sseThread.start();
        heartbeatThread = new Thread(this::runHeartbeatLoop, "firebase-heartbeat-loop");
        heartbeatThread.start();
    }

    public synchronized void stop() {
        running = false;
        HttpsURLConnection conn = activeSseConn;
        if (conn != null) {
            try {
                conn.disconnect();
            } catch (Exception ignored) {
            }
        }
        if (sseThread != null) {
            sseThread.interrupt();
        }
        if (heartbeatThread != null) {
            heartbeatThread.interrupt();
        }
        heartbeatExecutor.shutdownNow();
    }

    public boolean isConnected() {
        return connected;
    }

    public void enqueueHeartbeatAsync() {
        if (!running) {
            return;
        }
        try {
            heartbeatExecutor.execute(this::putDeviceStatusNow);
        } catch (Exception ignored) {
        }
    }

    public void putDeviceStatusNow() {
        TokenStore.FirebaseConfig cfg = getConfig();
        if (cfg == null) {
            return;
        }
        try {
            JSONObject dev = new JSONObject();
            dev.put("online", true);
            dev.put("lastHeartbeatMs", System.currentTimeMillis());

            IntentFilter filter = new IntentFilter(Intent.ACTION_BATTERY_CHANGED);
            Intent batt = context.registerReceiver(null, filter);
            if (batt != null) {
                int level = batt.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
                int scale = batt.getIntExtra(BatteryManager.EXTRA_SCALE, -1);
                int status = batt.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
                if (level >= 0 && scale > 0) {
                    dev.put("batteryPct", (level * 100) / scale);
                } else {
                    dev.put("batteryPct", -1);
                }
                boolean charging = status == BatteryManager.BATTERY_STATUS_CHARGING
                        || status == BatteryManager.BATTERY_STATUS_FULL;
                dev.put("charging", charging);
            } else {
                dev.put("batteryPct", -1);
                dev.put("charging", false);
            }

            List<SimDirectory.SimEntry> sims = SimDirectory.listActiveSims(context);
            dev.put("sims", SimDirectory.toJsonArray(sims));

            request("PUT", "device", null, dev.toString());
        } catch (Exception e) {
            Log.w(TAG, "device status update failed: " + e.getClass().getSimpleName());
        }
    }

    public void patchMessages(JSONObject messagesMap) {
        if (messagesMap == null || messagesMap.length() == 0) {
            return;
        }
        request("PATCH", "messages", null, messagesMap.toString());
    }

    public void putMessage(String msgId, JSONObject sms) {
        if (msgId == null || msgId.isEmpty() || sms == null) {
            return;
        }
        request("PUT", "messages/" + encodeSegment(msgId), null, sms.toString());
    }

    public void patchCalls(JSONObject callsMap) {
        if (callsMap == null || callsMap.length() == 0) {
            return;
        }
        request("PATCH", "calls", null, callsMap.toString());
    }

    public void putCall(String callId, JSONObject call) {
        if (callId == null || callId.isEmpty() || call == null) {
            return;
        }
        request("PUT", "calls/" + encodeSegment(callId), null, call.toString());
    }

    public void deleteCall(String callId) {
        if (callId == null || callId.isEmpty()) {
            return;
        }
        request("DELETE", "calls/" + encodeSegment(callId), null, null);
    }

    public void patchCallDismissed(String callId, String dismissedBy) {
        patchCallState(callId, null, dismissedBy);
    }

    public void patchCallRejected(String callId, String dismissedBy) {
        patchCallState(callId, "rejected", dismissedBy);
    }

    private void patchCallState(String callId, String nextState, String dismissedBy) {
        if (callId == null || callId.isEmpty()) {
            return;
        }
        try {
            JSONObject patch = new JSONObject();
            if (nextState != null && !nextState.isEmpty()) {
                patch.put("state", nextState);
            }
            patch.put("dismissed", true);
            patch.put("dismissedBy", dismissedBy != null ? dismissedBy : "");
            HttpResult res = request("PATCH", "calls/" + encodeSegment(callId), null, patch.toString());
            if (res.code == 400) {
                HttpResult check = request("GET", "calls/" + encodeSegment(callId), "shallow=true", null);
                if (check.code == 200 && "null".equals(check.body.trim())) {
                    return;
                }
            }
        } catch (Exception e) {
            Log.w(TAG, "patch call error: " + e.getClass().getSimpleName());
        }
    }

    public void putNotification(String notifId, JSONObject notif) {
        if (notifId == null || notifId.isEmpty() || notif == null) {
            return;
        }
        request("PUT", "notifications/" + encodeSegment(notifId), null, notif.toString());
    }

    public void patchNotificationDismissed(String notifId, String dismissedBy) {
        if (notifId == null || notifId.isEmpty()) {
            return;
        }
        try {
            JSONObject patch = new JSONObject();
            patch.put("dismissed", true);
            patch.put("dismissedBy", dismissedBy != null ? dismissedBy : "");
            HttpResult res = request("PATCH", "notifications/" + encodeSegment(notifId), null, patch.toString());
            // RTDB rejects partial patches if notification was already pruned.
            if (res.code == 400) {
                HttpResult check = request("GET", "notifications/" + encodeSegment(notifId), "shallow=true", null);
                if (check.code == 200 && "null".equals(check.body.trim())) {
                    return;
                }
            }
        } catch (Exception e) {
            Log.w(TAG, "patch notification error: " + e.getClass().getSimpleName());
        }
    }

    public void putAllowedApps(JSONObject map) {
        JSONObject payload = map != null ? map : new JSONObject();
        request("PUT", "config/allowedApps", null, payload.toString());
    }

    public JSONObject fetchAllowedApps() {
        HttpResult res = request("GET", "config/allowedApps", null, null);
        if (res.code != 200 || res.body == null) {
            return null;
        }
        String trimmed = res.body.trim();
        if (trimmed.isEmpty() || "null".equals(trimmed)) {
            return new JSONObject();
        }
        try {
            return new JSONObject(trimmed);
        } catch (Exception e) {
            return null;
        }
    }

    public void patchCommandStatus(String cmdId, String status, String error) {
        if (cmdId == null || cmdId.isEmpty()) {
            return;
        }
        try {
            JSONObject patch = new JSONObject();
            patch.put("status", status);
            patch.put("error", error != null ? error : "");
            patch.put("updatedAtMs", System.currentTimeMillis());
            request("PATCH", "commands/" + encodeSegment(cmdId), null, patch.toString());
        } catch (Exception e) {
            Log.w(TAG, "patch command status failed: " + e.getClass().getSimpleName());
        } finally {
            inFlightCmds.remove(cmdId);
        }
    }

    public void pruneCollection(String collection, final String orderField, int maxKeep) {
        HttpResult res = request("GET", collection, "shallow=true", null);
        if (res.code != 200 || res.body == null) {
            return;
        }
        String trimmed = res.body.trim();
        if (trimmed.isEmpty() || "null".equals(trimmed)) {
            return;
        }
        try {
            JSONObject keysObj = new JSONObject(trimmed);
            if (keysObj.length() <= maxKeep) {
                return;
            }
            String query = "orderBy=" + URLEncoder.encode("\"" + orderField + "\"", "UTF-8");
            HttpResult fullRes = request("GET", collection, query, null);
            if (fullRes.code != 200 || fullRes.body == null) {
                return;
            }
            JSONObject all = new JSONObject(fullRes.body);
            if (all.length() <= maxKeep) {
                return;
            }
            List<KeyTs> entries = new ArrayList<>(all.length());
            Iterator<String> it = all.keys();
            while (it.hasNext()) {
                String key = it.next();
                JSONObject item = all.optJSONObject(key);
                long ts = item != null ? item.optLong(orderField, 0L) : 0L;
                entries.add(new KeyTs(key, ts));
            }
            Collections.sort(entries, new Comparator<KeyTs>() {
                @Override
                public int compare(KeyTs a, KeyTs b) {
                    return Long.compare(a.ts, b.ts);
                }
            });
            int removeCount = entries.size() - maxKeep;
            JSONObject deletes = new JSONObject();
            for (int i = 0; i < removeCount; i++) {
                deletes.put(entries.get(i).key, JSONObject.NULL);
            }
            request("PATCH", collection, null, deletes.toString());
        } catch (Exception e) {
            Log.w(TAG, "prune error (" + collection + "): " + e.getClass().getSimpleName());
        }
    }

    private void runHeartbeatLoop() {
        while (running) {
            sleepQuietly(60_000L);
            if (running && connected) {
                putDeviceStatusNow();
            }
        }
    }

    private void runSseLoop() {
        long backoffMs = 1000L;
        while (running) {
            TokenStore.FirebaseConfig cfg = getConfig();
            if (cfg == null) {
                setConnected(false, "Firebase config not provisioned");
                sleepQuietly(5000L);
                continue;
            }

            HttpsURLConnection conn = null;
            try {
                setConnected(false, "Connecting to Firebase...");
                String token = ensureIdToken(false);
                String sseUrl = cfg.databaseUrl
                        + "/users/" + encodeSegment(cfg.uid)
                        + "/commands.json?auth=" + URLEncoder.encode(token, "UTF-8");

                conn = openSseConnection(sseUrl);
                activeSseConn = conn;
                int code = conn.getResponseCode();
                if (code == 401 || code == 403) {
                    ensureIdToken(true);
                    throw new IllegalStateException("SSE auth rejected (" + code + ")");
                }
                if (code < 200 || code >= 300) {
                    throw new IllegalStateException("SSE HTTP " + code);
                }

                backoffMs = 1000L;
                setConnected(true, "Connected to Firebase");

                BufferedReader reader = new BufferedReader(
                        new InputStreamReader(conn.getInputStream(), StandardCharsets.UTF_8)
                );
                String currentEvent = null;
                StringBuilder dataBuf = new StringBuilder();
                String line;
                while (running && (line = reader.readLine()) != null) {
                    if (line.isEmpty()) {
                        if (currentEvent != null) {
                            boolean reconnect = handleSseEvent(currentEvent, dataBuf.toString());
                            currentEvent = null;
                            dataBuf.setLength(0);
                            if (reconnect) {
                                break;
                            }
                        }
                        continue;
                    }
                    if (line.startsWith("event:")) {
                        currentEvent = line.substring(6).trim();
                    } else if (line.startsWith("data:")) {
                        if (dataBuf.length() > 0) {
                            dataBuf.append('\n');
                        }
                        dataBuf.append(line.substring(5).trim());
                    }
                }
            } catch (Exception e) {
                Log.w(TAG, "SSE reconnect: " + e.getClass().getSimpleName());
                setConnected(false, "Reconnecting to Firebase");
            } finally {
                setConnected(false, "Disconnected");
                activeSseConn = null;
                if (conn != null) {
                    try {
                        conn.disconnect();
                    } catch (Exception ignored) {
                    }
                }
            }

            if (running) {
                sleepQuietly(backoffMs);
                backoffMs = Math.min(backoffMs * 2L, 15_000L);
            }
        }
    }

    private HttpsURLConnection openSseConnection(String initialUrl) throws Exception {
        String currentUrl = initialUrl;
        for (int hops = 0; hops < 4; hops++) {
            URL url = new URL(currentUrl);
            HttpsURLConnection conn = (HttpsURLConnection) url.openConnection();
            conn.setInstanceFollowRedirects(false);
            conn.setConnectTimeout(10_000);
            conn.setReadTimeout(75_000);
            conn.setRequestMethod("GET");
            conn.setRequestProperty("Accept", "text/event-stream");
            conn.setRequestProperty("Cache-Control", "no-cache");
            int code = conn.getResponseCode();
            if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
                String location = conn.getHeaderField("Location");
                conn.disconnect();
                if (location == null || location.isEmpty()) {
                    throw new IllegalStateException("Redirect missing Location");
                }
                currentUrl = new URL(url, location).toString();
                continue;
            }
            return conn;
        }
        throw new IllegalStateException("Too many SSE redirects");
    }

    private boolean handleSseEvent(String eventName, String rawData) {
        if ("keep-alive".equals(eventName)) {
            return false;
        }
        if ("auth_revoked".equals(eventName) || "cancel".equals(eventName)) {
            try {
                ensureIdToken(true);
            } catch (Exception ignored) {
            }
            return true;
        }
        if (!"put".equals(eventName) && !"patch".equals(eventName)) {
            return false;
        }
        if (rawData == null || rawData.isEmpty() || "null".equals(rawData)) {
            return false;
        }
        try {
            JSONObject evt = new JSONObject(rawData);
            String path = evt.optString("path", "/");
            Object data = evt.opt("data");
            if (data == null || data == JSONObject.NULL) {
                return false;
            }

            if ("/".equals(path)) {
                if (data instanceof JSONObject) {
                    JSONObject map = (JSONObject) data;
                    JSONObject staleDeletes = new JSONObject();
                    long now = System.currentTimeMillis();
                    Iterator<String> keys = map.keys();
                    while (keys.hasNext()) {
                        String cmdId = keys.next();
                        JSONObject cmd = map.optJSONObject(cmdId);
                        if (cmd == null) {
                            continue;
                        }
                        String status = cmd.optString("status", "");
                        if ("pending".equals(status)) {
                            dispatchCommand(cmdId, cmd);
                        } else if (("done".equals(status) || "failed".equals(status))) {
                            long createdAt = cmd.optLong("createdAtMs", 0L);
                            if (createdAt > 0L && (now - createdAt) > STALE_COMMAND_MS) {
                                staleDeletes.put(cmdId, JSONObject.NULL);
                            }
                        }
                    }
                    if (staleDeletes.length() > 0) {
                        request("PATCH", "commands", null, staleDeletes.toString());
                    }
                }
            } else if (path.startsWith("/") && path.indexOf('/', 1) < 0) {
                String cmdId = path.substring(1);
                if (data instanceof JSONObject) {
                    JSONObject cmd = (JSONObject) data;
                    if ("pending".equals(cmd.optString("status", ""))) {
                        dispatchCommand(cmdId, cmd);
                    }
                }
            }
        } catch (Exception e) {
            Log.w(TAG, "SSE parse error: " + e.getClass().getSimpleName());
        }
        return false;
    }

    private void dispatchCommand(String cmdId, JSONObject cmd) {
        if (cmdId == null || cmdId.isEmpty() || cmd == null) {
            return;
        }
        if (!inFlightCmds.add(cmdId)) {
            return;
        }
        String type = cmd.optString("type", "");
        if ("send_sms".equals(type)) {
            if (hasExecutedSmsCommand(cmdId)) {
                inFlightCmds.remove(cmdId);
                return;
            }
            int subId = cmd.optInt("subId", -1);
            String to = cmd.optString("to", "").trim();
            String body = cmd.optString("body", "");
            if (to.isEmpty() || body.isEmpty()) {
                patchCommandStatus(cmdId, "failed", "missing recipient or body");
                return;
            }
            recordExecutedSmsCommand(cmdId);
            patchCommandStatusQuiet(cmdId, "running");
            listener.onSendSmsRequested(cmdId, subId, to, body);
        } else if ("dismiss_notification".equals(type)) {
            String notifId = cmd.optString("notifId", "");
            String sbnKey = cmd.optString("sbnKey", "");
            boolean invokeMarkRead = cmd.optBoolean("invokeMarkRead", true);
            patchCommandStatusQuiet(cmdId, "running");
            listener.onDismissNotificationRequested(cmdId, notifId, sbnKey, invokeMarkRead);
        } else if ("dismiss_call".equals(type)) {
            String callId = cmd.optString("callId", "");
            String number = cmd.optString("number", "");
            patchCommandStatusQuiet(cmdId, "running");
            listener.onDismissCallRequested(cmdId, callId, number);
        } else if ("reject_call".equals(type)) {
            String callId = cmd.optString("callId", "");
            patchCommandStatusQuiet(cmdId, "running");
            listener.onRejectCallRequested(cmdId, callId);
        } else if ("sync_history".equals(type)) {
            int smsLimit = cmd.optInt("smsLimit", 100);
            int callLimit = cmd.optInt("callLimit", 50);
            patchCommandStatusQuiet(cmdId, "running");
            listener.onSyncHistoryRequested(cmdId, smsLimit, callLimit);
        } else if ("set_allowed_app".equals(type)) {
            String pkg = cmd.optString("packageName", "").trim();
            String appName = cmd.optString("appName", pkg).trim();
            boolean enabled = cmd.optBoolean("enabled", false);
            if (pkg.isEmpty()) {
                patchCommandStatus(cmdId, "failed", "missing packageName");
                return;
            }
            patchCommandStatusQuiet(cmdId, "running");
            listener.onSetAllowedAppRequested(cmdId, pkg, appName, enabled);
        } else if ("reload_allowed_apps".equals(type)) {
            patchCommandStatusQuiet(cmdId, "running");
            listener.onReloadAllowedAppsRequested(cmdId);
        } else {
            patchCommandStatus(cmdId, "failed", "unsupported command type");
        }
    }

    private void patchCommandStatusQuiet(String cmdId, String status) {
        try {
            JSONObject patch = new JSONObject();
            patch.put("status", status);
            request("PATCH", "commands/" + encodeSegment(cmdId), null, patch.toString());
        } catch (Exception ignored) {
        }
    }

    private synchronized boolean hasExecutedSmsCommand(String cmdId) {
        SharedPreferences sp = context.getSharedPreferences(SMS_CMD_PREFS, Context.MODE_PRIVATE);
        return sp.contains(cmdId);
    }

    private synchronized void recordExecutedSmsCommand(String cmdId) {
        SharedPreferences sp = context.getSharedPreferences(SMS_CMD_PREFS, Context.MODE_PRIVATE);
        Map<String, ?> all = sp.getAll();
        SharedPreferences.Editor ed = sp.edit();
        if (all.size() >= 100) {
            List<KeyTs> list = new ArrayList<>(all.size());
            for (Map.Entry<String, ?> e : all.entrySet()) {
                long ts = (e.getValue() instanceof Long) ? (Long) e.getValue() : 0L;
                list.add(new KeyTs(e.getKey(), ts));
            }
            Collections.sort(list, new Comparator<KeyTs>() {
                @Override
                public int compare(KeyTs a, KeyTs b) {
                    return Long.compare(a.ts, b.ts);
                }
            });
            for (int i = 0; i <= all.size() - 100; i++) {
                ed.remove(list.get(i).key);
            }
        }
        ed.putLong(cmdId, System.currentTimeMillis());
        ed.apply();
    }

    private TokenStore.FirebaseConfig getConfig() {
        TokenStore.FirebaseConfig existing = cachedConfig;
        if (existing != null) {
            return existing;
        }
        existing = TokenStore.loadOrProvisionConfig(context);
        if (existing != null) {
            cachedConfig = existing;
        }
        return existing;
    }

    private String ensureIdToken(boolean force) throws Exception {
        synchronized (tokenLock) {
            long now = System.currentTimeMillis();
            if (!force && idToken != null && now < (tokenExpiresAtMs - 300_000L)) {
                return idToken;
            }
            TokenStore.FirebaseConfig cfg = getConfig();
            if (cfg == null) {
                throw new IllegalStateException("Firebase config missing");
            }
            String body = "grant_type=refresh_token&refresh_token="
                    + URLEncoder.encode(cfg.refreshToken, "UTF-8");
            URL url = new URL("https://securetoken.googleapis.com/v1/token?key="
                    + URLEncoder.encode(cfg.apiKey, "UTF-8"));
            HttpsURLConnection conn = (HttpsURLConnection) url.openConnection();
            conn.setConnectTimeout(10_000);
            conn.setReadTimeout(15_000);
            conn.setRequestMethod("POST");
            conn.setDoOutput(true);
            conn.setRequestProperty("Content-Type", "application/x-www-form-urlencoded");
            byte[] outBytes = body.getBytes(StandardCharsets.UTF_8);
            conn.setFixedLengthStreamingMode(outBytes.length);
            try (OutputStream os = conn.getOutputStream()) {
                os.write(outBytes);
            }

            int code = conn.getResponseCode();
            String respText = readStream(code >= 400 ? conn.getErrorStream() : conn.getInputStream());
            conn.disconnect();
            if (code != 200) {
                throw new IllegalStateException("token refresh HTTP " + code);
            }

            JSONObject json = new JSONObject(respText);
            String tok = json.optString("id_token", "");
            if (tok.isEmpty()) {
                tok = json.optString("access_token", "");
            }
            if (tok.isEmpty()) {
                throw new IllegalStateException("missing id_token in response");
            }
            long expiresSec = 3600L;
            try {
                expiresSec = Long.parseLong(json.optString("expires_in", "3600"));
            } catch (NumberFormatException ignored) {
            }
            idToken = tok;
            tokenExpiresAtMs = System.currentTimeMillis() + (expiresSec * 1000L);
            return idToken;
        }
    }

    private HttpResult request(String method, String pathSuffix, String extraQuery, String jsonBody) {
        TokenStore.FirebaseConfig cfg = getConfig();
        if (cfg == null) {
            return new HttpResult(0, "");
        }
        for (int attempt = 0; attempt < 2; attempt++) {
            HttpsURLConnection conn = null;
            try {
                String token = ensureIdToken(attempt > 0);
                StringBuilder urlSb = new StringBuilder();
                urlSb.append(cfg.databaseUrl)
                        .append("/users/").append(encodeSegment(cfg.uid))
                        .append('/').append(pathSuffix).append(".json?")
                        .append("auth=").append(URLEncoder.encode(token, "UTF-8"));
                if (extraQuery != null && !extraQuery.isEmpty()) {
                    urlSb.append('&').append(extraQuery);
                }

                URL url = new URL(urlSb.toString());
                conn = (HttpsURLConnection) url.openConnection();
                conn.setConnectTimeout(10_000);
                conn.setReadTimeout(20_000);
                // HttpURLConnection rejects PATCH on some Android builds; RTDB honors POST + override.
                if ("PATCH".equals(method)) {
                    conn.setRequestMethod("POST");
                    conn.setRequestProperty("X-HTTP-Method-Override", "PATCH");
                } else {
                    conn.setRequestMethod(method);
                }
                conn.setRequestProperty("Content-Type", "application/json; charset=utf-8");

                if (jsonBody != null) {
                    conn.setDoOutput(true);
                    byte[] payload = jsonBody.getBytes(StandardCharsets.UTF_8);
                    conn.setFixedLengthStreamingMode(payload.length);
                    try (OutputStream os = conn.getOutputStream()) {
                        os.write(payload);
                    }
                }

                int code = conn.getResponseCode();
                String resp = readStream(code >= 400 ? conn.getErrorStream() : conn.getInputStream());
                if ((code == 401 || code == 403) && attempt == 0) {
                    continue;
                }
                if (code < 200 || code >= 300) {
                    Log.w(TAG, "RTDB " + method + " " + pathSuffix + " -> HTTP " + code);
                }
                return new HttpResult(code, resp);
            } catch (Exception e) {
                if (attempt == 1) {
                    Log.w(TAG, "RTDB " + method + " " + pathSuffix + " failed: " + e.getClass().getSimpleName());
                }
            } finally {
                if (conn != null) {
                    conn.disconnect();
                }
            }
        }
        return new HttpResult(0, "");
    }

    private void setConnected(boolean next, String detail) {
        connected = next;
        listener.onConnectionChanged(next, detail);
    }

    private static String encodeSegment(String s) {
        try {
            return URLEncoder.encode(s, "UTF-8").replace("+", "%20");
        } catch (Exception e) {
            return s;
        }
    }

    private static String readStream(InputStream is) throws Exception {
        if (is == null) {
            return "";
        }
        try (ByteArrayOutputStream bos = new ByteArrayOutputStream()) {
            byte[] buf = new byte[2048];
            int n;
            while ((n = is.read(buf)) != -1) {
                bos.write(buf, 0, n);
            }
            return new String(bos.toByteArray(), StandardCharsets.UTF_8);
        }
    }

    private static void sleepQuietly(long ms) {
        try {
            Thread.sleep(ms);
        } catch (InterruptedException ignored) {
        }
    }

    private static final class HttpResult {
        final int code;
        final String body;

        HttpResult(int code, String body) {
            this.code = code;
            this.body = body != null ? body : "";
        }
    }

    private static final class KeyTs {
        final String key;
        final long ts;

        KeyTs(String key, long ts) {
            this.key = key;
            this.ts = ts;
        }
    }
}
