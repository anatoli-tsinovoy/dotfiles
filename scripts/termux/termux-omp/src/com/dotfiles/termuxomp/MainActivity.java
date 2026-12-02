package com.dotfiles.termuxomp;

import android.app.Activity;
import android.app.PendingIntent;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.PersistableBundle;
import android.os.SystemClock;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.io.IOException;
import java.util.UUID;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public class MainActivity extends Activity {
    private static final String TERMUX = "com.termux";
    private static final String SERVICE = "com.termux.app.RunCommandService";
    private static final String TERMINAL = "com.termux.app.TermuxActivity";
    private static final String PERMISSION = "com.termux.permission.RUN_COMMAND";
    private static final String HELPER = "~/.local/bin/termux-omp";
    private static final String SESSION = "OMP Workspace";
    private static final String NEW_ACTION = "com.dotfiles.termuxomp.action.NEW_SESSION";
    private static final String RESULT_ACTION = CommandResultReceiver.ACTION;
    private static final int REQUEST_PERMISSION = 1;
    private static final long TIMEOUT_MS = 120_000L;
    private static final Pattern STOCK_VERSION = Pattern.compile("^0\\.(\\d+)\\.\\d+$");
    private static final String PATH = "com.termux.RUN_COMMAND_PATH";
    private static final String ARGS = "com.termux.RUN_COMMAND_ARGUMENTS";
    private static final String BACKGROUND = "com.termux.RUN_COMMAND_BACKGROUND";
    private static final String SESSION_ACTION = "com.termux.RUN_COMMAND_SESSION_ACTION";
    private static final String PENDING = "com.termux.RUN_COMMAND_PENDING_INTENT";
    private static final String SHELL_NAME = "com.termux.RUN_COMMAND_SHELL_NAME";
    private static final String SHELL_MODE = "com.termux.RUN_COMMAND_SHELL_CREATE_MODE";

    private enum Phase { PERMISSION, SHARE, READING, IMPORT_READY, IMPORT, PREPARE, PREPARING, DISPLAY, ERROR, INTERRUPTED, DONE }

    private static final class Operation {
        boolean share;
        String mode;
        Intent incoming;
        Phase phase = Phase.PERMISSION;
        boolean asked, denied, clipboardWritten, resultArrived;
        String clipboardText, id, error;
        String[] args;
        long deadline;
        Bundle result;
        ShareContent content;
        MainActivity owner;

        Operation(boolean share, String mode, Intent incoming) {
            this.share = share;
            this.mode = mode;
            this.incoming = incoming;
        }
    }

    private static Operation active;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private Runnable timeout;
    private Operation op;
    private TextView message;
    private Button button;
    private boolean resumed;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        createUi();
        Object retained = getLastNonConfigurationInstance();
        if (retained instanceof Operation) {
            op = (Operation) retained;
        } else {
            op = newOperation(getIntent());
            if (state != null) {
                op.mode = state.getString("mode", op.mode);
                op.asked = state.getBoolean("asked");
                op.denied = state.getBoolean("denied");
                Phase saved = phase(state.getString("phase"));
                if (saved == Phase.PERMISSION) op.phase = saved;
                else if (saved != null && saved != Phase.ERROR && saved != Phase.DONE) op.phase = Phase.INTERRUPTED;
            }
        }
        attach(op);
        if (running(op.phase)) scheduleTimeout(op);
        if (op.phase == Phase.INTERRUPTED) show("The OMP request was interrupted. Tap Retry to explicitly run the original action again.", true);
    }

    @Override protected void onResume() {
        super.onResume();
        resumed = true;
        if (op.resultArrived) consumeResult(op);
        advance(op);
    }

    @Override protected void onPause() { resumed = false; super.onPause(); }

    @Override public Object onRetainNonConfigurationInstance() {
        if (op != null) op.owner = null;
        cancelTimeout();
        return op;
    }

    @Override protected void onSaveInstanceState(Bundle state) {
        if (op != null) {
            state.putString("phase", op.phase.name());
            state.putString("mode", op.mode);
            state.putBoolean("asked", op.asked);
            state.putBoolean("denied", op.denied);
        }
        super.onSaveInstanceState(state);
    }

    @Override protected void onDestroy() {
        cancelTimeout();
        if (!isChangingConfigurations() && op != null) {
            op.owner = null;
            if (active == op) active = null;
            closeContent(op);
        }
        super.onDestroy();
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        if (op != null) { op.owner = null; closeContent(op); }
        cancelTimeout();
        attach(newOperation(intent));
        advance(op);
    }

    @Override public void onWindowFocusChanged(boolean focus) {
        super.onWindowFocusChanged(focus);
        if (focus && resumed) advance(op);
    }

    @Override public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if (request != REQUEST_PERMISSION || op == null) return;
        op.asked = false;
        op.denied = checkSelfPermission(PERMISSION) != PackageManager.PERMISSION_GRANTED;
        if (op.denied) show("Grant " + PERMISSION + " in Android Settings, then tap below to retry.", true);
        else advance(op);
    }

    private void createUi() {
        int p = (int) (24 * getResources().getDisplayMetrics().density + .5f);
        LinearLayout layout = new LinearLayout(this);
        layout.setOrientation(LinearLayout.VERTICAL);
        layout.setPadding(p, p, p, p);
        TextView title = new TextView(this);
        title.setText(R.string.app_name);
        title.setTextSize(24);
        layout.addView(title);
        message = new TextView(this);
        message.setTextSize(16);
        LinearLayout.LayoutParams mp = new LinearLayout.LayoutParams(-1, -2);
        mp.topMargin = p / 2;
        layout.addView(message, mp);
        button = new Button(this);
        button.setVisibility(View.GONE);
        button.setOnClickListener(v -> retryOrRequest());
        LinearLayout.LayoutParams bp = new LinearLayout.LayoutParams(-1, -2);
        bp.topMargin = p / 2;
        layout.addView(button, bp);
        setContentView(layout);
    }

    private Operation newOperation(Intent intent) {
        String action = intent == null ? null : intent.getAction();
        ComponentName c = intent == null ? null : intent.getComponent();
        boolean main = c != null && getPackageName().equals(c.getPackageName())
                && MainActivity.class.getName().equals(c.getClassName());
        if (isShareActivity() && (Intent.ACTION_SEND.equals(action) || Intent.ACTION_SEND_MULTIPLE.equals(action)))
            return new Operation(true, shareMode(), new Intent(intent));
        if (main && NEW_ACTION.equals(action)) return new Operation(false, "new", null);
        if (main && Intent.ACTION_MAIN.equals(action)) return new Operation(false, "open", null);
        Operation invalid = new Operation(false, "open", null);
        invalid.phase = Phase.ERROR;
        invalid.error = "Open omp from its launcher, use New OMP session, or choose a share action.";
        return invalid;
    }

    protected boolean isShareActivity() { return false; }
    protected String shareMode() { return "open"; }

    private void attach(Operation next) {
        op = next;
        op.owner = this;
        active = op;
    }

    private void advance(Operation current) {
        if (current == null || current != op || current != active) return;
        if (current.phase == Phase.ERROR) { show(current.error, false); return; }
        if (current.phase == Phase.INTERRUPTED) {
            show("The OMP request was interrupted. Tap Retry to explicitly run the original action again.", true);
            return;
        }
        if (!resumed || !hasWindowFocus()) return;
        String error = termuxError();
        if (error != null) { show(error, false); return; }
        if (checkSelfPermission(PERMISSION) != PackageManager.PERMISSION_GRANTED) {
            if (current.denied || current.asked) {
                show("Grant " + PERMISSION + " to continue. Tap below if the permission prompt did not appear.", true);
            } else {
                current.asked = true;
                show("Android will ask permission to run the fixed OMP helper in Termux.", false);
                requestPermissions(new String[]{PERMISSION}, REQUEST_PERMISSION);
            }
            return;
        }
        current.asked = current.denied = false;
        if (current.phase == Phase.PERMISSION) current.phase = current.share ? Phase.SHARE : Phase.PREPARE;
        if (current.phase == Phase.SHARE) openShare(current);
        else if (current.phase == Phase.IMPORT_READY) sendBackground(current, current.args, Phase.IMPORT);
        else if (current.phase == Phase.PREPARE) sendBackground(current, new String[]{"prepare", current.mode}, Phase.PREPARING);
        else if (current.phase == Phase.DISPLAY) handOff(current);
        else if (running(current.phase)) show(current.phase == Phase.IMPORT ? "Importing shared items…" : "Preparing the OMP workspace…", false);
        else if (current.phase == Phase.READING) show("Reading shared items…", false);
    }

    private void openShare(Operation current) {
        current.phase = Phase.READING;
        show("Reading shared items…", false);
        Intent incoming = current.incoming;
        Context context = getApplicationContext();
        Handler main = handler;
        new Thread(() -> {
            try {
                ShareContent content = ShareContent.open(context, incoming);
                main.post(() -> shareOpened(current, content, null));
            } catch (IOException exception) {
                main.post(() -> shareOpened(current, null, exception.getMessage()));
            } catch (RuntimeException exception) {
                main.post(() -> shareOpened(current, null, "The shared content could not be read."));
            }
        }, "termux-omp-share").start();
    }

    private static void shareOpened(Operation current, ShareContent content, String error) {
        if (current != active) {
            if (content != null) content.close();
            return;
        }
        if (content == null) {
            current.phase = Phase.ERROR;
            current.error = error;
        } else if (content.text != null) {
            current.clipboardText = content.text;
            content.close();
            current.phase = Phase.PREPARE;
        } else {
            current.content = content;
            current.args = content.arguments;
            current.phase = Phase.IMPORT_READY;
        }
        if (current.owner != null) current.owner.advance(current);
    }

    private static boolean validArguments(String[] args) {
        return args != null && args.length >= 5 && (args.length - 3) % 2 == 0 && "import".equals(args[0]);
    }

    private void sendBackground(Operation current, String[] args, Phase phase) {
        String id = UUID.randomUUID().toString();
        current.id = id;
        current.deadline = SystemClock.elapsedRealtime() + TIMEOUT_MS;
        current.phase = phase;
        Intent reply = new Intent(this, CommandResultReceiver.class);
        reply.setAction(RESULT_ACTION);
        reply.setData(android.net.Uri.parse("termux-omp://result/" + id));
        int flags = PendingIntent.FLAG_ONE_SHOT | PendingIntent.FLAG_UPDATE_CURRENT;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) flags |= PendingIntent.FLAG_MUTABLE;
        Intent command = new Intent("com.termux.RUN_COMMAND");
        command.setComponent(new ComponentName(TERMUX, SERVICE));
        command.putExtra(PATH, HELPER);
        command.putExtra(ARGS, args);
        command.putExtra(BACKGROUND, true);
        command.putExtra(PENDING, PendingIntent.getBroadcast(this, 0, reply, flags));
        try {
            if (startService(command) == null) { fail(current, "Termux did not start the OMP helper. Enable external-app commands in Termux."); return; }
        } catch (SecurityException exception) {
            fail(current, "Termux denied the OMP command. Grant " + PERMISSION + " and enable external-app commands.");
            return;
        } catch (RuntimeException exception) {
            fail(current, "Android could not start the Termux helper. Reopen OMP to retry.");
            return;
        }
        show(phase == Phase.IMPORT ? "Importing shared items…" : "Preparing the OMP workspace…", false);
        scheduleTimeout(current);
    }

    private void scheduleTimeout(final Operation current) {
        cancelTimeout();
        final String id = current.id;
        timeout = () -> { if (current == active && id.equals(current.id)) fail(current, "The OMP command timed out. Retry if needed."); };
        handler.postDelayed(timeout, Math.max(0, current.deadline - SystemClock.elapsedRealtime()));
    }

    private void cancelTimeout() {
        if (timeout != null) { handler.removeCallbacks(timeout); timeout = null; }
    }

    static void commandResult(String id, Bundle result) {
        Operation current = active;
        if (current == null || !id.equals(current.id)) return;
        current.result = result == null ? new Bundle() : result;
        current.resultArrived = true;
        MainActivity owner = current.owner;
        if (owner != null) owner.runOnUiThread(() -> owner.consumeResult(current));
    }

    private void consumeResult(Operation current) {
        if (current != op || !current.resultArrived) return;
        cancelTimeout();
        Bundle result = current.result;
        current.result = null;
        current.resultArrived = false;
        current.id = null;
        int err = result.getInt("err", Integer.MIN_VALUE), exit = result.getInt("exitCode", -1);
        if (err != Activity.RESULT_OK || exit != 0) {
            String detail = result.getString("errmsg", result.getString("stderr", ""));
            fail(current, "OMP helper failed (" + err + ", exit " + exit + "). " + detail);
            return;
        }
        if (current.phase == Phase.IMPORT) {
            String paths = result.getString("stdout", "");
            int length;
            try { length = Integer.parseInt(result.getString("stdout_original_length")); }
            catch (NumberFormatException exception) { fail(current, "Termux returned an incomplete file list; nothing was copied."); return; }
            if (length != paths.length()) { fail(current, "Termux truncated the file list; nothing was copied."); return; }
            if (paths.endsWith("\n")) paths = paths.substring(0, paths.length() - 1);
            if (!validPaths(current.args, paths)) { fail(current, "Termux returned a malformed file list; nothing was copied."); return; }
            current.clipboardText = paths;
            closeContent(current);
            current.phase = Phase.PREPARE;
        } else if (current.phase == Phase.PREPARING) current.phase = Phase.DISPLAY;
        else return;
        advance(current);
    }

    private static boolean validPaths(String[] args, String output) {
        if (!validArguments(args) || output.isEmpty()) return false;
        String[] paths = output.split("\n", -1);
        if (paths.length != (args.length - 3) / 2) return false;
        for (String path : paths) if (!path.startsWith("/") || path.indexOf('\r') >= 0) return false;
        return true;
    }

    private void handOff(Operation current) {
        if (!resumed || !hasWindowFocus()) return;
        if (current.share && !current.clipboardWritten) {
            ClipboardManager clipboard = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
            if (clipboard == null) { fail(current, "Android clipboard is unavailable; Termux was not opened."); return; }
            ClipData clip = ClipData.newPlainText("OMP", current.clipboardText);
            if (Build.VERSION.SDK_INT >= 33) {
                PersistableBundle extras = new PersistableBundle();
                extras.putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true);
                clip.getDescription().setExtras(extras);
            }
            try { clipboard.setPrimaryClip(clip); }
            catch (RuntimeException exception) { fail(current, "Android could not copy this share to the clipboard."); return; }
            current.clipboardWritten = true;
        }
        Intent command = new Intent("com.termux.RUN_COMMAND");
        command.setComponent(new ComponentName(TERMUX, SERVICE));
        command.putExtra(PATH, HELPER);
        command.putExtra(ARGS, new String[]{"display"});
        command.putExtra(BACKGROUND, false);
        command.putExtra(SESSION_ACTION, "2");
        command.putExtra(SHELL_NAME, SESSION);
        command.putExtra(SHELL_MODE, "no-shell-with-name");
        try {
            if (startService(command) == null) { fail(current, "Termux did not start the named OMP terminal."); return; }
        } catch (SecurityException exception) { fail(current, "Termux denied the foreground OMP command."); return; }
        catch (RuntimeException exception) { fail(current, "Android could not start the named OMP terminal."); return; }
        Intent termux = new Intent(Intent.ACTION_MAIN);
        termux.setComponent(new ComponentName(TERMUX, TERMINAL));
        termux.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        try { startActivity(termux); }
        catch (ActivityNotFoundException | SecurityException exception) { fail(current, "The OMP command was sent, but Termux could not be brought forward."); return; }
        current.phase = Phase.DONE;
        closeContent(current);
        active = null;
        finish();
    }

    private String termuxError() {
        PackageInfo info;
        try { info = getPackageManager().getPackageInfo(TERMUX, 0); }
        catch (PackageManager.NameNotFoundException exception) { return "Termux is not installed or could not be opened."; }
        Matcher matcher = STOCK_VERSION.matcher(info.versionName == null ? "" : info.versionName);
        if (matcher.matches() && Integer.parseInt(matcher.group(1)) < 119)
            return "Termux " + info.versionName + " lacks named omp terminal support. Upgrade Termux; compatible custom builds such as 0.118.3-kitty.9 are supported.";
        return null;
    }

    private void retryOrRequest() {
        if (op.phase == Phase.INTERRUPTED) { attach(newOperation(getIntent())); advance(op); }
        else { op.asked = op.denied = false; advance(op); }
    }

    private void fail(Operation current, String text) {
        cancelTimeout();
        current.id = null;
        current.phase = Phase.ERROR;
        current.error = text;
        closeContent(current);
        if (current == op) show(text, false);
    }

    private void show(String text, boolean retry) {
        message.setText(text == null ? "The omp action could not be completed." : text);
        button.setText(op != null && op.phase == Phase.INTERRUPTED ? "Retry" : "Grant Termux command permission");
        button.setVisibility(retry ? View.VISIBLE : View.GONE);
    }

    private static boolean running(Phase phase) { return phase == Phase.IMPORT || phase == Phase.PREPARING; }
    private static void closeContent(Operation current) { if (current.content != null) { current.content.close(); current.content = null; } }

    private static Phase phase(String value) {
        if (value == null) return null;
        try { return Phase.valueOf(value); } catch (IllegalArgumentException exception) { return null; }
    }
}
