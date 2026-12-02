package com.dotfiles.termuxomp;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;

public final class CommandResultReceiver extends BroadcastReceiver {
    static final String ACTION = "com.dotfiles.termuxomp.action.COMMAND_RESULT";

    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null || !ACTION.equals(intent.getAction())) return;
        Uri data = intent.getData();
        String id = data == null ? null : data.getLastPathSegment();
        if (id == null) return;
        MainActivity.commandResult(id, intent.getBundleExtra("result"));
    }
}
