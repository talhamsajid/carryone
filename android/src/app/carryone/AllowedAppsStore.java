package app.carryone;

import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;

import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

public final class AllowedAppsStore {
    private static final String PREFS = "allowed_apps_prefs";

    public static final class AppItem {
        public final String packageName;
        public final String appName;
        public boolean enabled;

        public AppItem(String packageName, String appName, boolean enabled) {
            this.packageName = packageName;
            this.appName = appName;
            this.enabled = enabled;
        }
    }

    private AllowedAppsStore() {}

    private static SharedPreferences prefs(Context context) {
        return context.getApplicationContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    public static boolean isAllowed(Context context, String packageName) {
        if (packageName == null || packageName.isEmpty()) {
            return false;
        }
        if (context.getPackageName().equals(packageName)) {
            return false;
        }
        return prefs(context).contains(packageName);
    }

    public static void setAllowed(Context context, String packageName, String appName, boolean enabled) {
        if (packageName == null || packageName.isEmpty() || context.getPackageName().equals(packageName)) {
            return;
        }
        SharedPreferences.Editor ed = prefs(context).edit();
        if (enabled) {
            String label = (appName != null && !appName.trim().isEmpty()) ? appName.trim() : packageName;
            ed.putString(packageName, label);
        } else {
            ed.remove(packageName);
        }
        ed.apply();
    }

    public static int getEnabledCount(Context context) {
        return prefs(context).getAll().size();
    }

    public static JSONObject toFirebaseJson(Context context) {
        JSONObject out = new JSONObject();
        Map<String, ?> all = prefs(context).getAll();
        for (Map.Entry<String, ?> entry : all.entrySet()) {
            String pkg = entry.getKey();
            Object val = entry.getValue();
            if (pkg == null || pkg.isEmpty() || !(val instanceof String)) {
                continue;
            }
            try {
                JSONObject item = new JSONObject();
                item.put("packageName", pkg);
                item.put("appName", (String) val);
                item.put("enabled", true);
                out.put(NotificationId.sanitizePackageKey(pkg), item);
            } catch (Exception ignored) {
            }
        }
        return out;
    }

    public static void applyRemoteJson(Context context, JSONObject remote) {
        if (remote == null) {
            return;
        }
        SharedPreferences.Editor ed = prefs(context).edit();
        ed.clear();
        Iterator<String> keys = remote.keys();
        while (keys.hasNext()) {
            String k = keys.next();
            JSONObject obj = remote.optJSONObject(k);
            if (obj == null) {
                continue;
            }
            String pkg = obj.optString("packageName", "");
            boolean enabled = obj.optBoolean("enabled", false);
            if (!enabled || pkg.isEmpty() || context.getPackageName().equals(pkg)) {
                continue;
            }
            String appName = obj.optString("appName", pkg);
            if (appName.isEmpty()) {
                appName = pkg;
            }
            ed.putString(pkg, appName);
        }
        ed.apply();
    }

    public static List<AppItem> listLaunchableApps(Context context) {
        PackageManager pm = context.getPackageManager();
        SharedPreferences sp = prefs(context);
        Map<String, ?> enabledMap = sp.getAll();
        Map<String, AppItem> byPkg = new LinkedHashMap<>();

        Intent launcher = new Intent(Intent.ACTION_MAIN, null);
        launcher.addCategory(Intent.CATEGORY_LAUNCHER);
        List<ResolveInfo> resolved = pm.queryIntentActivities(launcher, 0);
        String selfPkg = context.getPackageName();

        for (ResolveInfo ri : resolved) {
            if (ri.activityInfo == null) {
                continue;
            }
            String pkg = ri.activityInfo.packageName;
            if (pkg == null || pkg.isEmpty() || selfPkg.equals(pkg) || byPkg.containsKey(pkg)) {
                continue;
            }
            CharSequence rawLabel = ri.loadLabel(pm);
            String label = rawLabel != null ? rawLabel.toString().trim() : pkg;
            if (label.isEmpty()) {
                label = pkg;
            }
            boolean enabled = enabledMap.containsKey(pkg);
            byPkg.put(pkg, new AppItem(pkg, label, enabled));
        }

        for (Map.Entry<String, ?> entry : enabledMap.entrySet()) {
            String pkg = entry.getKey();
            if (pkg != null && !pkg.isEmpty() && !selfPkg.equals(pkg) && !byPkg.containsKey(pkg)) {
                String label = entry.getValue() instanceof String ? (String) entry.getValue() : pkg;
                byPkg.put(pkg, new AppItem(pkg, label, true));
            }
        }

        List<AppItem> items = new ArrayList<>(byPkg.values());
        Collections.sort(items, new Comparator<AppItem>() {
            @Override
            public int compare(AppItem a, AppItem b) {
                if (a.enabled != b.enabled) {
                    return a.enabled ? -1 : 1;
                }
                int cmp = a.appName.toLowerCase(Locale.US).compareTo(b.appName.toLowerCase(Locale.US));
                return cmp != 0 ? cmp : a.packageName.compareTo(b.packageName);
            }
        });
        return items;
    }
}
