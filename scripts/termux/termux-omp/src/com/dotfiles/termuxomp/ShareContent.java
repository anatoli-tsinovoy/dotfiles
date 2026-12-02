package com.dotfiles.termuxomp;

import android.content.ClipData;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.provider.DocumentsContract;
import android.provider.OpenableColumns;
import android.system.Os;
import android.webkit.MimeTypeMap;

import java.io.File;
import java.io.IOException;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;

final class ShareContent implements AutoCloseable {
    private static final int MAX_ITEMS = 16;
    final String text;
    final String[] arguments;
    private final ShareStreamServer server;

    private ShareContent(String text, String[] arguments, ShareStreamServer server) {
        if ((text == null) == (arguments == null)) throw new IllegalArgumentException();
        this.text = text;
        this.arguments = arguments;
        this.server = server;
    }

    static ShareContent open(Context context, Intent intent) throws IOException {
        if (context == null || intent == null) throw new IOException("No share content was provided.");
        Parsed parsed;
        try {
            parsed = parse(intent);
        } catch (RuntimeException exception) {
            throw new IOException("The share data is malformed; no content was imported.", exception);
        }
        if (parsed.uris.isEmpty()) {
            String text = parsed.text == null || parsed.text.isEmpty() ? joinText(parsed.clipText) : parsed.text;
            if (parsed.malformedText || text == null || text.isEmpty()) {
                throw new IOException("This share contains no supported content.");
            }
            return new ShareContent(text, null, null);
        }

        Context app = context.getApplicationContext();
        ContentResolver resolver = (app == null ? context : app).getContentResolver();
        Uri[] uris = parsed.uris.toArray(new Uri[0]);
        String[] args = new String[3 + uris.length * 2];
        args[0] = "import";
        for (int i = 0; i < uris.length; i++) {
            String path = sharedPath(resolver, uris[i]);
            String name = displayName(resolver, uris[i]);
            if (name == null || name.isEmpty()) name = path.isEmpty()
                    ? uris[i].getLastPathSegment() : new File(path).getName();
            args[3 + i * 2] = path;
            String type = mimeType(resolver, uris[i]);
            args[4 + i * 2] = safeName(name, type == null ? intent.getType() : type);
        }
        ShareStreamServer server = new ShareStreamServer(resolver, uris);
        args[1] = Integer.toString(server.port());
        args[2] = server.token();
        return new ShareContent(null, args, server);
    }

    @Override
    public void close() {
        if (server != null) server.close();
    }

    private static Parsed parse(Intent intent) throws IOException {
        String action = intent.getAction();
        if (!Intent.ACTION_SEND.equals(action) && !Intent.ACTION_SEND_MULTIPLE.equals(action)) {
            throw new IOException("Only Android text and attachment shares are supported.");
        }
        Bundle extras = intent.getExtras();
        ArrayList<Uri> uris = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        Object stream = extras == null ? null : extras.get(Intent.EXTRA_STREAM);
        if (stream instanceof Uri) addUri((Uri) stream, uris, seen);
        else if (stream instanceof ArrayList<?>) {
            ArrayList<?> values = (ArrayList<?>) stream;
            if (values.size() > MAX_ITEMS) throw new IOException("This share contains too many items.");
            for (Object value : values) {
                if (!(value instanceof Uri)) throw new IOException("The shared attachment data is malformed.");
                addUri((Uri) value, uris, seen);
            }
        } else if (stream != null) {
            throw new IOException("The shared attachment data is malformed.");
        }

        CharSequence extra = extras == null ? null : extras.getCharSequence(Intent.EXTRA_TEXT);
        ArrayList<String> clipText = new ArrayList<>();
        ClipData clip = intent.getClipData();
        if (uris.isEmpty() && clip != null) {
            if (clip.getItemCount() > MAX_ITEMS) throw new IOException("This share contains too many items.");
            for (int i = 0; i < clip.getItemCount(); i++) {
                ClipData.Item item = clip.getItemAt(i);
                if (item.getUri() != null) addUri(item.getUri(), uris, seen);
                if (item.getText() != null) {
                    String value = item.getText().toString();
                    if (!value.isEmpty() && !clipText.contains(value)) clipText.add(value);
                }
            }
        }
        return new Parsed(uris, extra == null ? null : extra.toString(), clipText,
                extras != null && extras.containsKey(Intent.EXTRA_TEXT) && extra == null);
    }

    private static void addUri(Uri uri, ArrayList<Uri> uris, Set<String> seen) throws IOException {
        String scheme = uri.getScheme();
        if (!"content".equalsIgnoreCase(scheme) && !"file".equalsIgnoreCase(scheme)) {
            throw new IOException("An attachment uses an unsupported URI scheme.");
        }
        if (seen.add(uri.normalizeScheme().toString())) {
            if (uris.size() == MAX_ITEMS) throw new IOException("This share contains too many items.");
            uris.add(uri);
        }
    }

    private static String joinText(ArrayList<String> text) {
        if (text.isEmpty()) return null;
        StringBuilder joined = new StringBuilder(text.get(0));
        for (int i = 1; i < text.size(); i++) joined.append('\n').append(text.get(i));
        return joined.toString();
    }

    private static String sharedPath(ContentResolver resolver, Uri uri) {
        try (ParcelFileDescriptor fd = resolver.openFileDescriptor(uri, "r")) {
            if (fd != null) {
                String path = sharedCandidate(Os.readlink("/proc/self/fd/" + fd.getFd()));
                if (!path.isEmpty()) return path;
            }
        } catch (Exception ignored) {
            // Pipes and virtual documents use the loopback stream instead.
        }
        if ("file".equalsIgnoreCase(uri.getScheme())) return sharedCandidate(uri.getPath());
        if (!"content".equalsIgnoreCase(uri.getScheme())
                || !"com.android.externalstorage.documents".equalsIgnoreCase(uri.getAuthority())) return "";
        try {
            String id = DocumentsContract.getDocumentId(uri);
            int colon = id.indexOf(':');
            if (colon <= 0) return "";
            String volume = id.substring(0, colon);
            String root = "primary".equalsIgnoreCase(volume) ? "/storage/emulated/0"
                    : volume.matches("[A-Fa-f0-9-]{1,128}") ? "/storage/" + volume : "";
            String relative = id.substring(colon + 1);
            if (root.isEmpty() || relative.isEmpty() || relative.startsWith("/")) return "";
            String canonicalRoot = new File(root).getCanonicalPath();
            String candidate = new File(root, relative).getCanonicalPath();
            return candidate.startsWith(canonicalRoot + "/") ? sharedCandidate(candidate) : "";
        } catch (Exception ignored) {
            return "";
        }
    }

    private static String sharedCandidate(String path) {
        if (path == null || !path.startsWith("/")) return "";
        try {
            String canonical = new File(path).getCanonicalPath(), lower = canonical.toLowerCase(Locale.ROOT);
            if (!(canonical.startsWith("/storage/") || canonical.startsWith("/sdcard/"))) return "";
            for (int i = 0; i < canonical.length(); i++) if (Character.isISOControl(canonical.charAt(i))) return "";
            if (lower.contains("/android/data/") || lower.endsWith("/android/data")
                    || lower.contains("/android/obb/") || lower.endsWith("/android/obb")) return "";
            // The companion has a URI grant, not direct storage permission.
            // Termux will verify path readability under its own storage grants.
            return canonical;
        } catch (Exception ignored) {
            return "";
        }
    }

    private static String displayName(ContentResolver resolver, Uri uri) {
        try (Cursor cursor = resolver.query(uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (cursor == null || !cursor.moveToFirst()) return null;
            int column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME);
            return column < 0 ? null : cursor.getString(column);
        } catch (RuntimeException ignored) {
            return null;
        }
    }

    private static String mimeType(ContentResolver resolver, Uri uri) {
        try { return resolver.getType(uri); } catch (RuntimeException ignored) { return null; }
    }

    private static String safeName(String value, String mime) {
        String leaf = value == null ? "" : value;
        leaf = leaf.substring(Math.max(leaf.lastIndexOf('/'), leaf.lastIndexOf('\\')) + 1);
        StringBuilder safe = new StringBuilder();
        for (int i = 0; i < leaf.length() && safe.length() < 110; i++) {
            char c = leaf.charAt(i);
            boolean asciiAlnum = c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9';
            safe.append(asciiAlnum || c == '.' || c == '-' || c == '_' ? c : '_');
        }
        while (safe.length() > 0 && safe.charAt(0) == '.') safe.deleteCharAt(0);
        String name = safe.length() == 0 ? "shared-file" : safe.toString();
        if (extension(name) == null && mime != null) {
            int semicolon = mime.indexOf(';');
            String type = (semicolon < 0 ? mime : mime.substring(0, semicolon)).trim().toLowerCase(Locale.ROOT);
            String ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(type);
            if (ext != null && ext.matches("[A-Za-z0-9]{1,16}")) {
                name = name.substring(0, Math.min(name.length(), 127 - ext.length())) + "." + ext;
            }
        }
        return name.length() <= 128 ? name : name.substring(0, 128);
    }

    private static String extension(String name) {
        int dot = name.lastIndexOf('.');
        if (dot <= 0 || dot == name.length() - 1) return null;
        String ext = name.substring(dot + 1);
        return ext.matches("[A-Za-z0-9]{1,16}") ? ext : null;
    }

    private static final class Parsed {
        final ArrayList<Uri> uris;
        final String text;
        final ArrayList<String> clipText;
        final boolean malformedText;
        Parsed(ArrayList<Uri> uris, String text, ArrayList<String> clipText, boolean malformedText) {
            this.uris = uris; this.text = text; this.clipText = clipText; this.malformedText = malformedText;
        }
    }
}
