//! Pure RNG/distribution core and C ABI.
//!
//! I/O belongs to callers. The only entropy boundary is a caller-supplied fill
//! callback; deterministic state is caller-owned `(key, byte_position)`.

const std = @import("std");
const fixed = @import("fixed");
const fixed_simd = @import("fixed_simd");
const ziggurat = @import("ziggurat.zig");
pub const geometric = @import("geometric.zig");
pub const power_laws = @import("power_laws.zig");
pub const binomial = @import("binomial.zig");
pub const consumer_selection = @import("consumer_selection.zig");
pub const dice_entropy = @import("dice_entropy.zig");
pub const fuzz_ranges = @import("fuzz_ranges.zig");
const event_rng = @import("event_rng.zig");

const Blake3 = std.crypto.hash.Blake3;
const kdf_context = "random drbg 2026-08-04 v1";
const max_exact_position: u64 = 9007199254740992;
const curve_max_samples: usize = 4096;

pub const Fixed = extern struct {
    m: i64,
    e: i32,

    pub fn fromInt(value: i64) Fixed {
        return fromInternal(fixed.fromInt(value));
    }

    pub fn parse(text: []const u8) ?Fixed {
        return fromInternal(fixed.parse(text) orelse return null);
    }

    fn fromInternal(value: fixed.Fixed) Fixed {
        return .{ .m = value.m, .e = value.e };
    }

    fn internal(value: Fixed) fixed.Fixed {
        return .{ .m = value.m, .e = value.e };
    }
};

pub const Drbg = extern struct {
    key: [32]u8,
    position: u64,

    pub fn init(seed: *const [32]u8) Drbg {
        var state: Drbg = .{ .key = undefined, .position = 0 };
        var kdf = Blake3.initKdf(kdf_context, .{});
        defer std.crypto.secureZero(u8, std.mem.asBytes(&kdf));
        kdf.update(seed);
        kdf.final(&state.key);
        return state;
    }

    pub fn fill(self: *Drbg, out: []u8) RngError!void {
        return drbgFill(self, out);
    }

    pub fn seek(self: *Drbg, position: u64) RngError!void {
        if (position > max_exact_position) return error.PositionOverflow;
        self.position = position;
    }

    pub fn source(self: *Drbg) Source {
        return .{ .fill = drbgFillCallback, .context = self };
    }

    pub fn zeroize(self: *Drbg) void {
        randomz_drbg_zeroize(self);
    }
};

fn drbgFillCallback(context: ?*anyopaque, out: [*]u8, count: usize) callconv(.c) c_int {
    const state: *Drbg = @ptrCast(@alignCast(context orelse return errorStatus(error.InvalidArgument)));
    drbgFill(state, out[0..count]) catch |err| return errorStatus(err);
    return 0;
}

/// Optional small-draw cache; the original 40-byte Drbg ABI is unchanged.
/// Use buffered setters to invalidate prefetched bytes when seeking or rekeying.
pub const BufferedDrbg = extern struct {
    state: Drbg,
    cache: [1024]u8,
    cache_start: u64,
    cache_len: u64,
};

pub const FillFn = *const fn (
    context: ?*anyopaque,
    out: [*]u8,
    count: usize,
) callconv(.c) c_int;

pub const Status = enum(c_int) {
    ok = 0,
    invalid_argument = 1,
    entropy_error = 2,
    position_overflow = 3,
    buffer_too_small = 4,
    numeric_error = 5,
    sampling_exhausted = 6,
};

const Distribution = enum(c_int) {
    normal = 1,
    exponential = 2,
    poisson = 3,
    log_normal = 4,
    beta = 5,
    geometric = 6,
    gamma = 7,
    weibull = 8,
    pareto = 9,
    zipf = 10,
    binomial = 11,
    cauchy = 12,
    student_t = 13,
    edge_biased = 14,
    log_uniform = 15,
};

pub const RngError = error{
    InvalidArgument,
    FillFailed,
    PositionOverflow,
    BufferTooSmall,
    NumericError,
    SamplingExhausted,
};

fn errorStatus(err: RngError) c_int {
    return @intFromEnum(switch (err) {
        error.InvalidArgument => Status.invalid_argument,
        error.FillFailed => Status.entropy_error,
        error.PositionOverflow => Status.position_overflow,
        error.BufferTooSmall => Status.buffer_too_small,
        error.NumericError => Status.numeric_error,
        error.SamplingExhausted => Status.sampling_exhausted,
    });
}

fn validFixed(value: Fixed) bool {
    if (value.m == 0) return value.e == 0;
    const magnitude: u64 = @bitCast(if (value.m < 0) -%value.m else value.m);
    return magnitude >= fixed.TWO62 and magnitude < 0x8000_0000_0000_0000;
}

fn exponentIn(value: Fixed, minimum: i32, maximum: i32) bool {
    return validFixed(value) and (value.m == 0 or
        (value.e >= minimum and value.e <= maximum));
}

pub const Source = struct {
    fill: FillFn,
    context: ?*anyopaque,

    pub fn bytes(self: Source, out: []u8) RngError!void {
        return switch (self.fill(self.context, out.ptr, out.len)) {
            0 => {},
            1 => error.InvalidArgument,
            2 => error.FillFailed,
            3 => error.PositionOverflow,
            4 => error.BufferTooSmall,
            5 => error.NumericError,
            6 => error.SamplingExhausted,
            else => error.FillFailed,
        };
    }

    pub fn u32be(self: Source) RngError!u32 {
        var bytes_out: [4]u8 = undefined;
        try self.bytes(&bytes_out);
        return (@as(u32, bytes_out[0]) << 24) |
            (@as(u32, bytes_out[1]) << 16) |
            (@as(u32, bytes_out[2]) << 8) |
            @as(u32, bytes_out[3]);
    }

    pub fn u64be(self: Source) RngError!u64 {
        var bytes_out: [8]u8 = undefined;
        try self.bytes(&bytes_out);
        var value: u64 = 0;
        for (bytes_out) |byte| value = (value << 8) | byte;
        return value;
    }

    /// Ziggurat consumes whole BE words without an ambient RNG or spare cache.
    pub fn next(self: Source) RngError!u64 {
        return self.u64be();
    }
};

fn drbgFill(state: *Drbg, out: []u8) RngError!void {
    const count: u64 = std.math.cast(u64, out.len) orelse
        return error.PositionOverflow;
    if (state.position > max_exact_position or
        count > max_exact_position - state.position)
    {
        return error.PositionOverflow;
    }

    var hasher = Blake3.init(.{ .key = state.key });
    defer std.crypto.secureZero(u8, std.mem.asBytes(&hasher));
    hasher.finalizeSeek(state.position, out);
    state.position += count;
}

pub fn range(source: Source, start: i64, end: i64) RngError!i64 {
    if (start > end) return error.InvalidArgument;
    const span_i128 = @as(i128, end) - @as(i128, start) + 1;
    if (span_i128 <= 0 or span_i128 > max_exact_position) {
        return error.InvalidArgument;
    }
    const span: u64 = @intCast(span_i128);
    if (span <= 1) return start;

    if (span <= 0x1_0000_0000) {
        const universe: u64 = 0x1_0000_0000;
        const bound = universe - (universe % span);
        while (true) {
            const draw: u64 = try source.u32be();
            if (draw < bound) {
                return start + @as(i64, @intCast(draw % span));
            }
        }
    }

    const remainder = (0 -% span) % span;
    const exact_divides = remainder == 0;
    const bound = 0 -% remainder;
    while (true) {
        const draw = try source.u64be();
        if (exact_divides or draw < bound) {
            return start + @as(i64, @intCast(draw % span));
        }
    }
}

fn uniform(source: Source) RngError!fixed.Fixed {
    const draw = try source.u32be();
    return fixed.div(fixed.fromInt(draw), fixed.fromInt(0x1_0000_0000));
}

fn constants() struct {
    one: fixed.Fixed,
    two: fixed.Fixed,
    neg_two: fixed.Fixed,
    six: fixed.Fixed,
    half: fixed.Fixed,
    min_uniform: fixed.Fixed,
} {
    const one = fixed.fromInt(1);
    const two = fixed.fromInt(2);
    return .{
        .one = one,
        .two = two,
        .neg_two = fixed.fromInt(-2),
        .six = fixed.fromInt(6),
        .half = fixed.div(one, two),
        .min_uniform = fixed.div(one, fixed.fromInt(0x1_0000_0000)),
    };
}

fn roundToInt(value: fixed.Fixed) i64 {
    const c = constants();
    const shifted = if (value.m < 0)
        fixed.sub(value, c.half)
    else
        fixed.add(value, c.half);
    return fixed.toIntTrunc(shifted);
}

// Reject BEFORE generic conversion can saturate to a supported endpoint.
// For canonical m*2^(e-62), |x| >= 2^53+1/2 iff e>53 or
// e==53 and |m| >= 2^62+256. Half ties round away from zero.
fn normalIntCandidate(value: fixed.Fixed) ?i64 {
    const threshold = 0x4000_0000_0000_0100;
    if (value.e > 53 or (value.e == 53 and
        (value.m >= threshold or value.m <= -threshold))) return null;
    return roundToInt(value);
}

test "normal integer candidates reject the exact saturation boundary" {
    const threshold: i64 = 0x4000_0000_0000_0100;
    for ([_]i64{ -1, 1 }) |sign| {
        try std.testing.expectEqual(@as(?i64, sign * 9007199254740992), normalIntCandidate(.{ .m = sign * (threshold - 1), .e = 53 }));
        for ([_]i64{ 0, 1 }) |offset| {
            try std.testing.expectEqual(@as(?i64, null), normalIntCandidate(.{ .m = sign * (threshold + offset), .e = 53 }));
        }
        try std.testing.expectEqual(@as(?i64, null), normalIntCandidate(.{ .m = sign * 0x4000_0000_0000_0000, .e = 54 }));
    }
    try std.testing.expectEqual(@as(?i64, 0), normalIntCandidate(fixed.Fixed.zero));
}

fn nonzeroUniform(source: Source) RngError!fixed.Fixed {
    const value = try uniform(source);
    return if (value.m == 0) constants().min_uniform else value;
}

fn normalFloat(
    source: Source,
    mean: fixed.Fixed,
    stddev: fixed.Fixed,
) RngError!fixed.Fixed {
    const z = try ziggurat.normal(source);
    return fixed.add(mean, fixed.mul(z, stddev));
}

fn normalInt(source: Source, start: i64, end: i64) RngError!i64 {
    if (start > end or start < -@as(i64, max_exact_position) or
        end > @as(i64, max_exact_position)) return error.InvalidArgument;
    const c = constants();
    const width_i128 = @as(i128, end) - @as(i128, start);
    if (width_i128 > std.math.maxInt(i64)) return error.InvalidArgument;
    const width = fixed.fromInt(@intCast(width_i128));
    const sixth = fixed.div(width, c.six);
    const half_width = fixed.div(width, c.two);
    const start_fixed = fixed.fromInt(start);
    while (true) {
        const z = try ziggurat.normal(source);
        var value = fixed.mul(z, sixth);
        value = fixed.add(value, half_width);
        value = fixed.add(value, start_fixed);
        const result = normalIntCandidate(value) orelse continue;
        if (result >= start and result <= end) return result;
    }
}

fn exponential(
    source: Source,
    rate: fixed.Fixed,
) RngError!fixed.Fixed {
    if (rate.m <= 0) return error.InvalidArgument;
    return fixed.div(fixed.neg(fixed.ln(try nonzeroUniform(source))), rate);
}

fn poisson(source: Source, lambda: fixed.Fixed) RngError!i64 {
    if (lambda.m <= 0) return error.InvalidArgument;
    var sum = fixed.Fixed.zero;
    var count: i64 = 0;
    while (true) {
        const interval = fixed.neg(fixed.ln(try nonzeroUniform(source)));
        sum = fixed.add(sum, interval);
        if (fixed.cmp(sum, lambda) > 0) return count;
        if (count == std.math.maxInt(i64)) return error.InvalidArgument;
        count += 1;
    }
}

fn weibull(source: Source, shape: fixed.Fixed, scale: fixed.Fixed) RngError!fixed.Fixed {
    const one = fixed.fromInt(1);
    const interval = try exponential(source, one);
    const unit = if (fixed.cmp(shape, one) == 0)
        interval
    else
        fixed.pow(interval, fixed.div(one, shape));
    return fixed.mul(unit, scale);
}

fn gamma(source: Source, alpha: fixed.Fixed) RngError!fixed.Fixed {
    const c = constants();
    if (alpha.m <= 0) return error.InvalidArgument;
    if (fixed.cmp(alpha, c.one) < 0) {
        const u = try nonzeroUniform(source);
        const g = try gamma(source, fixed.add(c.one, alpha));
        return fixed.mul(g, fixed.pow(u, fixed.div(c.one, alpha)));
    }

    const third = fixed.div(c.one, fixed.fromInt(3));
    const d = fixed.sub(alpha, third);
    const sqrt_nine_d = fixed.sqrt(fixed.mul(fixed.fromInt(9), d));
    const scale = fixed.div(c.one, sqrt_nine_d);
    const coefficient = fixed.parse("0.0331").?;

    while (true) {
        var x: fixed.Fixed = undefined;
        var v: fixed.Fixed = undefined;
        while (true) {
            x = try normalFloat(source, fixed.Fixed.zero, c.one);
            v = fixed.add(c.one, fixed.mul(scale, x));
            if (fixed.cmp(v, fixed.Fixed.zero) > 0) break;
        }

        var v3 = fixed.mul(v, v);
        v3 = fixed.mul(v3, v);
        const u = try uniform(source);
        const x2 = fixed.mul(x, x);
        const x4 = fixed.mul(x2, x2);
        const quick_limit = fixed.sub(c.one, fixed.mul(coefficient, x4));
        if (fixed.cmp(u, quick_limit) < 0) return fixed.mul(d, v3);

        if (u.m != 0) {
            const lhs = fixed.ln(u);
            const half_x2 = fixed.mul(c.half, x2);
            var correction = fixed.sub(c.one, v3);
            correction = fixed.add(correction, fixed.ln(v3));
            const rhs = fixed.add(half_x2, fixed.mul(d, correction));
            if (fixed.cmp(lhs, rhs) < 0) return fixed.mul(d, v3);
        }
    }
}

fn beta(
    source: Source,
    alpha: fixed.Fixed,
    beta_parameter: fixed.Fixed,
) RngError!fixed.Fixed {
    if (alpha.m <= 0 or beta_parameter.m <= 0) return error.InvalidArgument;
    const x = try gamma(source, alpha);
    const y = try gamma(source, beta_parameter);
    return fixed.div(x, fixed.add(x, y));
}

/// Record these IDs with parameters and the implementation revision for replay.
pub const construction = struct {
    pub const bounded_integer = "bounded-integer/fixed-reject-v1";
    pub const distinct = "distinct/sparse-fisher-yates-v1";
    pub const geometric_u64 = "geometric/block-candidate-u64-v1";
    pub const weighted_index = "weighted-index/integer-prefix-v1";
};

pub const LocationScale = struct { mean: Fixed, stddev: Fixed };
pub const ShapePair = struct { alpha: Fixed, beta: Fixed };
pub const AnchoredRate = struct { anchor: i64, rate: Fixed };
pub const BoundedShape = union(enum) {
    normal: LocationScale,
    exponential: AnchoredRate,
    beta: ShapePair,
    log_normal: LocationScale,
};

const BoundedRead = struct {
    base: Source,
    remaining: usize = 65536,

    fn fill(context: ?*anyopaque, out: [*]u8, count: usize) callconv(.c) c_int {
        const self: *BoundedRead = @ptrCast(@alignCast(context orelse unreachable));
        if (count > self.remaining) return errorStatus(error.SamplingExhausted);
        self.base.bytes(out[0..count]) catch |err| return errorStatus(err);
        self.remaining -= count;
        return 0;
    }
};

/// Prepare a bounded fixed-point construction once per shape/range. Invalid
/// arguments are rejected before any source is called. Ignore values outside
/// the half-away-from-zero integer interval; do not saturate into an endpoint.
pub const BoundedInteger = struct {
    start: i64,
    end: i64,
    shape: BoundedShape,
    lower: fixed.Fixed,
    upper: fixed.Fixed,
    first: fixed.Fixed,
    width: fixed.Fixed,

    fn positive(value: Fixed) bool {
        return value.m > 0 and exponentIn(value, -20, 20);
    }

    pub fn init(start: i64, end: i64, shape: BoundedShape) RngError!BoundedInteger {
        const limit: i64 = @intCast(max_exact_position);
        if (start > end or start < -limit or end > limit) return error.InvalidArgument;
        switch (shape) {
            .normal => |p| if (!exponentIn(p.mean, -1_000_000, 53) or !positive(p.stddev))
                return error.InvalidArgument,
            .log_normal => |p| if (!exponentIn(p.mean, -20, 20) or !positive(p.stddev) or end < 0)
                return error.InvalidArgument,
            .exponential => |p| if (!positive(p.rate) or p.anchor < -limit or p.anchor > end)
                return error.InvalidArgument,
            .beta => |p| if (!positive(p.alpha) or !positive(p.beta)) return error.InvalidArgument,
        }
        const first = fixed.fromInt(start);
        const half = constants().half;
        return .{
            .start = start,
            .end = end,
            .shape = shape,
            .lower = fixed.sub(first, half),
            .upper = fixed.add(fixed.fromInt(end), half),
            .first = first,
            .width = fixed.fromInt(end - start),
        };
    }

    pub fn sample(self: BoundedInteger, original: Source) RngError!i64 {
        if (self.start == self.end) return self.start;
        var budget: BoundedRead = .{ .base = original };
        const source: Source = .{ .fill = BoundedRead.fill, .context = &budget };
        for (0..1024) |_| {
            const candidate = switch (self.shape) {
                .normal => |p| try normalFloat(source, p.mean.internal(), p.stddev.internal()),
                .log_normal => |p| fixed.exp(try normalFloat(source, p.mean.internal(), p.stddev.internal())),
                .exponential => |p| fixed.add(fixed.fromInt(p.anchor), try exponential(source, p.rate.internal())),
                .beta => |p| fixed.add(self.first, fixed.mul(self.width, try beta(source, p.alpha.internal(), p.beta.internal()))),
            };
            const low = fixed.cmp(candidate, self.lower);
            const high = fixed.cmp(candidate, self.upper);
            if ((low > 0 or (low == 0 and self.start > 0)) and
                (high < 0 or (high == 0 and self.end < 0)))
                return normalIntCandidate(candidate) orelse error.NumericError;
        }
        return error.SamplingExhausted;
    }
};

pub fn distinct(source: Source, allocator: std.mem.Allocator, population: u64, results: []u64) !void {
    try consumer_selection.distinct(allocator, population, results, range, source);
}

pub fn weightedIndex(source: Source, weights: []const i64) RngError!usize {
    var reason: ?consumer_selection.WeightError = null;
    return consumer_selection.weightedIndex(weights, range, source, &reason);
}

pub export fn randomz_weight_add(total: i64, weight: i64, out: ?*i64) callconv(.c) c_int {
    const result = out orelse return errorStatus(error.InvalidArgument);
    result.* = consumer_selection.weightAdd(total, weight) catch |err| return errorStatus(err);
    return 0;
}

pub export fn randomz_weighted_total(weights: ?[*]const i64, count: usize, out: ?*i64, reason: ?*u8) callconv(.c) c_int {
    const input = weights orelse return errorStatus(error.InvalidArgument);
    const result = out orelse return errorStatus(error.InvalidArgument);
    if (count > std.math.maxInt(usize) / @sizeOf(i64)) return errorStatus(error.InvalidArgument);
    var why: ?consumer_selection.WeightError = null;
    result.* = consumer_selection.weightTotal(input[0..count], &why) catch |err| {
        if (reason) |dst| dst.* = @intFromEnum(why.?);
        return errorStatus(err);
    };
    return 0;
}

pub export fn randomz_weighted_index(fill: ?FillFn, context: ?*anyopaque, weights: ?[*]const i64, count: usize, out: ?*i64, reason: ?*u8) callconv(.c) c_int {
    const input = weights orelse return errorStatus(error.InvalidArgument);
    const result = out orelse return errorStatus(error.InvalidArgument);
    if (count > std.math.maxInt(usize) / @sizeOf(i64)) return errorStatus(error.InvalidArgument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    var why: ?consumer_selection.WeightError = null;
    result.* = @intCast(consumer_selection.weightedIndex(input[0..count], range, source, &why) catch |err| {
        if (why) |rule| if (reason) |dst| {
            dst.* = @intFromEnum(rule);
        };
        return errorStatus(err);
    });
    return 0;
}

/// Sample with the same calls as the arbitrary-width API, then narrow. Caller
/// storage exhaustion and an actual >u64 result are distinct errors.
pub fn geometricU64(source: Source, prepared: geometric.Prepared, scratch: []u8) (RngError || error{ResultOverflow})!u64 {
    const len = try geometric.sample(prepared, source, scratch);
    if (len > 8) return error.ResultOverflow;
    var output: u64 = 0;
    var index = len;
    while (index != 0) {
        index -= 1;
        output = (output << 8) | scratch[index];
    }
    return output;
}

fn studentT(source: Source, degrees: fixed.Fixed, scale: fixed.Fixed, location: fixed.Fixed) RngError!fixed.Fixed {
    const z = try ziggurat.normal(source);
    const shape: fixed.Fixed = .{ .m = degrees.m, .e = degrees.e - 1 };
    const unit_gamma = try gamma(source, shape);
    if (unit_gamma.m <= 0) return error.NumericError;
    const denominator = fixed.sqrt(fixed.div(unit_gamma, shape));
    return fixed.add(location, fixed.mul(scale, fixed.div(z, denominator)));
}

fn curveFraction(index: usize, denominator: usize) fixed.Fixed {
    return fixed.div(
        fixed.fromInt(@intCast(index)),
        fixed.fromInt(@intCast(denominator)),
    );
}

fn curveHeight(relative: fixed.Fixed) u16 {
    if (relative.m <= 0) return 0;
    const one = fixed.fromInt(1);
    if (fixed.cmp(relative, one) >= 0) return std.math.maxInt(u16);
    const scaled = fixed.mul(relative, fixed.fromInt(std.math.maxInt(u16)));
    const value = fixed.toIntTrunc(scaled);
    if (value <= 0) return 0;
    if (value >= std.math.maxInt(u16)) return std.math.maxInt(u16);
    return @intCast(value);
}

fn curveRelative(score: fixed.Fixed, maximum: fixed.Fixed) fixed.Fixed {
    const difference = fixed.sub(score, maximum);
    if (difference.m >= 0) return fixed.fromInt(1);
    // Anything below exp(-64) is far below one 16-bit chart-height unit.
    // Returning exact zero also keeps extreme-but-valid user parameters away
    // from fixed.exp's intentionally bounded range reduction.
    if (fixed.cmp(difference, fixed.fromInt(-64)) < 0) return fixed.Fixed.zero;
    return fixed.exp(difference);
}

fn geometricCurve(p: fixed.Fixed, heights: []u16, x_min: *Fixed, x_max: *Fixed) void {
    const one = fixed.fromInt(1);
    const maximum = fixed.div(fixed.fromInt(6), p);
    const certain = fixed.cmp(p, one) == 0;
    const log_survival = if (certain) fixed.Fixed.zero else if (p.e < -4) series: {
        // Eight log1p terms avoid cancellation. With p<1/16 and x<=6/p,
        // the omitted exponent is <6*p^8/(9*(1-p)) <1.66e-10.
        var power = p;
        var sum = p;
        for (2..9) |n| {
            power = fixed.mul(power, p);
            sum = fixed.add(sum, fixed.div(power, fixed.fromInt(@intCast(n))));
        }
        break :series fixed.neg(sum);
    } else fixed.ln(fixed.sub(one, p));
    for (heights, 0..) |*height, index| {
        const x = fixed.mul(maximum, curveFraction(index, heights.len - 1));
        const k = if (x.e < 0) fixed.Fixed.zero else if (x.e < 62)
            fixed.fromInt(x.m >> @as(u6, @intCast(62 - x.e)))
        else
            x;
        height.* = if (certain) (if (k.m == 0) std.math.maxInt(u16) else 0) else curveHeight(fixed.exp(fixed.mul(log_survival, k)));
    }
    x_min.* = Fixed.fromInternal(fixed.Fixed.zero);
    x_max.* = Fixed.fromInternal(maximum);
}

fn normalCurve(
    mean: fixed.Fixed,
    stddev: fixed.Fixed,
    heights: []u16,
    x_min: *Fixed,
    x_max: *Fixed,
) void {
    const four = fixed.fromInt(4);
    const eight = fixed.fromInt(8);
    const two = fixed.fromInt(2);
    const spread = fixed.mul(four, stddev);
    x_min.* = Fixed.fromInternal(fixed.sub(mean, spread));
    x_max.* = Fixed.fromInternal(fixed.add(mean, spread));
    for (heights, 0..) |*height, i| {
        const fraction = curveFraction(i, heights.len - 1);
        const z = fixed.sub(fixed.mul(eight, fraction), four);
        const score = fixed.neg(fixed.div(fixed.mul(z, z), two));
        height.* = curveHeight(fixed.exp(score));
    }
}

fn exponentialCurve(
    rate: fixed.Fixed,
    heights: []u16,
    x_min: *Fixed,
    x_max: *Fixed,
) void {
    const six = fixed.fromInt(6);
    x_min.* = Fixed.fromInternal(fixed.Fixed.zero);
    x_max.* = Fixed.fromInternal(fixed.div(six, rate));
    for (heights, 0..) |*height, i| {
        const fraction = curveFraction(i, heights.len - 1);
        const score = fixed.neg(fixed.mul(six, fraction));
        height.* = curveHeight(fixed.exp(score));
    }
}

fn poissonCurve(
    lambda: fixed.Fixed,
    heights: []u16,
    written: *usize,
    x_min: *Fixed,
    x_max: *Fixed,
) void {
    const mode = fixed.toIntTrunc(lambda);
    const radius = fixed.toIntTrunc(fixed.mul(
        fixed.fromInt(6),
        fixed.sqrt(lambda),
    )) + 1;
    const minimum = @max(@as(i64, 0), mode - radius);
    const maximum = mode + radius;
    const integer_count: usize = @intCast(maximum - minimum + 1);
    const count = @min(integer_count, heights.len);
    written.* = count;
    x_min.* = Fixed.fromInternal(fixed.fromInt(minimum));
    x_max.* = Fixed.fromInternal(fixed.fromInt(maximum));

    var probability = fixed.fromInt(1);
    var current = mode;
    while (current > minimum) : (current -= 1) {
        probability = fixed.mul(probability, fixed.div(fixed.fromInt(current), lambda));
    }

    const x_span: u64 = @intCast(maximum - minimum);
    const denominator: u64 = @intCast(count - 1);
    for (heights[0..count], 0..) |*height, i| {
        const numerator = @as(u64, @intCast(i)) * x_span + denominator / 2;
        const target = minimum + @as(i64, @intCast(numerator / denominator));
        while (current < target) {
            current += 1;
            probability = fixed.mul(
                probability,
                fixed.div(lambda, fixed.fromInt(current)),
            );
        }
        height.* = curveHeight(probability);
    }
}

fn logNormalScore(
    sigma_squared: fixed.Fixed,
    x_max_scaled: fixed.Fixed,
    index: usize,
    denominator: usize,
) fixed.Fixed {
    const x = fixed.mul(x_max_scaled, curveFraction(index, denominator));
    const log_x = fixed.ln(x);
    const shifted = fixed.add(log_x, sigma_squared);
    return fixed.neg(fixed.div(
        fixed.mul(shifted, shifted),
        fixed.mul(fixed.fromInt(2), sigma_squared),
    ));
}

fn logNormalCurve(
    mean: fixed.Fixed,
    stddev: fixed.Fixed,
    heights: []u16,
    x_min: *Fixed,
    x_max: *Fixed,
) void {
    const span_unbounded = fixed.div(
        fixed.mul(stddev, fixed.fromInt(13)),
        fixed.fromInt(8),
    );
    const twenty = fixed.fromInt(20);
    const span = if (fixed.cmp(span_unbounded, twenty) < 0) span_unbounded else twenty;
    const x_max_scaled = fixed.exp(span);
    x_min.* = Fixed.fromInternal(fixed.Fixed.zero);
    x_max.* = Fixed.fromInternal(fixed.exp(fixed.add(mean, span)));

    const sigma_squared = fixed.mul(stddev, stddev);
    var maximum = logNormalScore(sigma_squared, x_max_scaled, 1, heights.len - 1);
    for (2..heights.len) |i| {
        const score = logNormalScore(sigma_squared, x_max_scaled, i, heights.len - 1);
        if (fixed.cmp(score, maximum) > 0) maximum = score;
    }
    heights[0] = 0;
    for (heights[1..], 1..) |*height, i| {
        height.* = curveHeight(curveRelative(
            logNormalScore(sigma_squared, x_max_scaled, i, heights.len - 1),
            maximum,
        ));
    }
}

fn betaScore(
    alpha_minus_one: fixed.Fixed,
    beta_minus_one: fixed.Fixed,
    index: usize,
    count: usize,
) fixed.Fixed {
    const numerator = fixed.fromInt(@intCast(index * 2 + 1));
    const denominator = fixed.fromInt(@intCast(count * 2));
    const x = fixed.div(numerator, denominator);
    const one_minus_x = fixed.sub(fixed.fromInt(1), x);
    return fixed.add(
        fixed.mul(alpha_minus_one, fixed.ln(x)),
        fixed.mul(beta_minus_one, fixed.ln(one_minus_x)),
    );
}

fn betaCurve(
    alpha: fixed.Fixed,
    beta_parameter: fixed.Fixed,
    heights: []u16,
    x_min: *Fixed,
    x_max: *Fixed,
) void {
    x_min.* = Fixed.fromInternal(fixed.Fixed.zero);
    x_max.* = Fixed.fromInternal(fixed.fromInt(1));
    const alpha_minus_one = fixed.sub(alpha, fixed.fromInt(1));
    const beta_minus_one = fixed.sub(beta_parameter, fixed.fromInt(1));
    var maximum = betaScore(alpha_minus_one, beta_minus_one, 0, heights.len);
    for (1..heights.len) |i| {
        const score = betaScore(alpha_minus_one, beta_minus_one, i, heights.len);
        if (fixed.cmp(score, maximum) > 0) maximum = score;
    }
    for (heights, 0..) |*height, i| {
        height.* = curveHeight(curveRelative(
            betaScore(alpha_minus_one, beta_minus_one, i, heights.len),
            maximum,
        ));
    }
}

fn gammaCurve(shape: fixed.Fixed, rate: fixed.Fixed, heights: []u16, x_min: *Fixed, x_max: *Fixed) void {
    const spread = fixed.mul(fixed.fromInt(6), fixed.sqrt(shape));
    const start = fixed.sub(shape, spread);
    const minimum = if (start.m < 0) fixed.Fixed.zero else start;
    const maximum = fixed.add(shape, spread);
    const span = fixed.sub(maximum, minimum);
    const power = fixed.sub(shape, fixed.fromInt(1));
    const denominator = fixed.fromInt(@intCast(heights.len * 2));
    var scores: [curve_max_samples]fixed.Fixed = undefined;
    var peak = fixed.Fixed.zero;
    for (scores[0..heights.len], 0..) |*score, i| {
        const fraction = fixed.div(fixed.fromInt(@intCast(2 * i + 1)), denominator);
        const t = fixed.add(minimum, fixed.mul(span, fraction));
        score.* = fixed.sub(fixed.mul(power, fixed.ln(t)), t);
        if (i == 0 or fixed.cmp(score.*, peak) > 0) peak = score.*;
    }
    for (heights, scores[0..heights.len]) |*height, score| {
        height.* = curveHeight(curveRelative(score, peak));
    }
    x_min.* = Fixed.fromInternal(fixed.div(minimum, rate));
    x_max.* = Fixed.fromInternal(fixed.div(maximum, rate));
}

fn weibullCurve(shape: fixed.Fixed, scale: fixed.Fixed, heights: []u16, x_min: *Fixed, x_max: *Fixed) void {
    const one = fixed.fromInt(1);
    var minimum = fixed.Fixed.zero;
    var maximum = fixed.fromInt(4);
    if (fixed.cmp(shape, one) >= 0) {
        const spread = fixed.div(fixed.fromInt(6), shape);
        minimum = fixed.sub(one, spread);
        if (minimum.m < 0) minimum = fixed.Fixed.zero;
        maximum = fixed.add(one, spread);
    }
    const span = fixed.sub(maximum, minimum);
    const power = fixed.sub(shape, one);
    const denominator = fixed.fromInt(@intCast(heights.len * 2));
    var scores: [curve_max_samples]fixed.Fixed = undefined;
    var peak = fixed.Fixed.zero;
    for (scores[0..heights.len], 0..) |*score, i| {
        const fraction = fixed.div(fixed.fromInt(@intCast(2 * i + 1)), denominator);
        const logarithm = fixed.ln(fixed.add(minimum, fixed.mul(span, fraction)));
        score.* = fixed.sub(fixed.mul(power, logarithm), fixed.exp(fixed.mul(shape, logarithm)));
        if (i == 0 or fixed.cmp(score.*, peak) > 0) peak = score.*;
    }
    for (heights, scores[0..heights.len]) |*height, score| height.* = curveHeight(curveRelative(score, peak));
    x_min.* = Fixed.fromInternal(fixed.mul(minimum, scale));
    x_max.* = Fixed.fromInternal(fixed.mul(maximum, scale));
}

fn paretoCurve(shape: fixed.Fixed, scale: fixed.Fixed, heights: []u16, x_min: *Fixed, x_max: *Fixed) void {
    const one = fixed.fromInt(1);
    const end_ratio = fixed.exp(fixed.div(fixed.ln(fixed.fromInt(100)), shape));
    const spread = fixed.sub(end_ratio, one);
    const power = fixed.add(shape, one);
    const denominator = fixed.fromInt(@intCast(heights.len - 1));
    for (heights, 0..) |*height, i| {
        const fraction = fixed.div(fixed.fromInt(@intCast(i)), denominator);
        const ratio = fixed.add(one, fixed.mul(spread, fraction));
        height.* = curveHeight(fixed.exp(fixed.neg(fixed.mul(power, fixed.ln(ratio)))));
    }
    x_min.* = Fixed.fromInternal(scale);
    x_max.* = Fixed.fromInternal(fixed.mul(scale, end_ratio));
}

fn zipfCurve(shape: fixed.Fixed, ranks: usize, output: []u16, written: *usize, x_min: *Fixed, x_max: *Fixed) void {
    const count = @min(ranks, output.len);
    if (count == 1) {
        output[0] = 65535;
    } else {
        const denominator = count - 1;
        for (output[0..count], 0..) |*height, i| {
            const rank = 1 + (i * (ranks - 1) + denominator / 2) / denominator;
            height.* = curveHeight(fixed.exp(fixed.neg(fixed.mul(shape, fixed.ln(fixed.fromInt(@intCast(rank)))))));
        }
    }
    written.* = count;
    x_min.* = Fixed.fromInternal(fixed.fromInt(1));
    x_max.* = Fixed.fromInternal(fixed.fromInt(@intCast(ranks)));
}

fn binomialCurve(n: i64, p: fixed.Fixed, output: []u16, written: *usize, x_min: *Fixed, x_max: *Fixed) void {
    const one = fixed.fromInt(1);
    const certain = fixed.cmp(p, one) == 0;
    if (n == 0 or p.m == 0 or certain) {
        x_min.* = Fixed.fromInternal(fixed.fromInt(if (certain) n else 0));
        x_max.* = x_min.*;
        output[0] = 65535;
        written.* = 1;
        return;
    }
    const q = fixed.sub(one, p);
    const mode = @min(n, fixed.toIntTrunc(fixed.mul(fixed.fromInt(n + 1), p)));
    const radius = fixed.toIntTrunc(fixed.mul(fixed.fromInt(6), fixed.sqrt(fixed.mul(fixed.mul(fixed.fromInt(n), p), q)))) + 1;
    const minimum = @max(0, mode - radius);
    const maximum = @min(n, mode + radius);
    const count = @min(@as(usize, @intCast(maximum - minimum + 1)), output.len);
    const odds = fixed.div(p, q);
    var probability = one;
    var current = mode;
    while (current > minimum) : (current -= 1) {
        probability = fixed.mul(probability, fixed.div(fixed.fromInt(current), fixed.mul(fixed.fromInt(n - current + 1), odds)));
    }
    const span: u64 = @intCast(maximum - minimum);
    const denominator: u64 = @intCast(count - 1);
    for (output[0..count], 0..) |*height, i| {
        const target = minimum + @as(i64, @intCast((@as(u64, i) * span + denominator / 2) / denominator));
        while (current < target) {
            current += 1;
            probability = if (current == mode) one else fixed.mul(probability, fixed.div(fixed.mul(fixed.fromInt(n - current + 1), odds), fixed.fromInt(current)));
        }
        height.* = curveHeight(probability);
    }
    x_min.* = Fixed.fromInternal(fixed.fromInt(minimum));
    x_max.* = Fixed.fromInternal(fixed.fromInt(maximum));
    written.* = count;
}

fn studentTCurve(degrees: fixed.Fixed, scale: fixed.Fixed, location: fixed.Fixed, heights: []u16, x_min: *Fixed, x_max: *Fixed) void {
    const one = fixed.fromInt(1);
    const six = fixed.fromInt(6);
    const radius = fixed.add(six, fixed.div(six, degrees));
    const power = fixed.neg(fixed.div(fixed.add(degrees, one), fixed.fromInt(2)));
    const span: i64 = @intCast(heights.len - 1);
    for (heights, 0..) |*height, i| {
        const t = fixed.mul(radius, fixed.div(fixed.fromInt(@as(i64, @intCast(2 * i)) - span), fixed.fromInt(span)));
        const score = fixed.mul(power, fixed.ln(fixed.add(one, fixed.div(fixed.mul(t, t), degrees))));
        height.* = curveHeight(fixed.exp(score));
    }
    const spread = fixed.mul(radius, scale);
    x_min.* = Fixed.fromInternal(fixed.sub(location, spread));
    x_max.* = Fixed.fromInternal(fixed.add(location, spread));
}

pub export fn randomz_drbg_init(
    state: ?*Drbg,
    seed_material: ?[*]const u8,
) callconv(.c) c_int {
    const target = state orelse return @intFromEnum(Status.invalid_argument);
    const seed = seed_material orelse return @intFromEnum(Status.invalid_argument);
    target.* = Drbg.init(seed[0..32]);
    return @intFromEnum(Status.ok);
}

/// Experimental library-only event opening; no change to sequential seeding.
pub export fn randomz_experimental_event_drbg_init(
    state: ?*Drbg,
    seed_material: ?[*]const u8,
    namespace: ?[*]const u8,
    namespace_len: usize,
    event_id: ?[*]const u8,
) callconv(.c) c_int {
    const target = state orelse return errorStatus(error.InvalidArgument);
    const seed = seed_material orelse return errorStatus(error.InvalidArgument);
    const ns = namespace orelse return errorStatus(error.InvalidArgument);
    const address = event_id orelse return errorStatus(error.InvalidArgument);
    if (namespace_len == 0 or namespace_len > 255) return errorStatus(error.InvalidArgument);
    event_rng.derive(seed[0..32], ns[0..namespace_len], address[0..16], &target.key) catch |err|
        return errorStatus(err);
    target.position = 0;
    return @intFromEnum(Status.ok);
}

pub export fn randomz_dice_min_bits(rolls: usize, sides: u32, sorted: bool, out: ?*u32) callconv(.c) c_int {
    const bits = out orelse return errorStatus(error.InvalidArgument);
    bits.* = dice_entropy.minBits(rolls, sides, sorted) catch |err| return errorStatus(err);
    return 0;
}

pub export fn randomz_dice_parse_transcript(text: ?[*]const u8, length: usize, sides: u32, rolls: ?[*]u32, count: usize) callconv(.c) c_int {
    const bytes = text orelse return errorStatus(error.InvalidArgument);
    const output = rolls orelse return errorStatus(error.InvalidArgument);
    if (count > dice_entropy.max_rolls or length > count * 11 + 4096) return errorStatus(error.InvalidArgument);
    dice_entropy.parseTranscript(bytes[0..length], sides, output[0..count]) catch |err| return errorStatus(err);
    return 0;
}

pub export fn randomz_dice_seed(mode: u8, sides: u32, rolls: ?[*]const u32, count: usize, os: ?*const [32]u8, seed: ?*[32]u8, min_bits: ?*u32) callconv(.c) c_int {
    const input = rolls orelse return errorStatus(error.InvalidArgument);
    const output = seed orelse return errorStatus(error.InvalidArgument);
    const bits = min_bits orelse return errorStatus(error.InvalidArgument);
    if (mode < 1 or mode > 4 or count > dice_entropy.max_rolls) return errorStatus(error.InvalidArgument);
    bits.* = dice_entropy.derive(@enumFromInt(mode), sides, input[0..count], os, output) catch |err| return errorStatus(err);
    return 0;
}

/// Geometric's arbitrary-width unsigned BLIP uses only caller-provided storage.
/// Partial failures may consume callback bytes; written is zero unless complete.
pub export fn randomz_geometric(
    fill: ?FillFn,
    context: ?*anyopaque,
    probability: Fixed,
    out: ?[*]u8,
    capacity: usize,
    written: ?*usize,
) callconv(.c) c_int {
    const callback = fill orelse return @intFromEnum(Status.invalid_argument);
    const result = out orelse return @intFromEnum(Status.invalid_argument);
    const length_out = written orelse return @intFromEnum(Status.invalid_argument);
    const prepared = geometric.Prepared.init(probability.internal()) catch |err| return errorStatus(err);
    length_out.* = 0;
    if (capacity == 0) return @intFromEnum(Status.buffer_too_small);
    const magnitude_length = geometric.sample(prepared, Source{ .fill = callback, .context = context }, result[0..capacity]) catch |err| return errorStatus(err);
    length_out.* = geometric.encodeInPlace(result[0..capacity], magnitude_length) catch |err| return errorStatus(err);
    return @intFromEnum(Status.ok);
}

pub export fn randomz_drbg_set_state(
    state: ?*Drbg,
    key: ?[*]const u8,
    position: u64,
) callconv(.c) c_int {
    const target = state orelse return @intFromEnum(Status.invalid_argument);
    const source_key = key orelse return @intFromEnum(Status.invalid_argument);
    if (position > max_exact_position) return @intFromEnum(Status.position_overflow);
    @memcpy(&target.key, source_key[0..32]);
    target.position = position;
    return @intFromEnum(Status.ok);
}

pub export fn randomz_drbg_get_state(
    state: ?*const Drbg,
    key: ?[*]u8,
    position: ?*u64,
) callconv(.c) c_int {
    const source = state orelse return @intFromEnum(Status.invalid_argument);
    const target_key = key orelse return @intFromEnum(Status.invalid_argument);
    const target_position = position orelse return @intFromEnum(Status.invalid_argument);
    @memcpy(target_key[0..32], &source.key);
    target_position.* = source.position;
    return @intFromEnum(Status.ok);
}

pub export fn randomz_drbg_seek(state: ?*Drbg, position: u64) callconv(.c) c_int {
    const target = state orelse return @intFromEnum(Status.invalid_argument);
    if (position > max_exact_position) return @intFromEnum(Status.position_overflow);
    target.position = position;
    return @intFromEnum(Status.ok);
}

pub export fn randomz_drbg_fill(
    state: ?*Drbg,
    out: ?[*]u8,
    count: usize,
) callconv(.c) c_int {
    const target = state orelse return @intFromEnum(Status.invalid_argument);
    if (count == 0) return @intFromEnum(Status.ok);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    drbgFill(target, output[0..count]) catch |err| return errorStatus(err);
    return @intFromEnum(Status.ok);
}

pub export fn randomz_drbg_u32(
    state: ?*Drbg,
    out: ?*u32,
) callconv(.c) c_int {
    const target = state orelse return @intFromEnum(Status.invalid_argument);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    var bytes_out: [4]u8 = undefined;
    drbgFill(target, &bytes_out) catch |err| return errorStatus(err);
    output.* = (@as(u32, bytes_out[0]) << 24) |
        (@as(u32, bytes_out[1]) << 16) |
        (@as(u32, bytes_out[2]) << 8) |
        bytes_out[3];
    return @intFromEnum(Status.ok);
}

pub export fn randomz_drbg_u64(
    state: ?*Drbg,
    out: ?*u64,
) callconv(.c) c_int {
    const target = state orelse return @intFromEnum(Status.invalid_argument);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    var bytes_out: [8]u8 = undefined;
    drbgFill(target, &bytes_out) catch |err| return errorStatus(err);
    var value: u64 = 0;
    for (bytes_out) |byte| value = (value << 8) | byte;
    output.* = value;
    return @intFromEnum(Status.ok);
}

pub export fn randomz_drbg_zeroize(state: ?*Drbg) callconv(.c) void {
    const target = state orelse return;
    std.crypto.secureZero(u8, @as([*]volatile u8, @ptrCast(target))[0..@sizeOf(Drbg)]);
}

fn invalidateCache(target: *BufferedDrbg) void {
    std.crypto.secureZero(u8, &target.cache);
    target.cache_start = 0;
    target.cache_len = 0;
}

pub export fn randomz_buffered_drbg_init(state: ?*BufferedDrbg, seed: ?[*]const u8) callconv(.c) c_int {
    const target = state orelse return errorStatus(error.InvalidArgument);
    const status = randomz_drbg_init(&target.state, seed);
    if (status == 0) invalidateCache(target);
    return status;
}

pub export fn randomz_buffered_drbg_set_state(state: ?*BufferedDrbg, key: ?[*]const u8, position: u64) callconv(.c) c_int {
    const target = state orelse return errorStatus(error.InvalidArgument);
    const status = randomz_drbg_set_state(&target.state, key, position);
    if (status == 0) invalidateCache(target);
    return status;
}

pub export fn randomz_buffered_drbg_get_state(state: ?*const BufferedDrbg, key: ?[*]u8, position: ?*u64) callconv(.c) c_int {
    const target = state orelse return errorStatus(error.InvalidArgument);
    return randomz_drbg_get_state(&target.state, key, position);
}

pub export fn randomz_buffered_drbg_seek(state: ?*BufferedDrbg, position: u64) callconv(.c) c_int {
    const target = state orelse return errorStatus(error.InvalidArgument);
    const status = randomz_drbg_seek(&target.state, position);
    if (status == 0) invalidateCache(target);
    return status;
}

/// Amortize small deterministic draws while advancing only the logical cursor.
/// Bulk requests bypass the cache. Validate the complete request before writes.
pub export fn randomz_buffered_drbg_fill(state: ?*BufferedDrbg, out: ?[*]u8, count: usize) callconv(.c) c_int {
    const target = state orelse return errorStatus(error.InvalidArgument);
    if (count == 0) return 0;
    const output = out orelse return errorStatus(error.InvalidArgument);
    if (target.state.position > max_exact_position or count > max_exact_position - target.state.position)
        return errorStatus(error.PositionOverflow);
    if (count >= target.cache.len) {
        drbgFill(&target.state, output[0..count]) catch |err| return errorStatus(err);
        invalidateCache(target);
        return 0;
    }
    if (target.cache_len > target.cache.len) return errorStatus(error.InvalidArgument);
    var written: usize = 0;
    while (written < count) {
        if (target.cache_len == 0 or target.state.position < target.cache_start or
            target.state.position - target.cache_start >= target.cache_len)
        {
            invalidateCache(target);
            target.cache_start = target.state.position / target.cache.len * target.cache.len;
            target.cache_len = @min(target.cache.len, max_exact_position - target.cache_start);
            var hasher = Blake3.init(.{ .key = target.state.key });
            defer std.crypto.secureZero(u8, std.mem.asBytes(&hasher));
            hasher.finalizeSeek(target.cache_start, target.cache[0..@intCast(target.cache_len)]);
        }
        const offset: usize = @intCast(target.state.position - target.cache_start);
        const take = @min(count - written, @as(usize, @intCast(target.cache_len)) - offset);
        @memcpy(output[written..][0..take], target.cache[offset..][0..take]);
        written += take;
        target.state.position += take;
    }
    return 0;
}

pub export fn randomz_buffered_drbg_zeroize(state: ?*BufferedDrbg) callconv(.c) void {
    const target = state orelse return;
    std.crypto.secureZero(u8, @as([*]volatile u8, @ptrCast(target))[0..@sizeOf(BufferedDrbg)]);
}

fn sourceFrom(fill: ?FillFn, context: ?*anyopaque) RngError!Source {
    return .{ .fill = fill orelse return error.InvalidArgument, .context = context };
}

pub export fn randomz_range(
    fill: ?FillFn,
    context: ?*anyopaque,
    start: i64,
    end: i64,
    out: ?*i64,
) callconv(.c) c_int {
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = range(source, start, end) catch |err|
        return errorStatus(err);
    return @intFromEnum(Status.ok);
}

pub export fn randomz_uniform(
    fill: ?FillFn,
    context: ?*anyopaque,
    out: ?*Fixed,
) callconv(.c) c_int {
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = Fixed.fromInternal(uniform(source) catch |err|
        return errorStatus(err));
    return @intFromEnum(Status.ok);
}

pub export fn randomz_normal_int(
    fill: ?FillFn,
    context: ?*anyopaque,
    start: i64,
    end: i64,
    out: ?*i64,
) callconv(.c) c_int {
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = normalInt(source, start, end) catch |err|
        return errorStatus(err);
    return @intFromEnum(Status.ok);
}

/// Fill caller-owned storage with the scalar sampler's exact prefix semantics.
/// Complexity: O(count) expected work, O(1) auxiliary storage; no prefetch reads.
pub export fn randomz_normal_int_batch(
    fill: ?FillFn,
    context: ?*anyopaque,
    start: i64,
    end: i64,
    out: ?[*]i64,
    count: usize,
    written: ?*usize,
    mode: c_int,
) callconv(.c) c_int {
    const completed = written orelse return errorStatus(error.InvalidArgument);
    completed.* = 0;
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    if (mode < 0 or mode > 2 or start > end or
        start < -@as(i64, @intCast(max_exact_position)) or end > max_exact_position)
        return errorStatus(error.InvalidArgument);
    if (count == 0) return 0;
    const output = out orelse return errorStatus(error.InvalidArgument);
    // Rejections consume words in scalar order; no speculative source reads.
    const width = fixed.fromInt(@intCast(@as(i128, end) - start));
    const sixth = fixed.div(width, fixed.fromInt(6));
    const half = fixed.div(width, fixed.fromInt(2));
    const first = fixed.fromInt(start);
    // Balanced release measurements showed no consistent Zig SIMD advantage.
    // Keep AUTO portable/scalar; callers may measure and opt into mode SIMD.
    if (mode == 2 and fixed_simd.isAccelerated()) {
        while (count - completed.* >= 4) {
            var xs: fixed_simd.Batch = @splat(fixed.Fixed.zero);
            var lanes: usize = 0;
            var read_error: ?RngError = null;
            while (lanes < 4) : (lanes += 1) {
                xs[lanes] = ziggurat.normal(source) catch |err| {
                    read_error = err;
                    break;
                };
            }
            const values = fixed_simd.scaleNormals4(xs, sixth, half, first) catch
                return errorStatus(error.NumericError);
            // Commit the complete scalar-equivalent prefix before a later
            // source failure; inactive lanes cannot affect completed samples.
            for (values[0..lanes]) |value| {
                const result = normalIntCandidate(value) orelse continue;
                if (result >= start and result <= end) {
                    output[completed.*] = result;
                    completed.* += 1;
                }
            }
            if (read_error) |err| return errorStatus(err);
        }
    }
    while (completed.* < count) {
        const z = ziggurat.normal(source) catch |err| return errorStatus(err);
        const result = normalIntCandidate(fixed.add(fixed.add(fixed.mul(z, sixth), half), first)) orelse continue;
        if (result >= start and result <= end) {
            output[completed.*] = result;
            completed.* += 1;
        }
    }
    return 0;
}

pub export fn randomz_normal(
    fill: ?FillFn,
    context: ?*anyopaque,
    mean: Fixed,
    stddev: Fixed,
    out: ?*Fixed,
) callconv(.c) c_int {
    if (!validFixed(mean) or !validFixed(stddev) or stddev.m <= 0)
        return @intFromEnum(Status.invalid_argument);
    if (!exponentIn(mean, -1_000_000, 1_000_000) or
        !exponentIn(stddev, -1_000_000, 1_000_000))
        return @intFromEnum(Status.numeric_error);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = Fixed.fromInternal(normalFloat(
        source,
        mean.internal(),
        stddev.internal(),
    ) catch |err| return errorStatus(err));
    return @intFromEnum(Status.ok);
}

pub export fn randomz_exponential(
    fill: ?FillFn,
    context: ?*anyopaque,
    rate: Fixed,
    out: ?*Fixed,
) callconv(.c) c_int {
    if (!validFixed(rate) or rate.m <= 0) return @intFromEnum(Status.invalid_argument);
    if (!exponentIn(rate, -1_000_000, 1_000_000))
        return @intFromEnum(Status.numeric_error);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = Fixed.fromInternal(exponential(
        source,
        rate.internal(),
    ) catch |err| return errorStatus(err));
    return @intFromEnum(Status.ok);
}

pub export fn randomz_poisson(
    fill: ?FillFn,
    context: ?*anyopaque,
    lambda: Fixed,
    out: ?*i64,
) callconv(.c) c_int {
    if (!validFixed(lambda) or lambda.m <= 0) return @intFromEnum(Status.invalid_argument);
    // The exact sum-of-exponentials algorithm is linear in lambda. Keep the
    // one-shot API bounded until the planned large-lambda algorithm lands.
    if (!exponentIn(lambda, -1_000_000, 19))
        return @intFromEnum(Status.numeric_error);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = poisson(source, lambda.internal()) catch |err|
        return errorStatus(err);
    return @intFromEnum(Status.ok);
}

pub export fn randomz_log_normal(
    fill: ?FillFn,
    context: ?*anyopaque,
    mean: Fixed,
    stddev: Fixed,
    out: ?*Fixed,
) callconv(.c) c_int {
    if (!validFixed(mean) or !validFixed(stddev) or stddev.m <= 0)
        return @intFromEnum(Status.invalid_argument);
    // These conservative bounds keep the finite 55-bit-grid Ziggurat tail
    // inside fixed.exp's total representable domain (|z| < 15).
    if (!exponentIn(mean, -1_000_000, 27) or
        !exponentIn(stddev, -1_000_000, 23))
        return @intFromEnum(Status.numeric_error);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    const normal_value = normalFloat(
        source,
        mean.internal(),
        stddev.internal(),
    ) catch |err| return errorStatus(err);
    if (normal_value.m != 0 and normal_value.e > 28)
        return @intFromEnum(Status.numeric_error);
    output.* = Fixed.fromInternal(fixed.exp(normal_value));
    return @intFromEnum(Status.ok);
}

pub export fn randomz_beta(
    fill: ?FillFn,
    context: ?*anyopaque,
    alpha: Fixed,
    beta_parameter: Fixed,
    out: ?*Fixed,
) callconv(.c) c_int {
    if (!validFixed(alpha) or !validFixed(beta_parameter) or
        alpha.m <= 0 or beta_parameter.m <= 0)
        return @intFromEnum(Status.invalid_argument);
    // alpha < 2^-20 can drive u^(1/alpha) beyond exp's total domain;
    // the upper limit also bounds intermediate exponents and resource use.
    if (!exponentIn(alpha, -20, 20) or !exponentIn(beta_parameter, -20, 20))
        return @intFromEnum(Status.numeric_error);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = Fixed.fromInternal(beta(
        source,
        alpha.internal(),
        beta_parameter.internal(),
    ) catch |err| return errorStatus(err));
    return @intFromEnum(Status.ok);
}

pub export fn randomz_gamma(
    fill: ?FillFn,
    context: ?*anyopaque,
    shape: Fixed,
    rate: Fixed,
    out: ?*Fixed,
) callconv(.c) c_int {
    if (!validFixed(shape) or !validFixed(rate) or shape.m <= 0 or rate.m <= 0)
        return @intFromEnum(Status.invalid_argument);
    if (!exponentIn(shape, -20, 20) or !exponentIn(rate, -20, 20))
        return @intFromEnum(Status.numeric_error);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    const unit = gamma(source, shape.internal()) catch |err| return errorStatus(err);
    output.* = Fixed.fromInternal(fixed.div(unit, rate.internal()));
    return @intFromEnum(Status.ok);
}

pub export fn randomz_weibull(
    fill: ?FillFn,
    context: ?*anyopaque,
    shape: Fixed,
    scale: Fixed,
    out: ?*Fixed,
) callconv(.c) c_int {
    if (!validFixed(shape) or !validFixed(scale) or shape.m <= 0 or scale.m <= 0)
        return @intFromEnum(Status.invalid_argument);
    if (!exponentIn(shape, -3, 20) or !exponentIn(scale, -20, 20))
        return @intFromEnum(Status.numeric_error);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = Fixed.fromInternal(weibull(source, shape.internal(), scale.internal()) catch |err| return errorStatus(err));
    return @intFromEnum(Status.ok);
}

pub export fn randomz_pareto(fill: ?FillFn, context: ?*anyopaque, shape: Fixed, scale: Fixed, out: ?*Fixed) callconv(.c) c_int {
    if (!validFixed(shape) or !validFixed(scale)) return errorStatus(error.InvalidArgument);
    const output = out orelse return errorStatus(error.InvalidArgument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = Fixed.fromInternal(power_laws.pareto(source, uniform, shape.internal(), scale.internal()) catch |err| return errorStatus(err));
    return @intFromEnum(Status.ok);
}

pub const ZipfPlan = extern struct {
    shape: Fixed,
    ranks: u32,
    count: u32,
    ends: [power_laws.block_capacity]i64,
};

pub export fn randomz_zipf_prepare(shape: Fixed, ranks: u32, out: ?*ZipfPlan) callconv(.c) c_int {
    if (!validFixed(shape)) return errorStatus(error.InvalidArgument);
    const output = out orelse return errorStatus(error.InvalidArgument);
    const plan = power_laws.Zipf.init(shape.internal(), ranks) catch |err| return errorStatus(err);
    output.* = .{ .shape = shape, .ranks = ranks, .count = @intCast(plan.count), .ends = plan.ends };
    return @intFromEnum(Status.ok);
}

pub export fn randomz_zipf(fill: ?FillFn, context: ?*anyopaque, prepared: ?*const ZipfPlan, out: ?*i64) callconv(.c) c_int {
    const output = out orelse return errorStatus(error.InvalidArgument);
    const input = prepared orelse return errorStatus(error.InvalidArgument);
    if (!validFixed(input.shape) or !power_laws.validZipfShape(input.shape.internal()) or
        input.ranks == 0 or input.ranks > power_laws.max_ranks or input.count != 32 - @clz(input.ranks))
        return errorStatus(error.InvalidArgument);
    var previous: i64 = 0;
    for (input.ends[0..input.count]) |end| {
        if (end <= previous or end - previous > 1 << 48) return errorStatus(error.InvalidArgument);
        previous = end;
    }
    const plan: power_laws.Zipf = .{ .shape = input.shape.internal(), .ranks = input.ranks, .count = input.count, .ends = input.ends };
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = plan.sample(source, range, uniform) catch |err| return errorStatus(err);
    return @intFromEnum(Status.ok);
}

pub export fn randomz_binomial(fill: ?FillFn, context: ?*anyopaque, trials: u32, probability: Fixed, out: ?*i64) callconv(.c) c_int {
    if (!validFixed(probability)) return errorStatus(error.InvalidArgument);
    const output = out orelse return errorStatus(error.InvalidArgument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = binomial.sample(source, beta, trials, probability.internal()) catch |err| return errorStatus(err);
    return @intFromEnum(Status.ok);
}

fn checkStudentParams(degrees: Fixed, scale: Fixed, location: Fixed) RngError!void {
    if (!validFixed(degrees) or !validFixed(scale) or !validFixed(location) or
        degrees.m <= 0 or scale.m <= 0) return error.InvalidArgument;
    if (!exponentIn(degrees, 0, 20) or !exponentIn(scale, -20, 20) or
        !exponentIn(location, -1_000_000, 20)) return error.NumericError;
}

pub export fn randomz_student_t(fill: ?FillFn, context: ?*anyopaque, degrees: Fixed, scale: Fixed, location: Fixed, out: ?*Fixed) callconv(.c) c_int {
    checkStudentParams(degrees, scale, location) catch |err| return errorStatus(err);
    const output = out orelse return errorStatus(error.InvalidArgument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    output.* = Fixed.fromInternal(studentT(source, degrees.internal(), scale.internal(), location.internal()) catch |err| return errorStatus(err));
    return @intFromEnum(Status.ok);
}

pub export fn randomz_cauchy(fill: ?FillFn, context: ?*anyopaque, location: Fixed, scale: Fixed, out: ?*Fixed) callconv(.c) c_int {
    return randomz_student_t(fill, context, Fixed.fromInternal(fixed.fromInt(1)), scale, location, out);
}

pub export fn randomz_edge_prepare(lo: i64, hi: i64, out: ?*fuzz_ranges.Edge) callconv(.c) c_int {
    const plan = out orelse return errorStatus(error.InvalidArgument);
    plan.* = fuzz_ranges.Edge.init(lo, hi) catch |err| return errorStatus(err);
    return 0;
}

pub export fn randomz_edge_biased(fill: ?FillFn, context: ?*anyopaque, plan: ?*const fuzz_ranges.Edge, out: ?*i64) callconv(.c) c_int {
    const prepared = plan orelse return errorStatus(error.InvalidArgument);
    const result = out orelse return errorStatus(error.InvalidArgument);
    if (prepared.count == 0 or prepared.count > fuzz_ranges.anchor_capacity or !fuzz_ranges.validBounds(prepared.lo, prepared.hi))
        return errorStatus(error.InvalidArgument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    result.* = prepared.sample(source, range) catch |err| return errorStatus(err);
    return 0;
}

pub export fn randomz_log_uniform(fill: ?FillFn, context: ?*anyopaque, lo: i64, hi: i64, out: ?*i64) callconv(.c) c_int {
    const result = out orelse return errorStatus(error.InvalidArgument);
    const source = sourceFrom(fill, context) catch |err| return errorStatus(err);
    const plan = fuzz_ranges.LogUniform.init(lo, hi) catch |err| return errorStatus(err);
    result.* = plan.sample(source, range) catch |err| return errorStatus(err);
    return 0;
}

pub export fn randomz_distribution_curve(
    distribution_value: c_int,
    first: Fixed,
    second: Fixed,
    heights: ?[*]u16,
    capacity: usize,
    written: ?*usize,
    x_min: ?*Fixed,
    x_max: ?*Fixed,
) callconv(.c) c_int {
    const distribution: Distribution = switch (distribution_value) {
        1 => .normal,
        2 => .exponential,
        3 => .poisson,
        4 => .log_normal,
        5 => .beta,
        6 => .geometric,
        7 => .gamma,
        8 => .weibull,
        9 => .pareto,
        10 => .zipf,
        11 => .binomial,
        12 => .cauchy,
        13 => .student_t,
        14 => .edge_biased,
        15 => .log_uniform,
        else => return @intFromEnum(Status.invalid_argument),
    };
    if (!validFixed(first) or !validFixed(second) or
        capacity < 2 or capacity > curve_max_samples)
        return @intFromEnum(Status.invalid_argument);
    const output = heights orelse return @intFromEnum(Status.invalid_argument);
    const output_count = written orelse return @intFromEnum(Status.invalid_argument);
    const minimum = x_min orelse return @intFromEnum(Status.invalid_argument);
    const maximum = x_max orelse return @intFromEnum(Status.invalid_argument);
    const samples = output[0..capacity];
    output_count.* = capacity;

    switch (distribution) {
        .geometric => {
            if (second.m != 0) return errorStatus(error.InvalidArgument);
            _ = geometric.Prepared.init(first.internal()) catch |err| return errorStatus(err);
            geometricCurve(first.internal(), samples, minimum, maximum);
        },
        .normal => {
            if (second.m <= 0) return @intFromEnum(Status.invalid_argument);
            if (!exponentIn(first, -1_000_000, 1_000_000) or
                !exponentIn(second, -1_000_000, 1_000_000))
                return @intFromEnum(Status.numeric_error);
            normalCurve(first.internal(), second.internal(), samples, minimum, maximum);
        },
        .exponential => {
            if (first.m <= 0 or second.m != 0)
                return @intFromEnum(Status.invalid_argument);
            if (!exponentIn(first, -1_000_000, 1_000_000))
                return @intFromEnum(Status.numeric_error);
            exponentialCurve(first.internal(), samples, minimum, maximum);
        },
        .poisson => {
            if (first.m <= 0 or second.m != 0)
                return @intFromEnum(Status.invalid_argument);
            if (!exponentIn(first, -1_000_000, 19))
                return @intFromEnum(Status.numeric_error);
            poissonCurve(first.internal(), samples, output_count, minimum, maximum);
        },
        .log_normal => {
            if (second.m <= 0) return @intFromEnum(Status.invalid_argument);
            if (!exponentIn(first, -1_000_000, 27) or
                !exponentIn(second, -1_000_000, 23))
                return @intFromEnum(Status.numeric_error);
            logNormalCurve(first.internal(), second.internal(), samples, minimum, maximum);
        },
        .beta => {
            if (first.m <= 0 or second.m <= 0)
                return @intFromEnum(Status.invalid_argument);
            if (!exponentIn(first, -20, 20) or !exponentIn(second, -20, 20))
                return @intFromEnum(Status.numeric_error);
            betaCurve(first.internal(), second.internal(), samples, minimum, maximum);
        },
        .gamma => {
            if (first.m <= 0 or second.m <= 0)
                return @intFromEnum(Status.invalid_argument);
            if (!exponentIn(first, -20, 20) or !exponentIn(second, -20, 20))
                return @intFromEnum(Status.numeric_error);
            gammaCurve(first.internal(), second.internal(), samples, minimum, maximum);
        },
        .weibull => {
            if (first.m <= 0 or second.m <= 0)
                return @intFromEnum(Status.invalid_argument);
            if (!exponentIn(first, -3, 20) or !exponentIn(second, -20, 20))
                return @intFromEnum(Status.numeric_error);
            weibullCurve(first.internal(), second.internal(), samples, minimum, maximum);
        },
        .pareto => {
            if (first.m <= 0 or second.m <= 0) return errorStatus(error.InvalidArgument);
            if (!exponentIn(first, 0, 20) or !exponentIn(second, -20, 20)) return errorStatus(error.NumericError);
            paretoCurve(first.internal(), second.internal(), samples, minimum, maximum);
        },
        .zipf => {
            if (!power_laws.validZipfShape(first.internal()) or second.m <= 0 or second.e < 0 or second.e > 20)
                return errorStatus(error.InvalidArgument);
            const ranks = fixed.toIntTrunc(second.internal());
            if (ranks > power_laws.max_ranks or fixed.cmp(second.internal(), fixed.fromInt(ranks)) != 0)
                return errorStatus(error.InvalidArgument);
            zipfCurve(first.internal(), @intCast(ranks), samples, output_count, minimum, maximum);
        },
        .binomial => {
            if (first.m < 0 or first.e > 21 or second.m < 0 or
                fixed.cmp(second.internal(), fixed.fromInt(1)) > 0) return errorStatus(error.InvalidArgument);
            if (!exponentIn(second, -1_000_000, 0)) return errorStatus(error.NumericError);
            const trials = fixed.toIntTrunc(first.internal());
            if (trials > binomial.max_trials or fixed.cmp(first.internal(), fixed.fromInt(trials)) != 0)
                return errorStatus(error.InvalidArgument);
            binomialCurve(trials, second.internal(), samples, output_count, minimum, maximum);
        },
        .cauchy, .student_t => {
            const degrees = if (distribution == .cauchy) Fixed.fromInternal(fixed.fromInt(1)) else first;
            const location = if (distribution == .cauchy) first else Fixed.fromInternal(fixed.Fixed.zero);
            checkStudentParams(degrees, second, location) catch |err| return errorStatus(err);
            studentTCurve(degrees.internal(), second.internal(), location.internal(), samples, minimum, maximum);
        },
        .edge_biased, .log_uniform => {
            const lo = fixed.toIntTrunc(first.internal());
            const hi = fixed.toIntTrunc(second.internal());
            if (fixed.cmp(first.internal(), fixed.fromInt(lo)) != 0 or
                fixed.cmp(second.internal(), fixed.fromInt(hi)) != 0) return errorStatus(error.InvalidArgument);
            output_count.* = if (distribution == .edge_biased)
                fuzz_ranges.edgeCurve(fuzz_ranges.Edge.init(lo, hi) catch |err| return errorStatus(err), samples)
            else
                fuzz_ranges.logCurve(fuzz_ranges.LogUniform.init(lo, hi) catch |err| return errorStatus(err), samples);
            minimum.* = first;
            maximum.* = second;
        },
    }
    return @intFromEnum(Status.ok);
}

pub export fn randomz_fixed_from_int(value: i64) callconv(.c) Fixed {
    return Fixed.fromInternal(fixed.fromInt(value));
}

pub export fn randomz_fixed_to_int_trunc(value: Fixed, out: ?*i64) callconv(.c) c_int {
    if (!validFixed(value)) return @intFromEnum(Status.invalid_argument);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    output.* = fixed.toIntTrunc(value.internal());
    return @intFromEnum(Status.ok);
}

pub export fn randomz_fixed_to_int_round(value: Fixed, out: ?*i64) callconv(.c) c_int {
    if (!validFixed(value)) return @intFromEnum(Status.invalid_argument);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    output.* = roundToInt(value.internal());
    return @intFromEnum(Status.ok);
}

pub export fn randomz_fixed_parse(
    text: ?[*]const u8,
    length: usize,
    out: ?*Fixed,
) callconv(.c) c_int {
    const input = text orelse return @intFromEnum(Status.invalid_argument);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const parsed = fixed.parse(input[0..length]) orelse
        return @intFromEnum(Status.invalid_argument);
    output.* = Fixed.fromInternal(parsed);
    return @intFromEnum(Status.ok);
}

pub export fn randomz_geometric_probability_parse(text: ?[*]const u8, length: usize, out: ?*Fixed) callconv(.c) c_int {
    const input = text orelse return errorStatus(error.InvalidArgument);
    const output = out orelse return errorStatus(error.InvalidArgument);
    const parsed = geometric.parseProbability(input[0..length]) orelse return errorStatus(error.InvalidArgument);
    output.* = Fixed.fromInternal(parsed);
    return 0;
}

pub export fn randomz_count_format(input: ?[*]const u8, length: usize, radix: u8, scratch: ?[*]u32, scratch_capacity: usize, out: ?[*]u8, capacity: usize, written: ?*usize) callconv(.c) c_int {
    const encoded = input orelse return errorStatus(error.InvalidArgument);
    const workspace = scratch orelse return errorStatus(error.InvalidArgument);
    const output = out orelse return errorStatus(error.InvalidArgument);
    const output_length = written orelse return errorStatus(error.InvalidArgument);
    _ = geometric.magnitude(encoded[0..length]) catch |err| return errorStatus(err);
    if (radix != 10 and radix != 16) return errorStatus(error.InvalidArgument);
    output_length.* = 0;
    output_length.* = geometric.formatCount(encoded[0..length], radix, workspace[0..scratch_capacity], output[0..capacity]) catch |err| return errorStatus(err);
    return 0;
}

pub export fn randomz_fixed_parse_int_safe(
    text: ?[*]const u8,
    length: usize,
    out: ?*i64,
) callconv(.c) c_int {
    const input = text orelse return @intFromEnum(Status.invalid_argument);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    output.* = fixed.parseIntSafe(input[0..length]) orelse
        return @intFromEnum(Status.invalid_argument);
    return @intFromEnum(Status.ok);
}

pub export fn randomz_fixed_format(
    value: Fixed,
    decimal_places: usize,
    out: ?[*]u8,
    capacity: usize,
    written: ?*usize,
) callconv(.c) c_int {
    if (!validFixed(value)) return @intFromEnum(Status.invalid_argument);
    const output = out orelse return @intFromEnum(Status.invalid_argument);
    const output_length = written orelse return @intFromEnum(Status.invalid_argument);
    if (decimal_places > capacity) return @intFromEnum(Status.buffer_too_small);
    const rendered = fixed.toString(
        value.internal(),
        decimal_places,
        output[0..capacity],
    ) catch |err| return switch (err) {
        error.BufferTooSmall => @intFromEnum(Status.buffer_too_small),
        error.IntegerPartTooLong => @intFromEnum(Status.numeric_error),
    };
    output_length.* = rendered.len;
    return @intFromEnum(Status.ok);
}

test "buffered DRBG preserves XOF bytes, logical position, seeks, and wiping" {
    var buffered: BufferedDrbg = undefined;
    const seed = [_]u8{0x39} ** 32;
    try std.testing.expectEqual(@as(c_int, 0), randomz_buffered_drbg_init(&buffered, &seed));
    var plain: Drbg = undefined;
    try std.testing.expectEqual(@as(c_int, 0), randomz_drbg_init(&plain, &seed));
    const starts = [_]u64{ 0, 1, 63, 64, 1023, 1024, 1025, max_exact_position - 5000 };
    const counts = [_]usize{ 0, 1, 4, 8, 63, 64, 1023, 1024, 2049 };
    for (starts) |start| {
        try std.testing.expectEqual(@as(c_int, 0), randomz_buffered_drbg_seek(&buffered, start));
        try std.testing.expectEqual(@as(c_int, 0), randomz_drbg_seek(&plain, start));
        for (counts) |count| {
            var expected: [2049]u8 = undefined;
            var actual: [2049]u8 = undefined;
            try std.testing.expectEqual(@as(c_int, 0), randomz_drbg_fill(&plain, &expected, count));
            try std.testing.expectEqual(@as(c_int, 0), randomz_buffered_drbg_fill(&buffered, &actual, count));
            try std.testing.expectEqualSlices(u8, expected[0..count], actual[0..count]);
            try std.testing.expectEqual(plain.position, buffered.state.position);
        }
    }
    try std.testing.expectEqual(@as(c_int, 0), randomz_buffered_drbg_seek(&buffered, 0));
    var byte: [1]u8 = undefined;
    try std.testing.expectEqual(@as(c_int, 0), randomz_buffered_drbg_fill(&buffered, &byte, 1));
    try std.testing.expectEqual(@as(u64, 1), buffered.state.position);
    try std.testing.expectEqual(@as(u64, 1024), buffered.cache_len);
    var key: [32]u8 = undefined;
    var position: u64 = 0;
    try std.testing.expectEqual(@as(c_int, 0), randomz_buffered_drbg_get_state(&buffered, &key, &position));
    try std.testing.expectEqual(@as(u64, 1), position);
    try std.testing.expectEqual(@as(c_int, 0), randomz_buffered_drbg_set_state(&buffered, &key, 0));
    try std.testing.expectEqual(@as(u64, 0), buffered.cache_len);
    for (buffered.cache) |b| try std.testing.expectEqual(@as(u8, 0), b);
    try std.testing.expectEqual(@as(c_int, 0), randomz_buffered_drbg_seek(&buffered, max_exact_position - 1));
    var untouched = [_]u8{0xa5} ** 2;
    try std.testing.expectEqual(@as(c_int, 3), randomz_buffered_drbg_fill(&buffered, &untouched, 2));
    try std.testing.expectEqualSlices(u8, &.{ 0xa5, 0xa5 }, &untouched);
    try std.testing.expectEqual(max_exact_position - 1, buffered.state.position);
    try std.testing.expectEqual(@as(c_int, 0), randomz_buffered_drbg_fill(&buffered, &byte, 1));
    try std.testing.expectEqual(max_exact_position, buffered.state.position);
    try std.testing.expectEqual(@as(c_int, 0), randomz_buffered_drbg_fill(&buffered, null, 0));
    try std.testing.expectEqual(@as(c_int, 3), randomz_buffered_drbg_fill(&buffered, &byte, 1));
    randomz_buffered_drbg_zeroize(&buffered);
    for (std.mem.asBytes(&buffered)) |b| try std.testing.expectEqual(@as(u8, 0), b);
}

test "distribution curves are normalized, parameter-aware, and bounded" {
    const zero = Fixed.fromInternal(fixed.Fixed.zero);
    const one = Fixed.fromInternal(fixed.fromInt(1));
    const two = Fixed.fromInternal(fixed.fromInt(2));
    const three = Fixed.fromInternal(fixed.fromInt(3));
    var heights: [64]u16 = undefined;
    var written: usize = 0;
    var x_min: Fixed = undefined;
    var x_max: Fixed = undefined;

    try std.testing.expectEqual(@as(c_int, 0), randomz_distribution_curve(
        @intFromEnum(Distribution.exponential),
        two,
        zero,
        &heights,
        heights.len,
        &written,
        &x_min,
        &x_max,
    ));
    try std.testing.expectEqual(heights.len, written);
    try std.testing.expectEqual(std.math.maxInt(u16), heights[0]);
    try std.testing.expect(heights[heights.len - 1] < heights[0]);
    try std.testing.expectEqual(@as(i64, 0), fixed.toIntTrunc(x_min.internal()));
    try std.testing.expectEqual(@as(i64, 3), fixed.toIntTrunc(x_max.internal()));

    try std.testing.expectEqual(@as(c_int, 0), randomz_distribution_curve(
        @intFromEnum(Distribution.poisson),
        one,
        zero,
        &heights,
        heights.len,
        &written,
        &x_min,
        &x_max,
    ));
    try std.testing.expectEqual(@as(usize, 9), written);
    try std.testing.expectEqual(std.math.maxInt(u16), heights[0]);
    try std.testing.expectEqual(std.math.maxInt(u16), heights[1]);

    try std.testing.expectEqual(@as(c_int, 0), randomz_distribution_curve(
        @intFromEnum(Distribution.beta),
        one,
        three,
        &heights,
        heights.len,
        &written,
        &x_min,
        &x_max,
    ));
    try std.testing.expect(heights[0] > heights[heights.len - 1]);
    try std.testing.expectEqual(
        @as(c_int, @intFromEnum(Status.invalid_argument)),
        randomz_distribution_curve(
            @intFromEnum(Distribution.normal),
            zero,
            one,
            &heights,
            1,
            &written,
            &x_min,
            &x_max,
        ),
    );
}

fn testDrbgFill(context: ?*anyopaque, out: [*]u8, count: usize) callconv(.c) c_int {
    const state: *Drbg = @ptrCast(@alignCast(context.?));
    drbgFill(state, out[0..count]) catch |err| return errorStatus(err);
    return 0;
}

const ScriptedDraws = struct {
    draws: []const u64,
    calls: usize = 0,
    fail_on_call: ?usize = null,
};

fn scriptedFill(context: ?*anyopaque, out: [*]u8, count: usize) callconv(.c) c_int {
    const script: *ScriptedDraws = @ptrCast(@alignCast(context.?));
    script.calls += 1;
    if (script.fail_on_call == script.calls or script.calls > script.draws.len) return 2;
    const draw = script.draws[script.calls - 1];
    if (count == 4) {
        const value: u32 = @truncate(draw);
        out[0] = @truncate(value >> 24);
        out[1] = @truncate(value >> 16);
        out[2] = @truncate(value >> 8);
        out[3] = @truncate(value);
        return 0;
    }
    if (count == 8) {
        for (0..8) |i| out[i] = @truncate(draw >> @intCast(56 - i * 8));
        return 0;
    }
    return 2;
}

test "C ABI DRBG reproduces the Lua oracle's seed-42 stream" {
    var seed = [_]u8{0} ** 32;
    seed[31] = 42;
    var state: Drbg = undefined;
    try std.testing.expectEqual(@as(c_int, 0), randomz_drbg_init(&state, &seed));

    var actual: [64]u8 = undefined;
    try std.testing.expectEqual(@as(c_int, 0), randomz_drbg_fill(&state, &actual, actual.len));
    var expected_buffer: [64]u8 = undefined;
    const expected = try std.fmt.hexToBytes(
        &expected_buffer,
        "69dfe2e9b579cf6dfe3d71b11024db6eb49d5b9861505b3ecfc3d379a6dc8f04" ++
            "b6900db333d20760661226da010db589c5080aaf5f6068fc0874ce62aca36f60",
    );
    try std.testing.expectEqualSlices(u8, expected, &actual);
    try std.testing.expectEqual(@as(u64, 64), state.position);
}

test "generic callback range dogfoods the exported DRBG state" {
    var seed = [_]u8{0} ** 32;
    seed[31] = 42;
    var state: Drbg = undefined;
    _ = randomz_drbg_init(&state, &seed);
    const source = Source{ .fill = testDrbgFill, .context = &state };
    const expected = [_]i64{ 97, 53, 65, 26, 80, 90, 69, 88, 3, 64 };
    for (expected) |want| try std.testing.expectEqual(want, try range(source, 0, 99));
}

test "bounded sampling forces u32/u64 rejection, exact divisors, and retry failure" {
    var u32_reject = ScriptedDraws{ .draws = &.{ 0xffff_ffff, 123 } };
    try std.testing.expectEqual(
        @as(i64, 23),
        try range(.{ .fill = scriptedFill, .context = &u32_reject }, 0, 99),
    );
    try std.testing.expectEqual(@as(usize, 2), u32_reject.calls);

    const wide_span: u64 = 0x1_0000_0001;
    var u64_reject = ScriptedDraws{ .draws = &.{ std.math.maxInt(u64), wide_span + 7 } };
    try std.testing.expectEqual(
        @as(i64, 7),
        try range(.{ .fill = scriptedFill, .context = &u64_reject }, 0, wide_span - 1),
    );
    try std.testing.expectEqual(@as(usize, 2), u64_reject.calls);

    var u32_exact = ScriptedDraws{ .draws = &.{0xffff_ffff} };
    try std.testing.expectEqual(
        @as(i64, 255),
        try range(.{ .fill = scriptedFill, .context = &u32_exact }, 0, 255),
    );
    try std.testing.expectEqual(@as(usize, 1), u32_exact.calls);

    const power_two_span: u64 = 0x2_0000_0000;
    var u64_exact = ScriptedDraws{ .draws = &.{std.math.maxInt(u64)} };
    try std.testing.expectEqual(
        @as(i64, @intCast(power_two_span - 1)),
        try range(.{ .fill = scriptedFill, .context = &u64_exact }, 0, power_two_span - 1),
    );
    try std.testing.expectEqual(@as(usize, 1), u64_exact.calls);

    var failed_retry = ScriptedDraws{
        .draws = &.{ 0xffff_ffff, 0 },
        .fail_on_call = 2,
    };
    try std.testing.expectError(
        error.FillFailed,
        range(.{ .fill = scriptedFill, .context = &failed_retry }, 0, 99),
    );
    try std.testing.expectEqual(@as(usize, 2), failed_retry.calls);
}

test "C ABI state seek, chunking, overflow, and null callback contracts" {
    var seed = [_]u8{0} ** 32;
    seed[31] = 42;
    var initial: Drbg = undefined;
    try std.testing.expectEqual(@as(c_int, 0), randomz_drbg_init(&initial, &seed));

    var first: [17]u8 = undefined;
    try std.testing.expectEqual(@as(c_int, 0), randomz_drbg_fill(&initial, &first, first.len));
    var key: [32]u8 = undefined;
    var position: u64 = undefined;
    try std.testing.expectEqual(
        @as(c_int, 0),
        randomz_drbg_get_state(&initial, &key, &position),
    );
    try std.testing.expectEqual(@as(u64, 17), position);

    var resumed: Drbg = undefined;
    try std.testing.expectEqual(
        @as(c_int, 0),
        randomz_drbg_set_state(&resumed, &key, position),
    );
    var rest: [47]u8 = undefined;
    try std.testing.expectEqual(@as(c_int, 0), randomz_drbg_fill(&resumed, &rest, rest.len));

    var one_shot_state: Drbg = undefined;
    _ = randomz_drbg_init(&one_shot_state, &seed);
    var one_shot: [64]u8 = undefined;
    _ = randomz_drbg_fill(&one_shot_state, &one_shot, one_shot.len);
    try std.testing.expectEqualSlices(u8, one_shot[0..17], &first);
    try std.testing.expectEqualSlices(u8, one_shot[17..], &rest);

    try std.testing.expectEqual(
        @as(c_int, @intFromEnum(Status.ok)),
        randomz_drbg_set_state(&resumed, &key, max_exact_position),
    );
    try std.testing.expectEqual(
        @as(c_int, @intFromEnum(Status.ok)),
        randomz_drbg_fill(&resumed, null, 0),
    );
    var byte: u8 = undefined;
    try std.testing.expectEqual(
        @as(c_int, @intFromEnum(Status.position_overflow)),
        randomz_drbg_fill(&resumed, @ptrCast(&byte), 1),
    );
    try std.testing.expectEqual(max_exact_position, resumed.position);

    var sampled: i64 = undefined;
    try std.testing.expectEqual(
        @as(c_int, @intFromEnum(Status.invalid_argument)),
        randomz_range(null, null, 0, 1, &sampled),
    );
}
