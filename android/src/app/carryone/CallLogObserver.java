package app.carryone;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.database.ContentObserver;
import android.database.Cursor;
import android.os.Handler;
import android.provider.CallLog;

import org.json.JSONObject;

import java.util.List;

public final class CallLogObserver extends ContentObserver {
    public interface Listener {
        void onNewCallLogEntry(String callId, JSONObject callJson);
    }

    private final Context context;
    private final Listener listener;
    private long lastSeenId = -1L;

    public CallLogObserver(Context context, Handler handler, Listener listener) {
        super(handler);
        this.context = context.getApplicationContext();
        this.listener = listener;
        seedLastSeenId();
    }

    private void seedLastSeenId() {
        if (context.checkSelfPermission(Manifest.permission.READ_CALL_LOG) != PackageManager.PERMISSION_GRANTED) {
            return;
        }
        try (Cursor c = context.getContentResolver().query(
                CallLog.Calls.CONTENT_URI,
                new String[]{CallLog.Calls._ID},
                null,
                null,
                CallLog.Calls._ID + " DESC"
        )) {
            if (c != null && c.moveToFirst()) {
                lastSeenId = c.getLong(0);
            } else {
                lastSeenId = 0L;
            }
        } catch (Exception ignored) {
        }
    }

    @Override
    public void onChange(boolean selfChange) {
        super.onChange(selfChange);
        if (context.checkSelfPermission(Manifest.permission.READ_CALL_LOG) != PackageManager.PERMISSION_GRANTED) {
            return;
        }
        if (lastSeenId < 0) {
            seedLastSeenId();
        }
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
        String selection = CallLog.Calls._ID + " > ?";
        String[] args = new String[]{String.valueOf(lastSeenId)};
        List<SimDirectory.SimEntry> sims = SimDirectory.listActiveSims(context);

        try (Cursor c = context.getContentResolver().query(
                CallLog.Calls.CONTENT_URI,
                projection,
                selection,
                args,
                CallLog.Calls._ID + " ASC"
        )) {
            if (c == null) {
                return;
            }
            int idxId = c.getColumnIndex(CallLog.Calls._ID);
            int idxNum = c.getColumnIndex(CallLog.Calls.NUMBER);
            int idxType = c.getColumnIndex(CallLog.Calls.TYPE);
            int idxDate = c.getColumnIndex(CallLog.Calls.DATE);
            int idxDur = c.getColumnIndex(CallLog.Calls.DURATION);
            int idxName = c.getColumnIndex(CallLog.Calls.CACHED_NAME);
            int idxAcct = c.getColumnIndex(CallLog.Calls.PHONE_ACCOUNT_ID);
            int idxRead = c.getColumnIndex(CallLog.Calls.IS_READ);
            int idxNew = c.getColumnIndex(CallLog.Calls.NEW);

            while (c.moveToNext()) {
                long id = idxId >= 0 ? c.getLong(idxId) : 0L;
                if (id > lastSeenId) {
                    lastSeenId = id;
                }
                String number = idxNum >= 0 ? c.getString(idxNum) : "";
                String cleanNumber = number != null ? number.trim() : "";
                int type = idxType >= 0 ? c.getInt(idxType) : CallLog.Calls.INCOMING_TYPE;
                long ts = idxDate >= 0 ? c.getLong(idxDate) : System.currentTimeMillis();
                long dur = idxDur >= 0 ? c.getLong(idxDur) : 0L;
                String cachedName = idxName >= 0 ? c.getString(idxName) : null;
                String acctId = idxAcct >= 0 ? c.getString(idxAcct) : null;
                boolean isRead = idxRead >= 0 && c.getInt(idxRead) != 0;
                boolean isNew = idxNew >= 0 && c.getInt(idxNew) != 0;

                String contactName = (cachedName != null && !cachedName.trim().isEmpty())
                        ? cachedName.trim()
                        : ContactLookup.lookupDisplayName(context, cleanNumber);
                SimDirectory.SimEntry sim = SimDirectory.resolveFromAccountId(sims, acctId);
                String callId = "log_" + id;
                String state = SmsHistoryReader.mapCallType(type);
                boolean dismissed = "missed".equals(state) && isRead && !isNew;

                JSONObject call = new JSONObject();
                call.put("callId", callId);
                call.put("subId", sim.subId);
                call.put("slotIndex", sim.slotIndex);
                call.put("carrier", sim.carrier);
                call.put("number", cleanNumber);
                call.put("contactName", contactName != null ? contactName : "");
                call.put("state", state);
                call.put("timestampMs", ts);
                call.put("durationSec", dur);
                call.put("dismissed", dismissed);
                call.put("dismissedBy", dismissed ? "android" : "");
                listener.onNewCallLogEntry(callId, call);
            }
        } catch (Exception ignored) {
        }
    }
}
