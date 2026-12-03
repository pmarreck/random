//! Exact dice entropy accounting and canonical framing; no I/O or float math.
const std = @import("std");
const Blake3 = std.crypto.hash.Blake3;
pub const max_rolls = 4096;
pub const Mode = enum(u8) {
    os_ordered = 1,
    os_sorted = 2,
    only_ordered = 3,
    only_sorted = 4,

    pub fn only(self: Mode) bool {
        return self == .only_ordered or self == .only_sorted;
    }

    pub fn sorted(self: Mode) bool {
        return self == .os_sorted or self == .only_sorted;
    }
};

fn validShape(rolls: usize, sides: u32) bool {
    return rolls >= 1 and rolls <= max_rolls and sides >= 2;
}

pub fn parseTranscript(text: []const u8, sides: u32, output: []u32) error{InvalidArgument}!void {
    if (!validShape(output.len, sides) or text.len > output.len * 11 + 4096) return error.InvalidArgument;
    var tokens = std.mem.tokenizeAny(u8, text, " \t\r\n\x0b\x0c");
    for (output) |*face| {
        const token = tokens.next() orelse return error.InvalidArgument;
        if (token.len > 10) return error.InvalidArgument;
        for (token) |byte| if (!std.ascii.isDigit(byte)) return error.InvalidArgument;
        const value = std.fmt.parseInt(u32, token, 10) catch return error.InvalidArgument;
        if (value == 0 or value > sides) return error.InvalidArgument;
        face.* = value;
    }
    if (tokens.next() != null) return error.InvalidArgument;
}

const Big = struct {
    // N^M <= 2^(32*M); all added factors are <= M, at most M of
    // them. Bound both arbitrary integers by 44*M bits plus one.
    words: [44 * max_rolls / 32 + 1]u32 = undefined,
    len: usize = 1,

    fn one() Big {
        var n: Big = .{};
        n.words[0] = 1;
        return n;
    }

    fn multiply(self: *Big, multiplier: u32) void {
        var carry: u64 = 0;
        for (self.words[0..self.len]) |*word| {
            const product = @as(u64, word.*) * multiplier + carry;
            word.* = @truncate(product);
            carry = product >> 32;
        }
        if (carry != 0) {
            self.words[self.len] = @truncate(carry);
            self.len += 1;
        }
    }

    fn width(self: *const Big) usize {
        return self.len * 32 - @clz(self.words[self.len - 1]);
    }

    fn get(self: *const Big, index: usize) u32 {
        return if (index < self.len) self.words[index] else 0;
    }

    fn atLeastShifted(left: *const Big, right: *const Big, shift: usize) bool {
        const digits = shift / 32;
        const bits: u5 = @intCast(shift % 32);
        var index = left.len;
        while (index != 0) {
            index -= 1;
            const low = if (index >= digits) right.get(index - digits) << bits else 0;
            const high = if (bits != 0 and index > digits)
                right.get(index - digits - 1) >> (0 -% bits)
            else
                0;
            const other = low | high;
            if (left.words[index] != other) return left.words[index] > other;
        }
        return true;
    }
};

/// The ideal independent-dice floor, not a claim that actual rolls deliver it.
pub fn minBits(rolls: usize, sides: u32, sorted: bool) error{InvalidArgument}!u32 {
    if (!validShape(rolls, sides)) return error.InvalidArgument;
    var numerator = Big.one();
    for (0..rolls) |_| numerator.multiply(sides);
    if (!sorted) return @intCast(numerator.width() - 1);
    const q = rolls / sides;
    const r = rolls % sides;
    for (2..@max(2, q + 1)) |factor| {
        for (0..sides) |_| numerator.multiply(@intCast(factor));
    }
    if (q != 0) for (0..r) |_| {
        numerator.multiply(@intCast(q + 1));
    };
    var denominator = Big.one();
    for (2..rolls + 1) |factor| denominator.multiply(@intCast(factor));
    const shift = numerator.width() - denominator.width();
    return @intCast(shift - @intFromBool(!numerator.atLeastShifted(&denominator, shift)));
}

fn appendWord(hasher: *Blake3, value: u32) void {
    var buffer: [4]u8 = undefined;
    defer std.crypto.secureZero(u8, &buffer);
    std.mem.writeInt(u32, &buffer, value, .big);
    hasher.update(&buffer);
}

/// Derive a replay seed after complete validation. Optional OS bytes must
/// match the mode; sorted rolls are a private copy and the input is unchanged.
pub fn derive(mode: Mode, sides: u32, rolls: []const u32, os: ?*const [32]u8, seed: *[32]u8) error{InvalidArgument}!u32 {
    if (!validShape(rolls.len, sides) or mode.only() == (os != null)) return error.InvalidArgument;
    for (rolls) |face| if (face == 0 or face > sides) return error.InvalidArgument;
    const bits = try minBits(rolls.len, sides, mode.sorted());
    if (mode.only() and bits < 256) return error.InvalidArgument;
    var hasher = Blake3.initKdf("random dice entropy 2026-08-06 v1", .{});
    defer std.crypto.secureZero(u8, std.mem.asBytes(&hasher));
    hasher.update(&.{@intFromEnum(mode)});
    appendWord(&hasher, @intCast(rolls.len));
    appendWord(&hasher, sides);
    if (mode.sorted()) {
        var copy: [max_rolls]u32 = undefined;
        defer std.crypto.secureZero(u8, std.mem.sliceAsBytes(copy[0..rolls.len]));
        const faces = copy[0..rolls.len];
        @memcpy(faces, rolls);
        std.mem.sort(u32, faces, {}, comptime std.sort.asc(u32));
        for (faces) |face| appendWord(&hasher, face);
    } else {
        for (rolls) |face| appendWord(&hasher, face);
    }
    if (os) |bytes| hasher.update(bytes);
    hasher.final(seed);
    return bits;
}

test "independent vectors cross BLAKE3 block and chunk boundaries" {
    var actual: [32]u8 = undefined;
    var expected: [32]u8 = undefined;
    const zeros = [_]u8{0} ** 32;
    const rolls = [_]u32{ 5, 1, 20, 20, 3 };
    _ = try std.fmt.hexToBytes(&expected, "40a80148cee98fc31bf977a3ca62b01a83d619b214ea434a6ff5ca069521b42e");
    try std.testing.expectEqual(@as(u32, 21), try derive(.os_ordered, 20, &rolls, &zeros, &actual));
    try std.testing.expectEqualSlices(u8, &expected, &actual);
    _ = try std.fmt.hexToBytes(&expected, "f2674b389117d61aeb0a680a82c684ac4459e8a7cd0c0961d59530be57daff36");
    try std.testing.expectEqual(@as(u32, 14), try derive(.os_sorted, 20, &rolls, &zeros, &actual));
    try std.testing.expectEqualSlices(u8, &expected, &actual);
    const ones = [_]u32{1} ** 256;
    try std.testing.expectError(error.InvalidArgument, derive(.only_ordered, 2, ones[0..255], null, &actual));
    try std.testing.expectEqualSlices(u8, &expected, &actual);
    _ = try std.fmt.hexToBytes(&expected, "bf3307ab19b210f60eaa19fc27b0f17ce7909f0a48368b1bc8e47f6c9759dd57");
    try std.testing.expectEqual(@as(u32, 256), try derive(.only_ordered, 2, &ones, null, &actual));
    try std.testing.expectEqualSlices(u8, &expected, &actual);
    try std.testing.expectEqual(@as(u32, 87821), try minBits(4096, std.math.maxInt(u32), true));
}
