package app.carryone;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.text.Editable;
import android.text.TextWatcher;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.BaseAdapter;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.Switch;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

public final class AllowedAppsActivity extends Activity {
    private static final int COLOR_BG = Color.parseColor("#F7F5F0");
    private static final int COLOR_SURFACE = Color.parseColor("#FFFFFF");
    private static final int COLOR_BORDER = Color.parseColor("#DDD9D0");
    private static final int COLOR_INK = Color.parseColor("#1C1B18");
    private static final int COLOR_MUTED = Color.parseColor("#5A5751");
    private static final int COLOR_ACCENT = Color.parseColor("#1F5C5B");

    private final List<AllowedAppsStore.AppItem> allApps = new ArrayList<>();
    private final List<AllowedAppsStore.AppItem> filteredApps = new ArrayList<>();
    private AppAdapter adapter;
    private Button filterToggleButton;
    private TextView countSummaryView;
    private String searchQuery = "";
    private boolean selectedOnly = false;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        buildUi();
        reloadApps();
    }

    private void buildUi() {
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(COLOR_BG);
        root.setPadding(dp(16), dp(18), dp(16), dp(16));

        LinearLayout header = new LinearLayout(this);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams hdrLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
        );
        hdrLp.bottomMargin = dp(12);

        Button backBtn = new Button(this);
        backBtn.setText("Back");
        backBtn.setAllCaps(false);
        backBtn.setTextColor(COLOR_INK);
        backBtn.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        backBtn.setBackground(makeRoundedDrawable(COLOR_SURFACE, COLOR_BORDER, dp(4)));
        backBtn.setStateListAnimator(null);
        backBtn.setMinimumHeight(dp(48));
        backBtn.setMinimumWidth(dp(72));
        backBtn.setOnClickListener(v -> finish());
        header.addView(backBtn);

        TextView title = new TextView(this);
        title.setText("Notification Apps");
        title.setTextColor(COLOR_INK);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
        title.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        LinearLayout.LayoutParams titleLp = new LinearLayout.LayoutParams(
                0,
                LinearLayout.LayoutParams.WRAP_CONTENT,
                1.0f
        );
        titleLp.leftMargin = dp(12);
        header.addView(title, titleLp);

        root.addView(header, hdrLp);

        LinearLayout controls = new LinearLayout(this);
        controls.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout.LayoutParams ctrlLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
        );
        ctrlLp.bottomMargin = dp(8);

        EditText searchInput = new EditText(this);
        searchInput.setHint("Filter apps...");
        searchInput.setHintTextColor(COLOR_MUTED);
        searchInput.setTextColor(COLOR_INK);
        searchInput.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        searchInput.setSingleLine(true);
        searchInput.setPadding(dp(12), dp(10), dp(12), dp(10));
        searchInput.setBackground(makeRoundedDrawable(COLOR_SURFACE, COLOR_BORDER, dp(4)));
        searchInput.setMinimumHeight(dp(48));
        searchInput.addTextChangedListener(new TextWatcher() {
            @Override
            public void beforeTextChanged(CharSequence s, int start, int count, int after) {}

            @Override
            public void onTextChanged(CharSequence s, int start, int before, int count) {
                searchQuery = s != null ? s.toString().trim().toLowerCase(Locale.US) : "";
                applyFilter();
            }

            @Override
            public void afterTextChanged(Editable s) {}
        });
        LinearLayout.LayoutParams searchLp = new LinearLayout.LayoutParams(
                0,
                dp(48),
                1.0f
        );
        searchLp.rightMargin = dp(8);
        controls.addView(searchInput, searchLp);

        filterToggleButton = new Button(this);
        filterToggleButton.setText("Selected Only");
        filterToggleButton.setAllCaps(false);
        filterToggleButton.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        filterToggleButton.setStateListAnimator(null);
        filterToggleButton.setMinimumHeight(dp(48));
        filterToggleButton.setPadding(dp(12), 0, dp(12), 0);
        filterToggleButton.setOnClickListener(v -> {
            selectedOnly = !selectedOnly;
            updateFilterButtonStyle();
            applyFilter();
        });
        updateFilterButtonStyle();
        controls.addView(filterToggleButton);

        root.addView(controls, ctrlLp);

        countSummaryView = new TextView(this);
        countSummaryView.setTextColor(COLOR_MUTED);
        countSummaryView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        LinearLayout.LayoutParams cntLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
        );
        cntLp.bottomMargin = dp(8);
        root.addView(countSummaryView, cntLp);

        ListView listView = new ListView(this);
        listView.setBackground(makeRoundedDrawable(COLOR_SURFACE, COLOR_BORDER, dp(4)));
        listView.setDividerHeight(dp(1));
        adapter = new AppAdapter();
        listView.setAdapter(adapter);
        LinearLayout.LayoutParams listLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                0,
                1.0f
        );
        root.addView(listView, listLp);

        setContentView(root);
    }

    private void reloadApps() {
        allApps.clear();
        allApps.addAll(AllowedAppsStore.listLaunchableApps(this));
        applyFilter();
    }

    private void applyFilter() {
        filteredApps.clear();
        int enabledCount = 0;
        for (AllowedAppsStore.AppItem item : allApps) {
            if (item.enabled) {
                enabledCount++;
            }
            if (selectedOnly && !item.enabled) {
                continue;
            }
            if (!searchQuery.isEmpty()) {
                boolean matchName = item.appName.toLowerCase(Locale.US).contains(searchQuery);
                boolean matchPkg = item.packageName.toLowerCase(Locale.US).contains(searchQuery);
                if (!matchName && !matchPkg) {
                    continue;
                }
            }
            filteredApps.add(item);
        }
        countSummaryView.setText(enabledCount + " selected out of " + allApps.size() + " installed apps");
        adapter.notifyDataSetChanged();
    }

    private void updateFilterButtonStyle() {
        if (selectedOnly) {
            filterToggleButton.setTextColor(Color.WHITE);
            filterToggleButton.setBackground(makeRoundedDrawable(COLOR_ACCENT, 0, dp(4)));
        } else {
            filterToggleButton.setTextColor(COLOR_INK);
            filterToggleButton.setBackground(makeRoundedDrawable(COLOR_SURFACE, COLOR_BORDER, dp(4)));
        }
    }

    private final class AppAdapter extends BaseAdapter {
        @Override
        public int getCount() {
            return filteredApps.size();
        }

        @Override
        public AllowedAppsStore.AppItem getItem(int position) {
            return filteredApps.get(position);
        }

        @Override
        public long getItemId(int position) {
            return position;
        }

        @Override
        public View getView(int position, View convertView, ViewGroup parent) {
            RowHolder holder;
            if (convertView == null) {
                LinearLayout row = new LinearLayout(AllowedAppsActivity.this);
                row.setOrientation(LinearLayout.HORIZONTAL);
                row.setGravity(Gravity.CENTER_VERTICAL);
                row.setPadding(dp(14), dp(10), dp(14), dp(10));
                row.setMinimumHeight(dp(56));

                LinearLayout texts = new LinearLayout(AllowedAppsActivity.this);
                texts.setOrientation(LinearLayout.VERTICAL);

                TextView nameView = new TextView(AllowedAppsActivity.this);
                nameView.setTextColor(COLOR_INK);
                nameView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
                texts.addView(nameView);

                TextView pkgView = new TextView(AllowedAppsActivity.this);
                pkgView.setTextColor(COLOR_MUTED);
                pkgView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
                texts.addView(pkgView);

                LinearLayout.LayoutParams textLp = new LinearLayout.LayoutParams(
                        0,
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                        1.0f
                );
                textLp.rightMargin = dp(8);
                row.addView(texts, textLp);

                Switch toggle = new Switch(AllowedAppsActivity.this);
                toggle.setMinimumWidth(dp(48));
                toggle.setMinimumHeight(dp(48));
                row.addView(toggle);

                holder = new RowHolder(row, nameView, pkgView, toggle);
                row.setTag(holder);
                convertView = row;
            } else {
                holder = (RowHolder) convertView.getTag();
            }

            final AllowedAppsStore.AppItem item = getItem(position);
            holder.nameView.setText(item.appName);
            holder.pkgView.setText(item.packageName);
            holder.toggle.setOnCheckedChangeListener(null);
            holder.toggle.setChecked(item.enabled);
            holder.toggle.setOnCheckedChangeListener((buttonView, isChecked) -> {
                item.enabled = isChecked;
                AllowedAppsStore.setAllowed(AllowedAppsActivity.this, item.packageName, item.appName, isChecked);
                Intent svc = new Intent(AllowedAppsActivity.this, SyncForegroundService.class);
                svc.setAction(SyncForegroundService.ACTION_SYNC_ALLOWED_APPS);
                startForegroundService(svc);
                applyFilter();
            });
            holder.row.setOnClickListener(v -> holder.toggle.performClick());
            return convertView;
        }
    }

    private static final class RowHolder {
        final LinearLayout row;
        final TextView nameView;
        final TextView pkgView;
        final Switch toggle;

        RowHolder(LinearLayout row, TextView nameView, TextView pkgView, Switch toggle) {
            this.row = row;
            this.nameView = nameView;
            this.pkgView = pkgView;
            this.toggle = toggle;
        }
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
