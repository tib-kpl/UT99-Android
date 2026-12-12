package com.ast.ut99;

import java.io.*;
import java.util.*;
import java.util.zip.CRC32;
import java.util.zip.Inflater;
import java.util.zip.InflaterInputStream;

/**
 * Downloads the community "TO:AoT Fixed Pack" and installs its Tactical Ops 3.5 game folder
 * (data only; nothing from it is ever executed) as a separate game root next to Unreal
 * Tournament. Tactical Ops replaces core packages (Botpack, UMenu...) under their UT99 names, so
 * it can never share the UT99 System folder; the two games therefore live in different folders
 * and the launcher only switches which one is active.
 */
final class Ut99TacticalOpsInstaller {
    static final String URL = "https://mirror.tactical-ops.eu/client-patches/custom-clients/TO-Fixed-Pack-v469e.zip";
    static final long SIZE = 752100803L;
    static final String SHA256 = "2b2853545dd47b6b85c89f7199bfd1d9d0f4c6a86441da10783c6825fdaf6810";
    private static final String PREFIX = "TacticalOps/TO350/";
    private static final long MAX_EXPANDED = 1500L * 1024 * 1024;

    private Ut99TacticalOpsInstaller() {}

    static void install(File cache, File destination, Ut99GotyInstaller.Progress progress) throws Exception {
        boolean inPlace = destination.isDirectory();
        String[] existing = inPlace ? destination.list() : null;
        if ((destination.exists() && !inPlace) || (inPlace && (existing == null || existing.length > 0)))
            throw new IOException("Choose an empty or new folder; existing files are preserved");
        Ut99GotyInstaller.mkdir(cache);
        File zip = new File(cache, "TO-Fixed-Pack-v469e.zip");
        if (!zip.isFile() && cache.getUsableSpace() > 0 && cache.getUsableSpace() < SIZE + 64L * 1024 * 1024)
            throw new IOException("Not enough internal space for the download");
        Ut99GotyInstaller.download(URL, zip, SIZE, "SHA-256", SHA256, "Tactical Ops", progress);

        File parent = inPlace ? destination.getCanonicalFile() : destination.getCanonicalFile().getParentFile();
        Ut99GotyInstaller.mkdir(parent);
        if (parent.getUsableSpace() > 0 && parent.getUsableSpace() < 1000L * 1024 * 1024)
            throw new IOException("At least 1 GB free is required at the destination");
        File stage = new File(parent, ".to-install-" + UUID.randomUUID());
        Ut99GotyInstaller.mkdir(stage);
        try {
            extract(zip, stage, progress);
            if (!UT99Paths.isTacticalOpsRoot(stage) || !UT99Paths.hasLaunchableGameData(stage))
                throw new IOException("Installed Tactical Ops data failed validation");
            Ut99GotyInstaller.write(new File(stage, ".to-install-source"),
                    "TO:AoT Fixed Pack v469e (TO 3.5)\n".getBytes("UTF-8"));
            if (inPlace) {
                File[] staged = stage.listFiles();
                if (staged == null) throw new IOException("Cannot finalize installation");
                for (File file : staged)
                    if (!file.renameTo(new File(destination, file.getName()))) throw new IOException("Cannot finalize installation");
                if (!stage.delete()) throw new IOException("Cannot remove temporary installation folder");
            } else if (destination.exists() || !stage.renameTo(destination)) throw new IOException("Cannot finalize installation");
        } finally { if (stage.exists()) Ut99GotyInstaller.removeOwnedStage(stage); }
        zip.delete();
        progress.update("OK", 100);
    }

    private static final class Entry {
        String name; int method; long compressed, size, offset, crc;
    }

    private static int u16(byte[] b, int o) { return (b[o] & 255) | (b[o + 1] & 255) << 8; }
    private static long u32(byte[] b, int o) { return (u16(b, o) | (long) u16(b, o + 2) << 16); }

    private static List<Entry> directory(RandomAccessFile file) throws IOException {
        long length = file.length();
        int tail = (int) Math.min(length, 65557);
        byte[] end = new byte[tail];
        file.seek(length - tail);
        file.readFully(end);
        int at = -1;
        for (int i = tail - 22; i >= 0; i--)
            if (u32(end, i) == 0x06054b50L) { at = i; break; }
        if (at < 0) throw new IOException("Not a zip archive");
        int count = u16(end, at + 10);
        long size = u32(end, at + 12), offset = u32(end, at + 16);
        if (count == 0xFFFF || size == 0xFFFFFFFFL || offset == 0xFFFFFFFFL || size > 64L * 1024 * 1024)
            throw new IOException("Unsupported archive layout");
        byte[] cd = new byte[(int) size];
        file.seek(offset);
        file.readFully(cd);
        List<Entry> entries = new ArrayList<>();
        int p = 0;
        for (int i = 0; i < count; i++) {
            if (p + 46 > cd.length || u32(cd, p) != 0x02014b50L) throw new IOException("Corrupt archive directory");
            Entry e = new Entry();
            e.method = u16(cd, p + 10);
            e.crc = u32(cd, p + 16);
            e.compressed = u32(cd, p + 20);
            e.size = u32(cd, p + 24);
            int nameLen = u16(cd, p + 28), extraLen = u16(cd, p + 30), commentLen = u16(cd, p + 32);
            e.offset = u32(cd, p + 42);
            e.name = new String(cd, p + 46, nameLen, "UTF-8").replace('\\', '/');
            entries.add(e);
            p += 46 + nameLen + extraLen + commentLen;
        }
        return entries;
    }

    /** Reads exactly {@code remaining} bytes of the archive starting at the current position. */
    private static final class Bounded extends InputStream {
        private final RandomAccessFile file; private long remaining;
        private final byte[] buffer = new byte[1 << 16]; private int pos, len;
        Bounded(RandomAccessFile file, long remaining) { this.file = file; this.remaining = remaining; }
        @Override public int read() throws IOException {
            if (pos == len && !fill()) return -1;
            return buffer[pos++] & 255;
        }
        @Override public int read(byte[] b, int off, int n) throws IOException {
            if (pos == len && !fill()) return -1;
            int c = Math.min(n, len - pos);
            System.arraycopy(buffer, pos, b, off, c);
            pos += c;
            return c;
        }
        private boolean fill() throws IOException {
            if (remaining <= 0) return false;
            int n = file.read(buffer, 0, (int) Math.min(buffer.length, remaining));
            if (n <= 0) return false;
            remaining -= n; pos = 0; len = n;
            return true;
        }
    }

    static void extract(File zip, File target, Ut99GotyInstaller.Progress progress) throws IOException {
        try (RandomAccessFile file = new RandomAccessFile(zip, "r")) {
            List<Entry> all = directory(file);
            List<Entry> selected = new ArrayList<>();
            long total = 0;
            for (Entry e : all) {
                if (!e.name.startsWith(PREFIX) || e.name.endsWith("/")) continue;
                selected.add(e);
                total += e.size;
            }
            if (selected.isEmpty()) throw new IOException("Tactical Ops 3.5 files not found in the pack");
            if (total > MAX_EXPANDED) throw new IOException("Pack expansion exceeds limit");
            long done = 0; int last = -1;
            byte[] header = new byte[30];
            for (Entry e : selected) {
                Ut99GotyInstaller.checkInterrupted();
                File output = Ut99GotyInstaller.child(target, e.name.substring(PREFIX.length()));
                Ut99GotyInstaller.mkdir(output.getParentFile());
                file.seek(e.offset);
                file.readFully(header);
                if (u32(header, 0) != 0x04034b50L) throw new IOException("Corrupt archive entry");
                file.seek(e.offset + 30 + u16(header, 26) + u16(header, 28));
                InputStream raw = new Bounded(file, e.compressed);
                CRC32 crc = new CRC32();
                long written = 0;
                try (OutputStream out = new FileOutputStream(output)) {
                    OutputStream sink = new OutputStream() {
                        @Override public void write(int b) throws IOException { out.write(b); crc.update(b); }
                        @Override public void write(byte[] b, int off, int n) throws IOException { out.write(b, off, n); crc.update(b, off, n); }
                    };
                    if (e.method == 9) written = Ut99Deflate64.inflate(raw, sink);
                    else {
                        InputStream in = e.method == 8 ? new InflaterInputStream(raw, new Inflater(true), 1 << 16)
                                : e.method == 0 ? raw : null;
                        if (in == null) throw new IOException("Unsupported compression method " + e.method);
                        byte[] buffer = new byte[1 << 16]; int n;
                        while ((n = in.read(buffer)) != -1) { Ut99GotyInstaller.checkInterrupted(); sink.write(buffer, 0, n); written += n; }
                    }
                }
                if (written != e.size || crc.getValue() != e.crc) throw new IOException("Corrupt file in the pack: " + e.name);
                done += e.size;
                int percent = (int) (done * 100 / Math.max(1, total));
                if (percent != last) { progress.update("Tactical Ops", percent); last = percent; }
            }
        }
    }
}
