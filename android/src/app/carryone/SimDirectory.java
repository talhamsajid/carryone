package app.carryone;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.List;

public final class SimDirectory {
    public static final class SimEntry {
        public final int subId;
        public final int slotIndex;
        public final String carrier;
        public final String displayName;
        public final String iccId;

        public SimEntry(int subId, int slotIndex, String carrier, String displayName, String iccId) {
            this.subId = subId;
            this.slotIndex = slotIndex;
            this.carrier = carrier;
            this.displayName = displayName;
            this.iccId = iccId;
        }
    }

    private SimDirectory() {}

    public static List<SimEntry> listActiveSims(Context context) {
        List<SimEntry> out = new ArrayList<>();
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) {
            return out;
        }
        SubscriptionManager sm = context.getSystemService(SubscriptionManager.class);
        if (sm == null) {
            return out;
        }
        List<SubscriptionInfo> infos = sm.getActiveSubscriptionInfoList();
        if (infos == null) {
            return out;
        }
        for (SubscriptionInfo info : infos) {
            int subId = info.getSubscriptionId();
            int slot = info.getSimSlotIndex();
            String disp = info.getDisplayName() != null ? info.getDisplayName().toString().trim() : "";
            String carrierRaw = info.getCarrierName() != null ? info.getCarrierName().toString().trim() : "";
            String carrier = !carrierRaw.isEmpty() ? carrierRaw : (!disp.isEmpty() ? disp : ("SIM " + (slot + 1)));
            String displayName = !disp.isEmpty() ? disp : carrier;
            String iccId = info.getIccId() != null ? info.getIccId().trim() : "";
            out.add(new SimEntry(subId, slot, carrier, displayName, iccId));
        }
        return out;
    }

    public static SimEntry resolveBySubId(List<SimEntry> sims, int subId) {
        for (SimEntry sim : sims) {
            if (sim.subId == subId) {
                return sim;
            }
        }
        if (sims.size() == 1) {
            return sims.get(0);
        }
        return new SimEntry(subId, -1, "SIM", "SIM", "");
    }

    public static SimEntry resolveFromAccountId(List<SimEntry> sims, String phoneAccountId) {
        if (phoneAccountId != null) {
            String trimmed = phoneAccountId.trim();
            if (!trimmed.isEmpty()) {
                try {
                    int parsed = Integer.parseInt(trimmed);
                    for (SimEntry sim : sims) {
                        if (sim.subId == parsed) {
                            return sim;
                        }
                    }
                } catch (NumberFormatException ignored) {
                }
                for (SimEntry sim : sims) {
                    if (!sim.iccId.isEmpty() && (trimmed.startsWith(sim.iccId) || sim.iccId.startsWith(trimmed))) {
                        return sim;
                    }
                }
            }
        }
        if (sims.size() == 1) {
            return sims.get(0);
        }
        return new SimEntry(-1, -1, "SIM", "SIM", "");
    }

    public static JSONArray toJsonArray(List<SimEntry> sims) {
        JSONArray arr = new JSONArray();
        for (SimEntry sim : sims) {
            try {
                JSONObject obj = new JSONObject();
                obj.put("subId", sim.subId);
                obj.put("slotIndex", sim.slotIndex);
                obj.put("carrier", sim.carrier);
                obj.put("displayName", sim.displayName);
                arr.put(obj);
            } catch (Exception ignored) {
            }
        }
        return arr;
    }
}
