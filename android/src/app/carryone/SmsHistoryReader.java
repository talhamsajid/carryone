package app.carryone;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.database.sqlite.SQLiteException;
import android.provider.CallLog;
import android.provider.Telephony;

import org.json.JSONObject;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

public final class SmsHistoryReader {
    private SmsHistoryReader() {}

    public static JSONObject readRecentSmsMap(Context context, List<SimDirectory.SimEntry> sims, int limit) {
        JSONObject result = new JSONObject();
        if (context.checkSelfPermission(Manifest.permission.READ_SMS) != PackageManager.PERMISSION_GRANTED) {
            return result;
        }
        int capped = Math.max(1, Math.min(limit, 500));
        Map<String, String> contactCache = new HashMap<>();

        String[] withSubId = new String[]{"_id", "address", "body", "date", "type", "read", "sub_id"};
        String[] withoutSubId = new String[]{"_id", "address", "body", "date", "type", "read"};

        Cursor cursor = null;
        try {
            try {
                cursor = context.getContentResolver().query(
                        Telephony.Sms.CONTENT_URI, withSubId, null, null, "date DESC"
                );
            } catch (SQLiteException | IllegalArgumentException e) {
                cursor = context.getContentResolver().query(
                        Telephony.Sms.CONTENT_URI, withoutSubId, null, null, "date DESC"
                );
            }
            if (cursor == null) {
                return result;
            }
            int idxId = cursor.getColumnIndex("_id");
            int idxAddr = cursor.getColumnIndex("address");
            int idxBody = cursor.getColumnIndex("body");
            int idxDate = cursor.getColumnIndex("date");
            int idxType = cursor.getColumnIndex("type");
            int idxRead = cursor.getColumnIndex("read");
            int idxSub = cursor.getColumnIndex("sub_id");

            while (cursor.moveToNext() && result.length() < capped) {
                long androidId = idxId >= 0 ? cursor.getLong(idxId) : 0;
                String address = idxAddr >= 0 ? cursor.getString(idxAddr) : null;
                String body = idxBody >= 0 ? cursor.getString(idxBody) : null;
                long ts = idxDate >= 0 ? cursor.getLong(idxDate) : 0;
                int type = idxType >= 0 ? cursor.getInt(idxType) : 1;
                boolean read = idxRead >= 0 && cursor.getInt(idxRead) != 0;
                int subId = idxSub >= 0 ? cursor.getInt(idxSub) : -1;

                if (address == null || address.trim().isEmpty() || body == null) {
                    continue;
                }
                String cleanAddr = address.trim();
                String contactName = resolveContactCached(context, contactCache, cleanAddr);
                SimDirectory.SimEntry sim = SimDirectory.resolveBySubId(sims, subId);
                String direction = (type == Telephony.Sms.MESSAGE_TYPE_SENT) ? "outgoing" : "incoming";
                String otp = "incoming".equals(direction) ? OtpDetector.extract(body) : null;

                JSONObject item = new JSONObject();
                item.put("androidId", androidId);
                item.put("subId", sim.subId);
                item.put("slotIndex", sim.slotIndex);
                item.put("carrier", sim.carrier);
                item.put("address", cleanAddr);
                item.put("contactName", contactName != null ? contactName : "");
                item.put("body", body);
                item.put("otpCode", otp != null ? otp : "");
                item.put("timestampMs", ts);
                item.put("direction", direction);
                item.put("read", read);
                result.put("sms_" + androidId, item);
            }
        } catch (Exception ignored) {
        } finally {
            if (cursor != null) {
                cursor.close();
            }
        }
        return result;
    }

    public static JSONObject readRecentCallsMap(Context context, List<SimDirectory.SimEntry> sims, int limit) {
        JSONObject result = new JSONObject();
        if (context.checkSelfPermission(Manifest.permission.READ_CALL_LOG) != PackageManager.PERMISSION_GRANTED) {
            return result;
        }
        int capped = Math.max(1, Math.min(limit, 200));
        Map<String, String> contactCache = new HashMap<>();

        String[] projection = new String[]{
                CallLog.Calls._ID,
                CallLog.Calls.NUMBER,
                CallLog.Calls.TYPE,
                CallLog.Calls.DATE,
                CallLog.Calls.DURATION,
                CallLog.Calls.CACHED_NAME,
                CallLog.Calls.PHONE_ACCOUNT_ID,
                CallLog.Calls.IS_READ,
                CallLog.Calls.NEW
        };

        try (Cursor cursor = context.getContentResolver().query(
                CallLog.Calls.CONTENT_URI, projection, null, null, "date DESC"
        )) {
            if (cursor == null) {
                return result;
            }
            int idxId = cursor.getColumnIndex(CallLog.Calls._ID);
            int idxNum = cursor.getColumnIndex(CallLog.Calls.NUMBER);
            int idxType = cursor.getColumnIndex(CallLog.Calls.TYPE);
            int idxDate = cursor.getColumnIndex(CallLog.Calls.DATE);
            int idxDur = cursor.getColumnIndex(CallLog.Calls.DURATION);
            int idxName = cursor.getColumnIndex(CallLog.Calls.CACHED_NAME);
            int idxAcct = cursor.getColumnIndex(CallLog.Calls.PHONE_ACCOUNT_ID);
            int idxRead = cursor.getColumnIndex(CallLog.Calls.IS_READ);
            int idxNew = cursor.getColumnIndex(CallLog.Calls.NEW);

            while (cursor.moveToNext() && result.length() < capped) {
                long id = idxId >= 0 ? cursor.getLong(idxId) : 0;
                String number = idxNum >= 0 ? cursor.getString(idxNum) : "";
                int type = idxType >= 0 ? cursor.getInt(idxType) : CallLog.Calls.INCOMING_TYPE;
                long ts = idxDate >= 0 ? cursor.getLong(idxDate) : 0;
                long duration = idxDur >= 0 ? cursor.getLong(idxDur) : 0;
                String cachedName = idxName >= 0 ? cursor.getString(idxName) : null;
                String acctId = idxAcct >= 0 ? cursor.getString(idxAcct) : null;
                boolean isRead = idxRead >= 0 && cursor.getInt(idxRead) != 0;
                boolean isNew = idxNew >= 0 && cursor.getInt(idxNew) != 0;

                String cleanNumber = number != null ? number.trim() : "";
                String contactName = (cachedName != null && !cachedName.trim().isEmpty())
                        ? cachedName.trim()
                        : resolveContactCached(context, contactCache, cleanNumber);
                SimDirectory.SimEntry sim = SimDirectory.resolveFromAccountId(sims, acctId);
                String callId = "log_" + id;

                JSONObject item = new JSONObject();
                item.put("callId", callId);
                item.put("subId", sim.subId);
                item.put("slotIndex", sim.slotIndex);
                item.put("carrier", sim.carrier);
                item.put("number", cleanNumber);
                item.put("contactName", contactName != null ? contactName : "");
                String state = mapCallType(type);
                boolean dismissed = "missed".equals(state) && isRead && !isNew;
                item.put("state", state);
                item.put("timestampMs", ts);
                item.put("durationSec", duration);
                item.put("dismissed", dismissed);
                item.put("dismissedBy", dismissed ? "android" : "");
                result.put(callId, item);
            }
        } catch (Exception ignored) {
        }
        return result;
    }

    public static String mapCallType(int type) {
        switch (type) {
            case CallLog.Calls.MISSED_TYPE:
                return "missed";
            case CallLog.Calls.OUTGOING_TYPE:
                return "outgoing";
            case CallLog.Calls.REJECTED_TYPE:
                return "rejected";
            default:
                return "incoming_answered";
        }
    }

    private static String resolveContactCached(Context context, Map<String, String> cache, String number) {
        if (number == null || number.isEmpty()) {
            return null;
        }
        if (cache.containsKey(number)) {
            String val = cache.get(number);
            return val.isEmpty() ? null : val;
        }
        String resolved = ContactLookup.lookupDisplayName(context, number);
        cache.put(number, resolved != null ? resolved : "");
        return resolved;
    }
}
