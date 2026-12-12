package com.ast.ut99;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

/**
 * Minimal Deflate64 ("enhanced deflate", zip method 9) decoder. java.util.zip cannot read it and
 * the Tactical Ops pack uses it. It differs from plain deflate in three places: a 64 KiB window,
 * length symbol 285 meaning 3 + 16 extra bits, and distance symbols 30 and 31 (14 extra bits).
 * The decoder follows the structure of zlib's reference "puff" and writes straight to a stream.
 */
final class Ut99Deflate64 {
    private static final int MAX_BITS = 15;
    private static final short[] LENGTH_BASE = {3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59,
            67, 83, 99, 115, 131, 163, 195, 227, 3};
    private static final short[] LENGTH_EXTRA = {0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3,
            4, 4, 4, 4, 5, 5, 5, 5, 16};
    private static final int[] DIST_BASE = {1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
            1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577, 32769, 49153};
    private static final short[] DIST_EXTRA = {0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8,
            9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14};
    private static final int[] CODE_ORDER = {16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15};

    private static final class Huffman {
        final short[] count = new short[MAX_BITS + 1];
        final short[] symbol;
        Huffman(int symbols) { symbol = new short[symbols]; }

        /** Returns 0 for a complete code, negative for over-subscribed, positive for incomplete. */
        int build(short[] lengths, int offset, int n) {
            for (int i = 0; i <= MAX_BITS; i++) count[i] = 0;
            for (int i = 0; i < n; i++) count[lengths[offset + i]]++;
            if (count[0] == n) return 0;
            int left = 1;
            for (int len = 1; len <= MAX_BITS; len++) {
                left <<= 1;
                left -= count[len];
                if (left < 0) return left;
            }
            short[] offs = new short[MAX_BITS + 1];
            for (int len = 1; len < MAX_BITS; len++) offs[len + 1] = (short) (offs[len] + count[len]);
            for (int i = 0; i < n; i++) if (lengths[offset + i] != 0) symbol[offs[lengths[offset + i]]++] = (short) i;
            return left;
        }
    }

    private final InputStream in;
    private final byte[] inBuffer = new byte[1 << 16];
    private int inPos, inLen;
    private int bitBuffer, bitCount;
    private final byte[] window = new byte[1 << 16];
    private int windowPos;
    private final OutputStream out;
    private long written;

    private Ut99Deflate64(InputStream in, OutputStream out) {
        this.in = in;
        this.out = out;
    }

    /** Inflates one Deflate64 stream from {@code in} into {@code out}; returns the bytes written. */
    static long inflate(InputStream in, OutputStream out) throws IOException {
        Ut99Deflate64 d = new Ut99Deflate64(in, out);
        d.run();
        d.flushWindow();
        return d.written;
    }

    private int bits(int need) throws IOException {
        int value = bitBuffer;
        while (bitCount < need) {
            if (inPos == inLen) {
                inLen = in.read(inBuffer, 0, inBuffer.length);
                inPos = 0;
                if (inLen <= 0) throw new IOException("Truncated Deflate64 data");
            }
            value |= (inBuffer[inPos++] & 0xFF) << bitCount;
            bitCount += 8;
        }
        bitBuffer = need >= 32 ? 0 : value >>> need;
        bitCount -= need;
        return value & ((1 << need) - 1);
    }

    private int decode(Huffman h) throws IOException {
        int code = 0, first = 0, index = 0;
        for (int len = 1; len <= MAX_BITS; len++) {
            code |= bits(1);
            int count = h.count[len];
            if (code - count < first) return h.symbol[index + (code - first)];
            index += count;
            first += count;
            first <<= 1;
            code <<= 1;
        }
        throw new IOException("Invalid Deflate64 code");
    }

    private int pendingStart;

    private void flushWindow() throws IOException {
        if (windowPos == pendingStart) return;
        out.write(window, pendingStart, windowPos - pendingStart);
        written += windowPos - pendingStart;
        pendingStart = windowPos;
    }

    private void put(int b) throws IOException {
        window[windowPos++] = (byte) b;
        if (windowPos == window.length) {
            flushWindow();
            windowPos = 0;
            pendingStart = 0;
            wrapped = true;
        }
    }

    private boolean wrapped;

    private void copy(int length, int distance) throws IOException {
        if (distance > windowPos && !wrapped) throw new IOException("Deflate64 distance too far back");
        for (int i = 0; i < length; i++) put(window[(windowPos - distance) & 0xFFFF]);
    }

    private void run() throws IOException {
        boolean last;
        do {
            last = bits(1) == 1;
            int type = bits(2);
            if (type == 0) stored();
            else if (type == 1) fixed();
            else if (type == 2) dynamic();
            else throw new IOException("Invalid Deflate64 block");
        } while (!last);
    }

    private void stored() throws IOException {
        bitBuffer = 0;
        bitCount = 0;
        int len = bits(16);
        int inv = bits(16);
        if (len != (~inv & 0xFFFF)) throw new IOException("Corrupt stored block");
        for (int i = 0; i < len; i++) put(bits(8));
    }

    private static Huffman fixedLit, fixedDist;

    private void fixed() throws IOException {
        if (fixedLit == null) {
            short[] lengths = new short[288];
            int i = 0;
            for (; i < 144; i++) lengths[i] = 8;
            for (; i < 256; i++) lengths[i] = 9;
            for (; i < 280; i++) lengths[i] = 7;
            for (; i < 288; i++) lengths[i] = 8;
            Huffman lit = new Huffman(288);
            lit.build(lengths, 0, 288);
            short[] dl = new short[32];
            for (i = 0; i < 32; i++) dl[i] = 5;
            Huffman dist = new Huffman(32);
            dist.build(dl, 0, 32);
            fixedDist = dist;
            fixedLit = lit;
        }
        codes(fixedLit, fixedDist);
    }

    private void dynamic() throws IOException {
        int nlen = bits(5) + 257;
        int ndist = bits(5) + 1;
        int ncode = bits(4) + 4;
        if (nlen > 286 || ndist > 32) throw new IOException("Bad Deflate64 header");
        short[] lengths = new short[320];
        for (int i = 0; i < ncode; i++) lengths[CODE_ORDER[i]] = (short) bits(3);
        for (int i = ncode; i < 19; i++) lengths[CODE_ORDER[i]] = 0;
        Huffman lencode = new Huffman(19);
        if (lencode.build(lengths, 0, 19) != 0) throw new IOException("Bad code lengths code");
        short[] all = new short[nlen + ndist];
        int index = 0;
        while (index < nlen + ndist) {
            int symbol = decode(lencode);
            if (symbol < 16) {
                all[index++] = (short) symbol;
            } else {
                int len = 0, repeat;
                if (symbol == 16) {
                    if (index == 0) throw new IOException("Bad repeat");
                    len = all[index - 1];
                    repeat = 3 + bits(2);
                } else if (symbol == 17) {
                    repeat = 3 + bits(3);
                } else {
                    repeat = 11 + bits(7);
                }
                if (index + repeat > nlen + ndist) throw new IOException("Bad repeat length");
                while (repeat-- > 0) all[index++] = (short) len;
            }
        }
        if (all[256] == 0) throw new IOException("Missing end-of-block code");
        Huffman lit = new Huffman(286);
        int err = lit.build(all, 0, nlen);
        if (err < 0 || (err > 0 && nlen - lit.count[0] != 1)) throw new IOException("Bad literal code");
        Huffman dist = new Huffman(32);
        err = dist.build(all, nlen, ndist);
        if (err < 0 || (err > 0 && ndist - dist.count[0] != 1)) throw new IOException("Bad distance code");
        codes(lit, dist);
    }

    private void codes(Huffman lit, Huffman dist) throws IOException {
        int symbol;
        do {
            symbol = decode(lit);
            if (symbol < 256) {
                put(symbol);
            } else if (symbol > 256) {
                symbol -= 257;
                if (symbol >= 29) throw new IOException("Bad length symbol");
                int len = LENGTH_BASE[symbol] + bits(LENGTH_EXTRA[symbol]);
                int dsym = decode(dist);
                if (dsym >= 32) throw new IOException("Bad distance symbol");
                int distance = DIST_BASE[dsym] + bits(DIST_EXTRA[dsym]);
                copy(len, distance);
            }
        } while (symbol != 256);
    }
}
