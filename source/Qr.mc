import Toybox.Lang;

//! A QR module matrix: `size` x `size` bytes, 1 for a dark module.
(:glance)
class QrMatrix {
    //! From this size on (version 9) a symbol comes with its runs. Smaller ones are cheap enough
    //! to draw straight from the modules.
    static const RUNS_FROM_SIZE = 53;

    public var size as Number;
    public var modules as ByteArray;
    //! The dark modules of a large symbol as horizontal runs, three bytes each: row, column and
    //! length. Finding the runs while drawing costs more than the strictest watchdog allows.
    public var runs as ByteArray?;

    function initialize(side as Number) {
        size = side;
        modules = new [side * side]b;
    }

    function get(x as Number, y as Number) as Number {
        return modules[y * size + x];
    }

    function set(x as Number, y as Number, dark as Number) as Void {
        modules[y * size + x] = dark;
    }
}

//! QR code generator: byte mode, error-correction level M, versions 1-12.
//!
//! Generating on the watch removes the network from the critical path and sidesteps Garmin bug
//! CIQQA-3382, where `makeImageRequest` is proxied through Garmin's image service and returns
//! 404 for domains it cannot fetch.
//!
//! Byte mode only. Numeric and alphanumeric modes would pack some payloads into a smaller
//! symbol, but byte mode is always valid and covers every input the settings editor accepts.
//! Version 12 at level M holds 290 data codewords, comfortably past the 256-character limit.
//!
//! Level M corrects ~15% damage, which is the right trade-off on a watch: enough resilience for
//! a scanner reading a curved, glare-prone screen without shrinking the modules as Q or H would.
//!
//! The tables are the standard ones and are checked against reference output from
//! github.com/skip2/go-qrcode, the library the server-side generator uses.
//!
//! App only: the glance draws matrices the app has cached and never builds one.
(:app)
module Qr {

    const MAX_VERSION = 12;
    const MODE_BYTE = 4;

    //! Per version: total data codewords, EC codewords per block, then the two block groups as
    //! (count, data codewords each). Group 2 is absent when its count is 0.
    const VERSIONS = [
        [ 16, 10, 1, 16, 0,  0],  // v1, 21x21
        [ 28, 16, 1, 28, 0,  0],  // v2, 25x25
        [ 44, 26, 1, 44, 0,  0],  // v3, 29x29
        [ 64, 18, 2, 32, 0,  0],  // v4, 33x33
        [ 86, 24, 2, 43, 0,  0],  // v5, 37x37
        [108, 16, 4, 27, 0,  0],  // v6, 41x41
        [124, 18, 4, 31, 0,  0],  // v7, 45x45
        [154, 22, 2, 38, 2, 39],  // v8, 49x49
        [182, 22, 3, 36, 2, 37],  // v9, 53x53
        [216, 26, 4, 43, 1, 44],  // v10, 57x57
        [254, 30, 1, 50, 4, 51],  // v11, 61x61
        [290, 22, 6, 36, 2, 37]   // v12, 65x65
    ];

    //! Alignment pattern centre coordinates, indexed by version - 1.
    const ALIGNMENT = [
        [],
        [6, 18],
        [6, 22],
        [6, 26],
        [6, 30],
        [6, 34],
        [6, 22, 38],
        [6, 24, 42],
        [6, 26, 46],
        [6, 28, 50],
        [6, 30, 54],
        [6, 32, 58]
    ];

    //! 15-bit format information for level M, indexed by mask. BCH(15,5) plus the 0x5412 mask,
    //! precomputed because it never changes.
    const FORMAT_INFO = [
        0x5412, 0x5125, 0x5E7C, 0x5B4B, 0x45F9, 0x40CE, 0x4F97, 0x4AA0
    ];

    //! 18-bit version information, required from version 7. Indexed by version - 7.
    const VERSION_INFO = [
        0x07C94, 0x085BC, 0x09A99, 0x0A4D3, 0x0BBF6, 0x0C762
    ];

    // ------------------------------------------------------------------ entry point

    //! Build the matrix for `text`, or null when it does not fit in version 12.
    function encode(text as String) as QrMatrix? {
        return encodeWithMask(text, -1);
    }

    //! As `encode`, but with the mask forced. Any mask produces a valid symbol -- the choice is
    //! recorded in the format bits -- so this exists to let tests compare against a reference
    //! encoder's output without depending on both picking the same mask.
    //!
    //! Runs `QrBuilder` to the end in one go, so what the tests check is what ships.
    function encodeWithMask(text as String, forcedMask as Number) as QrMatrix? {
        var builder = new QrBuilder(text);
        builder.forcedMask = forcedMask;
        while (!builder.advance()) {}
        return builder.failed ? null : builder.matrix;
    }

    //! The smallest version whose data capacity holds `byteCount`, or -1 if none does.
    function chooseVersion(byteCount as Number) as Number {
        for (var version = 1; version <= MAX_VERSION; version++) {
            var capacityBits = (VERSIONS[version - 1] as Array)[0] * 8;
            var neededBits = 4 + countBits(version) + (byteCount * 8);
            if (neededBits <= capacityBits) { return version; }
        }
        return -1;
    }

    //! The character-count field is 8 bits up to version 9 and 16 bits from version 10.
    function countBits(version as Number) as Number {
        return version < 10 ? 8 : 16;
    }

    // ------------------------------------------------------------------ data encoding

    //! Mode indicator, length, payload, terminator and padding.
    //!
    //! In byte mode the 4-bit mode indicator shifts everything after it by half a byte, so each
    //! codeword is the low half of one byte and the high half of the next. The four bits left at
    //! the end are followed by the four-bit terminator, which `chooseVersion` always leaves room
    //! for.
    function dataCodewords(data as ByteArray, version as Number) as ByteArray {
        var total = (VERSIONS[version - 1] as Array)[0] as Number;
        var count = data.size();
        var out = new [total]b;
        var at = 0;
        if (countBits(version) == 16) {
            out[at] = (MODE_BYTE << 4) | (count >> 12);
            at++;
            out[at] = (count >> 4) & 0xFF;
        } else {
            out[at] = (MODE_BYTE << 4) | (count >> 4);
        }
        at++;

        var carry = count & 0x0F;
        for (var i = 0; i < count; i++) {
            var value = data[i];
            out[at] = (carry << 4) | (value >> 4);
            carry = value & 0x0F;
            at++;
        }
        out[at] = carry << 4;
        at++;

        // Alternating pad bytes until the data capacity is full.
        var pad = 0xEC;
        while (at < total) {
            out[at] = pad;
            pad = pad == 0xEC ? 0x11 : 0xEC;
            at++;
        }
        return out;
    }

    //! Split the data codewords into the blocks error correction is computed over.
    function splitBlocks(data as ByteArray, version as Number) as Array<ByteArray> {
        var spec = VERSIONS[version - 1] as Array;
        var blocks = [] as Array<ByteArray>;
        var at = 0;
        for (var g = 2; g <= 4; g += 2) {
            var count = spec[g] as Number;
            var length = spec[g + 1] as Number;
            for (var b = 0; b < count; b++) {
                blocks.add(data.slice(at, at + length));
                at += length;
            }
        }
        return blocks;
    }

    //! Interleave the blocks: data codewords first, taking one from each block in turn, then the
    //! error correction the same way.
    function interleave(
        blocks as Array<ByteArray>, ecBlocks as Array<ByteArray>, ecPerBlock as Number
    ) as ByteArray {
        // Blocks of the second group are one longer than those of the first, so the last is longest.
        var longest = (blocks[blocks.size() - 1] as ByteArray).size();
        var out = new [0]b;
        for (var i = 0; i < longest; i++) {
            for (var b = 0; b < blocks.size(); b++) {
                var block = blocks[b] as ByteArray;
                if (i < block.size()) { out.add(block[i]); }
            }
        }
        for (var i = 0; i < ecPerBlock; i++) {
            for (var b = 0; b < ecBlocks.size(); b++) {
                out.add((ecBlocks[b] as ByteArray)[i]);
            }
        }
        return out;
    }

    // ------------------------------------------------------------------ matrix

    //! Everything in the symbol that does not depend on the payload. `reserved` marks the modules
    //! data must not be placed on.
    function drawPatterns(matrix as QrMatrix, reserved as ByteArray, version as Number) as Void {
        var size = matrix.size;
        drawFinder(matrix, reserved, 0, 0);
        drawFinder(matrix, reserved, size - 7, 0);
        drawFinder(matrix, reserved, 0, size - 7);
        drawAlignment(matrix, reserved, version);
        drawTiming(matrix, reserved, size);
        reserveFormat(reserved, size, version);

        // The dark module is always just above the bottom-left format area.
        matrix.set(8, size - 8, 1);
        reserved[(size - 8) * size + 8] = 1;
        if (version >= 7) { drawVersion(matrix, size, version); }
    }

    function drawFinder(matrix as QrMatrix, reserved as ByteArray, ox as Number, oy as Number) as Void {
        // The 7x7 finder plus its one-module separator, clipped to the matrix.
        for (var dy = -1; dy <= 7; dy++) {
            for (var dx = -1; dx <= 7; dx++) {
                var x = ox + dx;
                var y = oy + dy;
                if (x < 0 || y < 0 || x >= matrix.size || y >= matrix.size) { continue; }
                var onBorder = (dx == 0 || dx == 6) && dy >= 0 && dy <= 6;
                var onSide = (dy == 0 || dy == 6) && dx >= 0 && dx <= 6;
                var inCore = dx >= 2 && dx <= 4 && dy >= 2 && dy <= 4;
                matrix.set(x, y, (onBorder || onSide || inCore) ? 1 : 0);
                reserved[y * matrix.size + x] = 1;
            }
        }
    }

    function drawAlignment(matrix as QrMatrix, reserved as ByteArray, version as Number) as Void {
        var centres = ALIGNMENT[version - 1] as Array<Number>;
        var size = matrix.size;
        for (var i = 0; i < centres.size(); i++) {
            for (var j = 0; j < centres.size(); j++) {
                var cx = centres[i];
                var cy = centres[j];
                // The three corners are occupied by finder patterns.
                if (reserved[cy * size + cx] == 1) { continue; }
                for (var dy = -2; dy <= 2; dy++) {
                    for (var dx = -2; dx <= 2; dx++) {
                        var ring = (dx == -2 || dx == 2 || dy == -2 || dy == 2);
                        var centre = (dx == 0 && dy == 0);
                        matrix.set(cx + dx, cy + dy, (ring || centre) ? 1 : 0);
                        reserved[(cy + dy) * size + (cx + dx)] = 1;
                    }
                }
            }
        }
    }

    function drawTiming(matrix as QrMatrix, reserved as ByteArray, size as Number) as Void {
        for (var i = 8; i < size - 8; i++) {
            var dark = (i % 2 == 0) ? 1 : 0;
            if (reserved[6 * size + i] == 0) {
                matrix.set(i, 6, dark);
                reserved[6 * size + i] = 1;
            }
            if (reserved[i * size + 6] == 0) {
                matrix.set(6, i, dark);
                reserved[i * size + 6] = 1;
            }
        }
    }

    //! Mark the areas the format and version information will occupy so data placement skips
    //! them; the bits themselves are written after masking.
    function reserveFormat(reserved as ByteArray, size as Number, version as Number) as Void {
        for (var i = 0; i < 9; i++) {
            if (reserved[8 * size + i] == 0) { reserved[8 * size + i] = 1; }
            if (reserved[i * size + 8] == 0) { reserved[i * size + 8] = 1; }
        }
        for (var i = 0; i < 8; i++) {
            reserved[8 * size + (size - 1 - i)] = 1;
            reserved[(size - 1 - i) * size + 8] = 1;
        }
        if (version >= 7) {
            for (var i = 0; i < 6; i++) {
                for (var j = 0; j < 3; j++) {
                    reserved[i * size + (size - 11 + j)] = 1;
                    reserved[(size - 11 + j) * size + i] = 1;
                }
            }
        }
    }

    // ------------------------------------------------------------------ masking

    function maskAt(mask as Number, x as Number, y as Number) as Boolean {
        switch (mask) {
            case 0: return (y + x) % 2 == 0;
            case 1: return y % 2 == 0;
            case 2: return x % 3 == 0;
            case 3: return (y + x) % 3 == 0;
            case 4: return ((y / 2) + (x / 3)) % 2 == 0;
            case 5: return ((y * x) % 2) + ((y * x) % 3) == 0;
            case 6: return (((y * x) % 2) + ((y * x) % 3)) % 2 == 0;
            default: return (((y + x) % 2) + ((y * x) % 3)) % 2 == 0;
        }
    }

    //! Format bits are part of what a scanner sees, so a candidate is scored with them present.
    function writeFormatInto(buffer as ByteArray, size as Number, mask as Number) as Void {
        var bits = FORMAT_INFO[mask] as Number;
        for (var i = 0; i < 15; i++) {
            var bit = (bits >> i) & 1;
            if (i < 6) {
                buffer[i * size + 8] = bit;
            } else if (i == 6) {
                buffer[7 * size + 8] = bit;
            } else if (i == 7) {
                buffer[8 * size + 8] = bit;
            } else if (i == 8) {
                buffer[8 * size + 7] = bit;
            } else {
                buffer[8 * size + (14 - i)] = bit;
            }

            if (i < 8) {
                buffer[8 * size + (size - 1 - i)] = bit;
            } else {
                buffer[(size - 15 + i) * size + 8] = bit;
            }
        }
    }

    // ------------------------------------------------------------------ version

    function drawVersion(matrix as QrMatrix, size as Number, version as Number) as Void {
        var bits = VERSION_INFO[version - 7] as Number;
        for (var i = 0; i < 18; i++) {
            var bit = (bits >> i) & 1;
            var row = i / 3;
            var col = i % 3;
            matrix.set(size - 11 + col, row, bit);
            matrix.set(row, size - 11 + col, bit);
        }
    }
}

//! Reed-Solomon error correction over GF(256) with the QR primitive polynomial 0x11D.
//!
//! Multiplication goes through log/antilog tables. The bit-by-bit carry-less version is easier
//! to read but runs eight inner iterations per multiply, and with thousands of multiplies per
//! symbol that was enough to trip the Connect IQ watchdog ("Code Executed Too Long") before a
//! single code could be drawn.
//!
//! Checked against the worked example in the QR specification; an earlier attempt produced
//! plausible-looking but wrong codewords, which only a known vector caught.
(:app)
module ReedSolomon {

    var expTable as ByteArray or Null = null;
    var logTable as ByteArray or Null = null;

    function ensureTables() as Void {
        if (expTable != null) { return; }
        var exp = new [512]b;
        var log = new [256]b;
        var x = 1;
        for (var i = 0; i < 255; i++) {
            exp[i] = x;
            log[x] = i;
            x = x << 1;
            if (x >= 256) { x = (x ^ 0x11D) & 0xFF; }
        }
        for (var i = 255; i < 512; i++) { exp[i] = exp[i - 255]; }
        expTable = exp;
        logTable = log;
    }

    function multiply(a as Number, b as Number) as Number {
        if (a == 0 || b == 0) { return 0; }
        ensureTables();
        var exp = expTable as ByteArray;
        var log = logTable as ByteArray;
        return exp[log[a] + log[b]];
    }

    //! Coefficients of the divisor polynomial, highest term omitted because it is always 1.
    function divisor(degree as Number) as ByteArray {
        ensureTables();
        var exp = expTable as ByteArray;
        var log = logTable as ByteArray;

        var result = new [degree]b;
        result[degree - 1] = 1;
        var root = 1;
        for (var i = 0; i < degree; i++) {
            var logRoot = log[root];
            for (var j = 0; j < degree; j++) {
                var v = result[j];
                result[j] = v == 0 ? 0 : exp[log[v] + logRoot];
                if (j + 1 < degree) { result[j] = result[j] ^ result[j + 1]; }
            }
            root = root == 0 ? 0 : exp[log[root] + log[2]];
        }
        return result;
    }

    //! `ecCount` error-correction codewords for `data`.
    function encode(data as ByteArray, ecCount as Number) as ByteArray {
        return encodeWith(data, divisor(ecCount));
    }

    //! As `encode`, with the divisor already computed: every block of a symbol uses the same one.
    function encodeWith(data as ByteArray, div as ByteArray) as ByteArray {
        ensureTables();
        var exp = expTable as ByteArray;
        var log = logTable as ByteArray;
        var last = div.size() - 1;
        var result = new [last + 1]b;

        for (var d = 0; d < data.size(); d++) {
            var factor = data[d] ^ result[0];
            for (var i = 0; i < last; i++) { result[i] = result[i + 1]; }
            result[last] = 0;
            if (factor != 0) {
                var logFactor = log[factor];
                for (var i = 0; i <= last; i++) {
                    // No divisor coefficient is zero at the block sizes in use, but log(0) is
                    // undefined, so do not rely on it.
                    var c = div[i];
                    if (c != 0) { result[i] = result[i] ^ exp[log[c] + logFactor]; }
                }
            }
        }
        return result;
    }
}

//! Builds a QR code a slice at a time.
//!
//! Connect IQ kills an app that runs too many bytecodes without returning to the system. The
//! limit is 240,000 on most watches this app supports and 120,000 on the Forerunner 255 and 255S.
//! What a QR costs grows with its area, so no step may cover a whole symbol: scoring a single mask
//! in one slice was fine for "hello" and killed the app on an ordinary web address, leaving
//! "Generating code..." followed by the Connect IQ error screen.
//!
//! So every step does a bounded number of modules, whatever the size of the symbol, and
//! `advance()` is called from a timer until it returns true. `scripts/watchdog-test.sh` runs the
//! app on the strictest watch with the longest code it accepts.
(:app)
class QrBuilder {

    //! Modules handled per slice, by what each step costs per module.
    const PLACE_MODULES = 1200;
    const RENDER_MODULES = 1800;
    const SCORE_MODULES = 600;

    const STEP_DATA = 0;
    const STEP_EC = 1;
    const STEP_PATTERNS = 2;
    const STEP_PLACE = 3;
    const STEP_RENDER = 4;
    const STEP_SCORE = 5;
    const STEP_RUNS = 6;
    const STEP_DONE = 7;

    public var matrix as QrMatrix?;
    public var failed as Boolean = false;
    //! 0-7 to use that mask, or -1 to choose the best. Set before the first `advance()`.
    public var forcedMask as Number = -1;

    private var text as String;
    private var step as Number = 0;
    private var version as Number = -1;
    private var size as Number = 0;

    private var blocks as Array<ByteArray> = [] as Array<ByteArray>;
    private var ecBlocks as Array<ByteArray> = [] as Array<ByteArray>;
    private var divisor as ByteArray = []b;
    private var codewords as ByteArray = []b;

    //! The unmasked symbol, which modules are off limits to data, the candidate being scored and
    //! the best candidate so far.
    private var base as ByteArray = []b;
    private var reserved as ByteArray = []b;
    private var candidate as ByteArray = []b;
    private var best as ByteArray = []b;

    //! Where `placeStep` is: the right-hand column of the current pair, its direction, and the
    //! next bit to place.
    private var column as Number = 0;
    private var upward as Boolean = true;
    private var bitIndex as Number = 0;

    //! Where the mask steps are.
    private var mask as Number = 0;
    private var line as Number = 0;
    private var penalty as Number = 0;
    private var dark as Number = 0;
    private var bestPenalty as Number = -1;

    function initialize(payload as String) {
        text = payload;
    }

    //! Do one slice of work. Returns true when the matrix is ready (or has failed).
    function advance() as Boolean {
        if (failed || step == STEP_DONE) { return true; }

        try {
            if (step == STEP_DATA) {
                dataStep();
            } else if (step == STEP_EC) {
                errorCorrectionStep();
            } else if (step == STEP_PATTERNS) {
                patternsStep();
            } else if (step == STEP_PLACE) {
                placeStep();
            } else if (step == STEP_RENDER) {
                renderStep();
            } else if (step == STEP_SCORE) {
                scoreStep();
            } else {
                runsStep();
            }
        } catch (e) {
            Log.warn("[QrBuilder] generation failed: " + e.getErrorMessage());
            failed = true;
        }
        return failed || step == STEP_DONE;
    }

    private function dataStep() as Void {
        var utf8 = text.toUtf8Array();
        var length = utf8.size();
        // toUtf8Array can append a null terminator; it is not part of the payload.
        while (length > 0 && utf8[length - 1] == 0) { length--; }
        version = length == 0 ? -1 : Qr.chooseVersion(length);
        if (version < 0) {
            failed = true;
            return;
        }

        var data = new [length]b;
        for (var i = 0; i < length; i++) { data[i] = utf8[i] & 0xFF; }

        size = 17 + (4 * version);
        blocks = Qr.splitBlocks(Qr.dataCodewords(data, version), version);
        divisor = ReedSolomon.divisor((Qr.VERSIONS[version - 1] as Array)[1] as Number);
        step = STEP_EC;
    }

    //! One block per slice.
    private function errorCorrectionStep() as Void {
        ecBlocks.add(ReedSolomon.encodeWith(blocks[ecBlocks.size()] as ByteArray, divisor));
        if (ecBlocks.size() == blocks.size()) { step = STEP_PATTERNS; }
    }

    private function patternsStep() as Void {
        codewords = Qr.interleave(blocks, ecBlocks, divisor.size());
        blocks = [] as Array<ByteArray>;
        ecBlocks = [] as Array<ByteArray>;

        var symbol = new QrMatrix(size);
        reserved = new [size * size]b;
        Qr.drawPatterns(symbol, reserved, version);
        base = symbol.modules;
        candidate = new [size * size]b;
        best = new [size * size]b;

        column = size - 1;
        step = STEP_PLACE;
    }

    //! Data is placed in two-module-wide columns, right to left, alternating upwards and
    //! downwards, skipping the vertical timing pattern at column 6.
    private function placeStep() as Void {
        var symbol = base;
        var taken = reserved;
        var stream = codewords;
        var totalBits = stream.size() * 8;
        var bit = bitIndex;

        for (var done = 0; done < PLACE_MODULES && column >= 1; done += 2 * size) {
            if (column == 6) { column = 5; }
            var at = (upward ? (size - 1) * size : 0) + column;
            var stride = upward ? -size : size;
            for (var row = 0; row < size; row++) {
                if (taken[at] == 0 && bit < totalBits) {
                    symbol[at] = (stream[bit / 8] >> (7 - (bit % 8))) & 1;
                    bit++;
                }
                if (taken[at - 1] == 0 && bit < totalBits) {
                    symbol[at - 1] = (stream[bit / 8] >> (7 - (bit % 8))) & 1;
                    bit++;
                }
                at += stride;
            }
            upward = !upward;
            column -= 2;
        }

        bitIndex = bit;
        if (column < 1) { startMask(forcedMask >= 0 ? forcedMask : 0); }
    }

    private function startMask(next as Number) as Void {
        mask = next;
        line = 0;
        penalty = 0;
        dark = 0;
        step = STEP_RENDER;
    }

    //! Apply the current mask to some rows of the symbol, writing them to `candidate`.
    private function renderStep() as Void {
        var from = base;
        var taken = reserved;
        var to = candidate;
        var at = line * size;

        for (var done = 0; done < RENDER_MODULES && line < size; done += size) {
            // Every mask repeats every six columns.
            var pattern = new [6]b;
            for (var i = 0; i < 6; i++) { pattern[i] = Qr.maskAt(mask, i, line) ? 1 : 0; }

            var phase = 0;
            for (var x = 0; x < size; x++) {
                to[at] = taken[at] == 0 ? from[at] ^ pattern[phase] : from[at];
                at++;
                phase++;
                if (phase == 6) { phase = 0; }
            }
            line++;
        }
        if (line < size) { return; }

        Qr.writeFormatInto(candidate, size, mask);
        if (forcedMask >= 0) {
            best = candidate;
            finish();
            return;
        }
        line = 0;
        step = STEP_SCORE;
    }

    //! Score some lines of the candidate by the standard's four penalty rules, reading a row and
    //! the matching column together so each module is visited once per direction:
    //!
    //!  1. five or more same-coloured modules in a run
    //!  2. every 2x2 block of one colour
    //!  3. a 1011101 finder-like run with four light modules on one side, which a scanner could
    //!     mistake for a real finder, tracked as a rolling 11-bit window
    //!  4. how far the proportion of dark modules strays from half
    //!
    //! The mask is recorded in the format information, so any choice decodes; this only affects
    //! how easy the symbol is for a scanner to read.
    private function scoreStep() as Void {
        var m = candidate;
        var total = penalty;
        var darkCount = dark;

        for (var done = 0; done < SCORE_MODULES && line < size; done += size) {
            var across = line * size;
            var down = line;
            var hasNext = line < size - 1;
            var lastH = -1;
            var lastV = -1;
            var lastBelow = -1;
            var runH = 0;
            var runV = 0;
            var windowH = 0;
            var windowV = 0;

            for (var i = 0; i < size; i++) {
                var h = m[across];
                var v = m[down];
                darkCount += h;

                if (hasNext) {
                    var below = m[across + size];
                    if (h == below && h == lastH && h == lastBelow) { total += 3; }
                    lastBelow = below;
                }

                if (h == lastH) {
                    runH++;
                    if (runH == 5) { total += 3; } else if (runH > 5) { total++; }
                } else {
                    runH = 1;
                    lastH = h;
                }
                if (v == lastV) {
                    runV++;
                    if (runV == 5) { total += 3; } else if (runV > 5) { total++; }
                } else {
                    runV = 1;
                    lastV = v;
                }

                // 10111010000 and 00001011101.
                windowH = ((windowH << 1) | h) & 0x7FF;
                windowV = ((windowV << 1) | v) & 0x7FF;
                if (i >= 10) {
                    if (windowH == 0x5D0 || windowH == 0x05D) { total += 40; }
                    if (windowV == 0x5D0 || windowV == 0x05D) { total += 40; }
                }

                across++;
                down += size;
            }
            line++;
        }

        penalty = total;
        dark = darkCount;
        if (line < size) { return; }

        var percent = (dark * 100) / (size * size);
        var deviation = percent > 50 ? percent - 50 : 50 - percent;
        penalty += (deviation / 5) * 10;

        if (bestPenalty < 0 || penalty < bestPenalty) {
            bestPenalty = penalty;
            // Swap rather than copy: the old best becomes the next candidate's buffer.
            var previous = best;
            best = candidate;
            candidate = previous;
        }
        if (mask < 7) { startMask(mask + 1); } else { finish(); }
    }

    private function finish() as Void {
        var symbol = new QrMatrix(size);
        symbol.modules = best;
        matrix = symbol;
        // The working buffers are the biggest allocation here; let them go.
        base = []b;
        reserved = []b;
        candidate = []b;
        codewords = []b;
        line = 0;
        step = size >= QrMatrix.RUNS_FROM_SIZE ? STEP_RUNS : STEP_DONE;
    }

    //! Collect the runs of dark modules, some rows at a time.
    private function runsStep() as Void {
        var symbol = matrix as QrMatrix;
        var modules = symbol.modules;
        var runs = symbol.runs;
        if (runs == null) { runs = new [0]b; }

        for (var done = 0; done < RENDER_MODULES && line < size; done += size) {
            var at = line * size;
            var x = 0;
            while (x < size) {
                if (modules[at + x] == 0) { x++; continue; }
                var start = x;
                while (x < size && modules[at + x] == 1) { x++; }
                runs.add(line);
                runs.add(start);
                runs.add(x - start);
            }
            line++;
        }
        symbol.runs = runs;
        if (line == size) { step = STEP_DONE; }
    }
}
