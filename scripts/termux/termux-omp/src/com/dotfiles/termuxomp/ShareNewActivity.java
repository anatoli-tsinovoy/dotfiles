package com.dotfiles.termuxomp;

public final class ShareNewActivity extends MainActivity {
    @Override protected boolean isShareActivity() { return true; }
    @Override protected String shareMode() { return "new"; }
}
