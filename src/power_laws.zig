//! Caller-owned fixed-point Pareto and bounded Zipf sampling.
const fixed = @import("fixed");

pub const block_capacity = 21;
pub const max_ranks = 1 << 20;
const grid_power = 48;

pub fn validZipfShape(shape: fixed.Fixed) bool {
    return shape.m >= fixed.fromInt(1).m and shape.e >= -3 and
        (shape.e < 1 or (shape.e == 1 and shape.m == fixed.fromInt(1).m));
}

pub fn pareto(
    source: anytype,
    comptime uniform: anytype,
    shape: fixed.Fixed,
    scale: fixed.Fixed,
) !fixed.Fixed {
    const one = fixed.fromInt(1);
    if (shape.m < one.m or scale.m < one.m) return error.InvalidArgument;
    if (shape.e < 0 or shape.e > 20 or scale.e < -20 or scale.e > 20)
        return error.NumericError;
    const draw = try uniform(source);
    const u = if (draw.m == 0) fixed.Fixed{ .m = one.m, .e = -32 } else draw;
    if (fixed.cmp(shape, one) == 0) return fixed.div(scale, u);
    return fixed.mul(scale, fixed.exp(fixed.div(fixed.neg(fixed.ln(u)), shape)));
}

/// Prepared quantized mass for aligned blocks of consecutive ranks.
pub const Zipf = struct {
    shape: fixed.Fixed,
    ranks: u32,
    count: usize,
    ends: [block_capacity]i64,

    pub fn init(shape: fixed.Fixed, ranks: u32) !Zipf {
        const one = fixed.fromInt(1);
        if (shape.m < one.m or ranks == 0 or ranks > max_ranks) return error.InvalidArgument;
        if (!validZipfShape(shape)) return error.NumericError;

        const count: usize = 32 - @clz(ranks);
        const slope = fixed.sub(one, shape);
        const anchor: i64 = if (slope.m > 0) @as(i64, @intCast(count - 1)) else 0;
        const log_slope = fixed.mul(slope, fixed.LN2);
        var plan: Zipf = .{ .shape = shape, .ranks = ranks, .count = count, .ends = @splat(0) };
        var total: i64 = 0;
        for (plan.ends[0..count], 0..) |*end, index| {
            const exponent = fixed.mul(log_slope, fixed.fromInt(@as(i64, @intCast(index)) - anchor));
            const mass = fixed.exp(exponent);
            total += fixed.toIntTrunc(.{ .m = mass.m, .e = mass.e + grid_power });
            end.* = total;
        }
        return plan;
    }

    pub fn sample(
        plan: *const Zipf,
        source: anytype,
        comptime range: anytype,
        comptime uniform: anytype,
    ) !i64 {
        if (plan.ranks == 1) return 1;
        const total = plan.ends[plan.count - 1];
        const one = fixed.fromInt(1);
        while (true) {
            const ticket = try range(source, 0, total - 1);
            var lower: usize = 0;
            var upper = plan.count - 1;
            while (lower < upper) {
                const middle = (lower + upper) / 2;
                if (ticket < plan.ends[middle]) upper = middle else lower = middle + 1;
            }
            const start = @as(i64, 1) << @as(u6, @intCast(lower));
            const rank = try range(source, start, start * 2 - 1);
            if (rank > plan.ranks) continue;
            if (rank == start) return rank;
            const ratio = fixed.div(fixed.fromInt(start), fixed.fromInt(rank));
            const p = if (fixed.cmp(plan.shape, one) == 0) ratio else fixed.pow(ratio, plan.shape);
            if (fixed.cmp(try uniform(source), p) < 0) return rank;
        }
    }
};
