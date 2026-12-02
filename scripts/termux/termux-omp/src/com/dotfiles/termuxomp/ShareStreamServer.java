package com.dotfiles.termuxomp;

import android.content.ContentResolver;
import android.content.res.AssetFileDescriptor;
import android.net.Uri;
import android.os.CancellationSignal;

import java.io.BufferedInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.concurrent.atomic.AtomicBoolean;

final class ShareStreamServer implements AutoCloseable {
    private static final byte[] HEX = "0123456789abcdef".getBytes(StandardCharsets.US_ASCII);
    private static final byte[] CRLF = {'\r', '\n'}, END = {'0', '\r', '\n', '\r', '\n'};
    private static final byte[] NOT_FOUND = ascii(
            "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
    private static final byte[] STREAM_HEADERS = ascii("HTTP/1.1 200 OK\r\n"
            + "Content-Type: application/octet-stream\r\nTransfer-Encoding: chunked\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n");

    private final ContentResolver resolver;
    private final Uri[] uris;
    private final String token = randomToken();
    private final ServerSocket listener;
    private final AtomicBoolean closed = new AtomicBoolean();
    private volatile Socket client;
    private volatile InputStream input;
    private volatile CancellationSignal cancellation;

    ShareStreamServer(ContentResolver resolver, Uri[] uris) throws IOException {
        this.resolver = resolver;
        this.uris = uris;
        listener = new ServerSocket();
        try {
            listener.setReuseAddress(false);
            listener.bind(new InetSocketAddress(InetAddress.getByAddress(new byte[]{127, 0, 0, 1}), 0), 4);
            listener.setSoTimeout(5 * 60 * 1000);
        } catch (IOException exception) {
            closeQuietly(listener);
            throw exception;
        }
        Thread worker = new Thread(this::serve, "termux-omp-share");
        worker.setDaemon(true);
        worker.start();
    }

    int port() { return listener.getLocalPort(); }
    String token() { return token; }

    @Override
    public void close() {
        if (!closed.compareAndSet(false, true)) return;
        closeQuietly(listener);
        if (cancellation != null) cancellation.cancel();
        closeQuietly(input);
        closeQuietly(client);
    }

    private void serve() {
        while (!closed.get()) {
            try {
                Socket socket = listener.accept();
                try (Socket request = socket) {
                    client = request;
                    if (closed.get()) return;
                    request.setSoTimeout(15_000);
                    int index = readIndex(new BufferedInputStream(request.getInputStream()));
                    if (index < 0) request.getOutputStream().write(NOT_FOUND);
                    else stream(request, uris[index]);
                } catch (IOException | RuntimeException ignored) {
                    // Without the terminal chunk curl reports a failed or truncated transfer.
                } finally {
                    client = null;
                    input = null;
                    cancellation = null;
                }
            } catch (SocketTimeoutException timeout) {
                close();
                return;
            } catch (IOException stopped) {
                return;
            }
        }
    }

    private int readIndex(InputStream in) throws IOException {
        StringBuilder line = new StringBuilder();
        boolean complete = false;
        while (line.length() < 4096) {
            int c = in.read();
            if (c < 0) throw new IOException("Missing HTTP request line.");
            if (c == '\r') {
                if (in.read() != '\n') return -1;
                complete = true;
                break;
            }
            if (c == '\n' || c < 0x20 || c > 0x7e) return -1;
            line.append((char) c);
        }
        if (!complete) return -1;
        int a = line.indexOf(" "), b = a < 0 ? -1 : line.indexOf(" ", a + 1);
        if (a < 0 || b < 0 || !"GET".equals(line.substring(0, a))) return -1;
        String version = line.substring(b + 1), path = line.substring(a + 1, b);
        if (!"HTTP/1.0".equals(version) && !"HTTP/1.1".equals(version)) return -1;
        // Consume curl's headers before replying so closing the socket doesn't
        // reset the connection with unread request bytes still in the queue.
        int endMarker = 2; // The request line already ended with CRLF.
        for (int i = 0; endMarker < 4; i++) {
            if (i == 16_384) return -1;
            int c = in.read();
            if (c < 0) return -1;
            if (c == CRLF[endMarker % 2]) endMarker++;
            else endMarker = c == '\r' ? 1 : 0;
        }
        for (int i = 0; i < uris.length; i++) if (path.equals("/" + token + "/" + i)) return i;
        return -1;
    }

    private void stream(Socket socket, Uri uri) throws IOException {
        CancellationSignal signal = new CancellationSignal();
        cancellation = signal;
        if (closed.get()) throw new IOException("The share stream was closed.");
        try (AssetFileDescriptor descriptor = resolver.openAssetFileDescriptor(uri, "r", signal)) {
            if (descriptor == null) throw new IOException("Shared content is unavailable.");
            try (InputStream source = descriptor.createInputStream()) {
                input = source;
                if (closed.get()) throw new IOException("The share stream was closed.");
                OutputStream out = socket.getOutputStream();
                out.write(STREAM_HEADERS);
                byte[] data = new byte[32 * 1024], header = new byte[12];
                while (true) {
                    int n = source.read(data);
                    if (n < 0) { out.write(END); return; }
                    if (n == 0) {
                        int c = source.read();
                        if (c < 0) { out.write(END); return; }
                        data[0] = (byte) c;
                        n = 1;
                    }
                    writeChunk(out, header, n);
                    out.write(data, 0, n);
                    out.write(CRLF);
                }
            }
        } finally {
            input = null;
            cancellation = null;
        }
    }

    private static void writeChunk(OutputStream out, byte[] header, int n) throws IOException {
        int shift = 28;
        while (shift > 0 && ((n >>> shift) & 15) == 0) shift -= 4;
        int length = 0;
        for (; shift >= 0; shift -= 4) header[length++] = HEX[(n >>> shift) & 15];
        header[length++] = '\r';
        header[length++] = '\n';
        out.write(header, 0, length);
    }

    private static byte[] ascii(String value) {
        return value.getBytes(StandardCharsets.US_ASCII);
    }

    private static String randomToken() {
        byte[] bytes = new byte[32];
        new SecureRandom().nextBytes(bytes);
        char[] digits = "0123456789abcdef".toCharArray(), token = new char[64];
        for (int i = 0; i < bytes.length; i++) {
            token[i * 2] = digits[(bytes[i] >>> 4) & 15];
            token[i * 2 + 1] = digits[bytes[i] & 15];
        }
        return new String(token);
    }

    private static void closeQuietly(AutoCloseable value) {
        if (value != null) try { value.close(); } catch (Exception ignored) { }
    }
}
