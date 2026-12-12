package com.ast.ut99;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.DownloadManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.DialogInterface;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Build;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.Locale;

/**
 * Looks for a newer GitHub release of this app at launch and offers to download
 * and install it. The build number comes from the release tag (vX.Y.Z-buildN),
 * which CI also writes into BuildConfig.BUILD_NUMBER; builds without it (local
 * ones) never check. A found update is cached so it can be offered at the next
 * launch even when the launcher activity has already handed over to the game.
 */
final class UpdateChecker {
    private static final String REPO = "tib-kpl/UT99-Android";
    private static final String PREFS = "update_checker";
    private static final long CHECK_INTERVAL_MS = 3L * 60L * 60L * 1000L;

    private UpdateChecker() {}

    static void check(final Activity activity, final int currentBuild, final String assetKey) {
        if (currentBuild <= 0) return;
        final Context app = activity.getApplicationContext();
        final SharedPreferences prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        offerCached(activity, prefs, currentBuild, false);
        long now = System.currentTimeMillis();
        if (now - prefs.getLong("last_check", 0L) < CHECK_INTERVAL_MS) return;
        new Thread(new Runnable() {
            @Override public void run() {
                try {
                    HttpURLConnection c = (HttpURLConnection) new URL("https://api.github.com/repos/" + REPO + "/releases/latest").openConnection();
                    c.setConnectTimeout(6000);
                    c.setReadTimeout(8000);
                    c.setRequestProperty("Accept", "application/vnd.github+json");
                    c.setRequestProperty("User-Agent", "UpdateChecker");
                    if (c.getResponseCode() != 200) return;
                    InputStream in = c.getInputStream();
                    ByteArrayOutputStream out = new ByteArrayOutputStream();
                    byte[] buf = new byte[8192];
                    int n;
                    while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                    in.close();
                    JSONObject release = new JSONObject(out.toString("UTF-8"));
                    String tag = release.optString("tag_name", "");
                    int at = tag.indexOf("-build");
                    if (at < 0) return;
                    String digits = tag.substring(at + 6);
                    int dot = digits.indexOf('.');
                    if (dot >= 0) digits = digits.substring(0, dot);
                    int build = Integer.parseInt(digits);
                    String url = "";
                    String name = "";
                    JSONArray assets = release.optJSONArray("assets");
                    for (int i = 0; assets != null && i < assets.length(); i++) {
                        JSONObject a = assets.getJSONObject(i);
                        String assetName = a.optString("name", "");
                        if (assetName.endsWith(".apk") && assetName.contains(assetKey)) {
                            url = a.optString("browser_download_url", "");
                            name = assetName;
                            break;
                        }
                    }
                    prefs.edit().putLong("last_check", System.currentTimeMillis())
                            .putInt("latest_build", build).putString("latest_tag", tag)
                            .putString("latest_url", url).putString("latest_name", name)
                            .putString("latest_page", release.optString("html_url", "")).apply();
                    activity.runOnUiThread(new Runnable() {
                        @Override public void run() { offerCached(activity, prefs, currentBuild, true); }
                    });
                } catch (Throwable ignored) {
                    // Offline, old TLS stack, rate limit: the next launch tries again.
                }
            }
        }, "update-check").start();
    }

    private static boolean french() {
        return Locale.getDefault().getLanguage().equals("fr");
    }

    // lateResult: the answer came back after the launcher was set up. Then the dialog is
    // only shown while the launcher is still the screen in front; once the game has taken
    // over, the update waits for the next launch instead of popping up in a match.
    private static void offerCached(final Activity activity, final SharedPreferences prefs, int currentBuild, boolean lateResult) {
        if (activity.isFinishing()) return;
        if (lateResult && !activity.hasWindowFocus()) return;
        final int latest = prefs.getInt("latest_build", 0);
        final String url = prefs.getString("latest_url", "");
        if (latest <= currentBuild || latest <= prefs.getInt("ignored_build", 0) || url.length() == 0) return;
        if (prefs.getInt("offered_build", 0) == latest && prefs.getBoolean("offer_open", false)) return;
        prefs.edit().putInt("offered_build", latest).putBoolean("offer_open", true).apply();
        final String tag = prefs.getString("latest_tag", "");
        final String file = prefs.getString("latest_name", "update.apk");
        final String page = prefs.getString("latest_page", "");
        final boolean fr = french();
        try {
            new AlertDialog.Builder(activity, AlertDialog.THEME_DEVICE_DEFAULT_DARK)
                    .setTitle(fr ? "Mise à jour disponible" : "Update available")
                    .setMessage(fr ? "Une nouvelle version est disponible (" + tag + "). La télécharger et l'installer maintenant ?"
                                   : "A new version is available (" + tag + "). Download and install it now?")
                    .setCancelable(false)
                    .setPositiveButton(fr ? "Mettre à jour" : "Update", new DialogInterface.OnClickListener() {
                        @Override public void onClick(DialogInterface d, int w) {
                            prefs.edit().putBoolean("offer_open", false).apply();
                            download(activity, url, file, page, fr);
                        }
                    })
                    .setNegativeButton(fr ? "Ignorer" : "Ignore", new DialogInterface.OnClickListener() {
                        @Override public void onClick(DialogInterface d, int w) {
                            prefs.edit().putInt("ignored_build", latest).putBoolean("offer_open", false).apply();
                        }
                    })
                    .show();
        } catch (Throwable t) {
            prefs.edit().putBoolean("offer_open", false).apply();
        }
    }

    private static void download(Activity activity, String url, String file, final String page, boolean fr) {
        final Context app = activity.getApplicationContext();
        try {
            final DownloadManager dm = (DownloadManager) app.getSystemService(Context.DOWNLOAD_SERVICE);
            DownloadManager.Request r = new DownloadManager.Request(Uri.parse(url));
            r.setTitle(file);
            r.setMimeType("application/vnd.android.package-archive");
            r.setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED);
            r.setDestinationInExternalFilesDir(app, null, file);
            final long id = dm.enqueue(r);
            Toast.makeText(app, fr ? "Téléchargement de la mise à jour…" : "Downloading the update…", Toast.LENGTH_LONG).show();
            BroadcastReceiver done = new BroadcastReceiver() {
                @Override public void onReceive(Context c, Intent i) {
                    if (i.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -1) != id) return;
                    try { app.unregisterReceiver(this); } catch (Throwable ignored) { }
                    Uri apk = dm.getUriForDownloadedFile(id);
                    if (apk == null) { openPage(app, page); return; }
                    try {
                        Intent install = new Intent(Intent.ACTION_VIEW);
                        install.setDataAndType(apk, "application/vnd.android.package-archive");
                        install.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_GRANT_READ_URI_PERMISSION);
                        app.startActivity(install);
                    } catch (Throwable t) {
                        openPage(app, page);
                    }
                }
            };
            IntentFilter f = new IntentFilter(DownloadManager.ACTION_DOWNLOAD_COMPLETE);
            if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(done, f, 2); // RECEIVER_EXPORTED
            else app.registerReceiver(done, f);
        } catch (Throwable t) {
            openPage(app, page);
        }
    }

    private static void openPage(Context app, String page) {
        if (page == null || page.length() == 0) return;
        try {
            app.startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(page)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        } catch (Throwable ignored) { }
    }
}
