package app.carryone;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.text.DateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.List;

public final class MainActivity extends Activity implements SyncForegroundService.StatusListener {
    private static final int REQ_PERMISSIONS = 1001;
    private static final int COLOR_BG = Color.parseColor("#F7F5F0");
    private static final int COLOR_SURFACE = Color.parseColor("#FFFFFF");
    private static final int COLOR_BORDER = Color.parseColor("#DDD9D0");
    private static final int COLOR_INK = Color.parseColor("#1C1B18");
    private static final int COLOR_MUTED = Color.parseColor("#5A5751");
    private static final int COLOR_ACCENT = Color.parseColor("#1F5C5B");

    private TextView connectionValueView;
    private TextView tokenValueView;
    private TextView lastSyncValueView;
    private TextView simsListView;
    private TextView listenerStatusView;
    private TextView allowedCountView;
    private Button enableListenerButton;
    private TextView permissionsValueView;
    private Button grantButton;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        buildUi();
        startCloudService(false);
        refreshUi();
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        startCloudService(false);
        refreshUi();
    }

    @Override
    protected void onResume() {
        super.onResume();
        SyncForegroundService.setStatusListener(this);
        refreshUi();
    }

    @Override
    protected void onPause() {
        SyncForegroundService.setStatusListener(null);
        super.onPause();
    }

    @Override
    public void onStatusUpdated() {
        refreshUi();
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        refreshUi();
        startCloudService(true);
    }

    private void buildUi() {
        ScrollView scroll = new ScrollView(this);
        scroll.setBackgroundColor(COLOR_BG);
        scroll.setFillViewport(true);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(dp(20), dp(24), dp(20), dp(24));
        scroll.addView(root);

        TextView title = new TextView(this);
        title.setText("CarryOne");
        title.setTextColor(COLOR_INK);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 24);
        title.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        root.addView(title);

        TextView subtitle = new TextView(this);
        subtitle.setText("Cloud sync for Dual-SIM SMS, calls, and whitelisted notifications");
        subtitle.setTextColor(COLOR_MUTED);
        subtitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        LinearLayout.LayoutParams subLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
        );
        subLp.topMargin = dp(4);
        subLp.bottomMargin = dp(20);
        root.addView(subtitle, subLp);

        LinearLayout statusCard = makeCard(root);
        addSectionHeading(statusCard, "Cloud Sync");
        connectionValueView = addKeyValueRow(statusCard, "Status");
        tokenValueView = addKeyValueRow(statusCard, "Device Key");
        lastSyncValueView = addKeyValueRow(statusCard, "Last Sync");

        LinearLayout simsCard = makeCard(root);
        addSectionHeading(simsCard, "Active SIMs");
        simsListView = new TextView(this);
        simsListView.setTextColor(COLOR_INK);
        simsListView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        simsListView.setLineSpacing(dp(4), 1.0f);
        simsCard.addView(simsListView);

        LinearLayout notifCard = makeCard(root);
        addSectionHeading(notifCard, "Notification Mirroring");
        listenerStatusView = addKeyValueRow(notifCard, "Listener Access");
        allowedCountView = addKeyValueRow(notifCard, "Allowed Apps");

        Button appsBtn = new Button(this);
        appsBtn.setText("Select Notification Apps");
        appsBtn.setAllCaps(false);
        appsBtn.setTextColor(COLOR_INK);
        appsBtn.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        appsBtn.setBackground(makeRoundedDrawable(COLOR_SURFACE, COLOR_BORDER, dp(4)));
        appsBtn.setStateListAnimator(null);
        appsBtn.setMinimumHeight(dp(48));
        appsBtn.setGravity(Gravity.CENTER);
        appsBtn.setOnClickListener(v -> startActivity(new Intent(this, AllowedAppsActivity.class)));
        LinearLayout.LayoutParams appsLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(48)
        );
        appsLp.topMargin = dp(8);
        notifCard.addView(appsBtn, appsLp);

        enableListenerButton = new Button(this);
        enableListenerButton.setText("Enable Notification Access");
        enableListenerButton.setAllCaps(false);
        enableListenerButton.setTextColor(COLOR_INK);
        enableListenerButton.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        enableListenerButton.setBackground(makeRoundedDrawable(COLOR_SURFACE, COLOR_BORDER, dp(4)));
        enableListenerButton.setStateListAnimator(null);
        enableListenerButton.setMinimumHeight(dp(48));
        enableListenerButton.setGravity(Gravity.CENTER);
        enableListenerButton.setOnClickListener(v ->
                startActivity(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)));
        LinearLayout.LayoutParams enLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(48)
        );
        enLp.topMargin = dp(8);
        notifCard.addView(enableListenerButton, enLp);

        LinearLayout permCard = makeCard(root);
        addSectionHeading(permCard, "Permissions");
        permissionsValueView = new TextView(this);
        permissionsValueView.setTextColor(COLOR_MUTED);
        permissionsValueView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        permCard.addView(permissionsValueView);

        Button syncButton = new Button(this);
        syncButton.setText("Sync Now");
        syncButton.setAllCaps(false);
        syncButton.setTextColor(Color.WHITE);
        syncButton.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        syncButton.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        syncButton.setBackground(makeRoundedDrawable(COLOR_ACCENT, 0, dp(4)));
        syncButton.setStateListAnimator(null);
        syncButton.setMinimumHeight(dp(50));
        syncButton.setGravity(Gravity.CENTER);
        syncButton.setOnClickListener(v -> startCloudService(true));
        LinearLayout.LayoutParams syncLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(50)
        );
        syncLp.topMargin = dp(8);
        root.addView(syncButton, syncLp);

        grantButton = new Button(this);
        grantButton.setText("Grant Missing Permissions");
        grantButton.setAllCaps(false);
        grantButton.setTextColor(COLOR_INK);
        grantButton.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        grantButton.setBackground(makeRoundedDrawable(COLOR_SURFACE, COLOR_BORDER, dp(4)));
        grantButton.setStateListAnimator(null);
        grantButton.setMinimumHeight(dp(48));
        grantButton.setGravity(Gravity.CENTER);
        grantButton.setOnClickListener(v -> requestMissingPermissions());
        LinearLayout.LayoutParams grantLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(48)
        );
        grantLp.topMargin = dp(10);
        root.addView(grantButton, grantLp);

        setContentView(scroll);
    }

    private void refreshUi() {
        boolean connected = SyncForegroundService.isCloudConnected();
        connectionValueView.setText(SyncForegroundService.getStatusText());
        connectionValueView.setTextColor(connected ? COLOR_ACCENT : COLOR_INK);

        tokenValueView.setText(TokenStore.isProvisioned(this)
                ? "Provisioned in Keystore"
                : "Pending USB provisioning");

        long lastSync = SyncForegroundService.getLastSyncMs();
        lastSyncValueView.setText(lastSync > 0L
                ? DateFormat.getTimeInstance(DateFormat.MEDIUM).format(new Date(lastSync))
                : "Not synced yet");

        List<SimDirectory.SimEntry> sims = SimDirectory.listActiveSims(this);
        if (sims.isEmpty()) {
            simsListView.setText("No active SIM metadata available");
        } else {
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < sims.size(); i++) {
                SimDirectory.SimEntry sim = sims.get(i);
                if (i > 0) {
                    sb.append('\n');
                }
                sb.append("SIM ").append(sim.slotIndex + 1)
                        .append(": ").append(sim.carrier)
                        .append(" (subId ").append(sim.subId).append(')');
            }
            simsListView.setText(sb.toString());
        }

        boolean listenerEnabled = isNotificationListenerEnabled();
        if (listenerEnabled) {
            listenerStatusView.setText(SyncNotificationListener.isListenerBound()
                    ? "Enabled (Connected)"
                    : "Enabled (Connecting)");
            listenerStatusView.setTextColor(COLOR_ACCENT);
            enableListenerButton.setVisibility(View.GONE);
        } else {
            listenerStatusView.setText("Not Enabled");
            listenerStatusView.setTextColor(COLOR_INK);
            enableListenerButton.setVisibility(View.VISIBLE);
        }

        int allowedCount = AllowedAppsStore.getEnabledCount(this);
        allowedCountView.setText(allowedCount + " app(s) selected");

        List<String> missing = missingPermissions();
        if (missing.isEmpty()) {
            permissionsValueView.setText("All SMS, call log, phone state, and contact permissions granted");
            grantButton.setVisibility(View.GONE);
        } else {
            permissionsValueView.setText("Missing " + missing.size() + " permission(s): " + String.join(", ", missing));
            grantButton.setVisibility(View.VISIBLE);
        }
    }

    private boolean isNotificationListenerEnabled() {
        String flat = Settings.Secure.getString(getContentResolver(), "enabled_notification_listeners");
        if (flat == null || flat.isEmpty()) {
            return false;
        }
        String target = getPackageName() + "/" + SyncNotificationListener.class.getName();
        String shortTarget = getPackageName() + "/.SyncNotificationListener";
        return flat.contains(target) || flat.contains(shortTarget);
    }

    private List<String> missingPermissions() {
        List<String> required = new ArrayList<>();
        required.add(Manifest.permission.RECEIVE_SMS);
        required.add(Manifest.permission.READ_SMS);
        required.add(Manifest.permission.SEND_SMS);
        required.add(Manifest.permission.READ_PHONE_STATE);
        required.add(Manifest.permission.READ_CALL_LOG);
        required.add(Manifest.permission.READ_CONTACTS);
        required.add(Manifest.permission.READ_PHONE_NUMBERS);
        if (Build.VERSION.SDK_INT >= 33) {
            required.add(Manifest.permission.POST_NOTIFICATIONS);
        }

        List<String> missing = new ArrayList<>();
        for (String perm : required) {
            if (checkSelfPermission(perm) != PackageManager.PERMISSION_GRANTED) {
                int dot = perm.lastIndexOf('.');
                missing.add(dot >= 0 ? perm.substring(dot + 1) : perm);
            }
        }
        return missing;
    }

    private void requestMissingPermissions() {
        List<String> full = new ArrayList<>();
        String[] all = new String[]{
                Manifest.permission.RECEIVE_SMS,
                Manifest.permission.READ_SMS,
                Manifest.permission.SEND_SMS,
                Manifest.permission.READ_PHONE_STATE,
                Manifest.permission.READ_CALL_LOG,
                Manifest.permission.READ_CONTACTS,
                Manifest.permission.READ_PHONE_NUMBERS,
                Manifest.permission.POST_NOTIFICATIONS
        };
        for (String perm : all) {
            if (Manifest.permission.POST_NOTIFICATIONS.equals(perm) && Build.VERSION.SDK_INT < 33) {
                continue;
            }
            if (checkSelfPermission(perm) != PackageManager.PERMISSION_GRANTED) {
                full.add(perm);
            }
        }
        if (!full.isEmpty()) {
            requestPermissions(full.toArray(new String[0]), REQ_PERMISSIONS);
        }
    }

    private void startCloudService(boolean syncNow) {
        Intent svc = new Intent(this, SyncForegroundService.class);
        if (syncNow) {
            svc.setAction(SyncForegroundService.ACTION_SYNC_NOW);
        }
        startForegroundService(svc);
    }

    private LinearLayout makeCard(LinearLayout parent) {
        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(16), dp(14), dp(16), dp(14));
        card.setBackground(makeRoundedDrawable(COLOR_SURFACE, COLOR_BORDER, dp(4)));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
        );
        lp.bottomMargin = dp(12);
        parent.addView(card, lp);
        return card;
    }

    private void addSectionHeading(LinearLayout card, String text) {
        TextView heading = new TextView(this);
        heading.setText(text);
        heading.setTextColor(COLOR_MUTED);
        heading.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        heading.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
        );
        lp.bottomMargin = dp(8);
        card.addView(heading, lp);
    }

    private TextView addKeyValueRow(LinearLayout card, String label) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout.LayoutParams rowLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
        );
        rowLp.bottomMargin = dp(6);

        TextView labelView = new TextView(this);
        labelView.setText(label);
        labelView.setTextColor(COLOR_MUTED);
        labelView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        LinearLayout.LayoutParams leftLp = new LinearLayout.LayoutParams(
                0,
                LinearLayout.LayoutParams.WRAP_CONTENT,
                0.38f
        );
        row.addView(labelView, leftLp);

        TextView valView = new TextView(this);
        valView.setTextColor(COLOR_INK);
        valView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        LinearLayout.LayoutParams rightLp = new LinearLayout.LayoutParams(
                0,
                LinearLayout.LayoutParams.WRAP_CONTENT,
                0.62f
        );
        row.addView(valView, rightLp);

        card.addView(row, rowLp);
        return valView;
    }

    private GradientDrawable makeRoundedDrawable(int fillColor, int strokeColor, int radiusPx) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(fillColor);
        d.setCornerRadius(radiusPx);
        if (strokeColor != 0) {
            d.setStroke(dp(1), strokeColor);
        }
        return d;
    }

    private int dp(int value) {
        return Math.round(TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP,
                value,
                getResources().getDisplayMetrics()
        ));
    }
}
