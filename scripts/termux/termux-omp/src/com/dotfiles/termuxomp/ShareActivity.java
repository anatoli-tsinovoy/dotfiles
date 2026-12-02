package com.dotfiles.termuxomp;

public final class ShareActivity extends MainActivity {
    @Override protected boolean isShareActivity() { return true; }
    @Override protected String shareMode() { return "open"; }
}
