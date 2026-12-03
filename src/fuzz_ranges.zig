//! Integer sampler plans for fuzzing. The caller supplies an inclusive
//! uniform draw, and all admission and rejection is independent of I/O.
const std = @import("std");
const fixed = @import("fixed");

pub const exact_limit: i64 = 1 << 53;
pub const anchor_capacity = 320;

pub fn validBounds(lo: i64, hi: i64) bool {
    return lo >= -exact_limit and hi <= exact_limit and lo <= hi and hi - lo < exact_limit;
}

pub const Edge = extern struct {
    lo: i64,
    hi: i64,
    anchors: [anchor_capacity]i64 = @splat(0),
    count: usize = 0,

    fn add(plan: *Edge, point: i64) void {
        if (point < plan.lo or point > plan.hi) return;
        if (plan.count != 0 and plan.anchors[plan.count - 1] == point) return;
        plan.anchors[plan.count] = point;
        plan.count += 1;
    }

    pub fn init(lo: i64, hi: i64) error{InvalidArgument}!Edge {
        if (!validBounds(lo, hi)) return error.InvalidArgument;
        var plan: Edge = .{ .lo = lo, .hi = hi };
        plan.add(lo);
        // Low-power neighborhoods overlap only at -5..5. The rest are
        // disjoint, so this emits ascending distinct anchors without sorting.
        var exponent: u6 = 53;
        while (exponent >= 3) : (exponent -= 1) {
            const center = -(@as(i64, 1) << exponent);
            plan.add(center - 1);
            plan.add(center);
            plan.add(center + 1);
        }
        for (0..11) |i| plan.add(@as(i64, @intCast(i)) - 5);
        for (3..54) |i| {
            const center = @as(i64, 1) << @as(u6, @intCast(i));
            plan.add(center - 1);
            plan.add(center);
            plan.add(center + 1);
        }
        plan.add(hi);
        return plan;
    }

    pub fn sample(plan: *const Edge, source: anytype, comptime draw: anytype) !i64 {
        if (plan.lo == plan.hi) return plan.lo;
        if (try draw(source, 0, 1) != 0) return draw(source, plan.lo, plan.hi);
        const index = try draw(source, 1, @intCast(plan.count));
        return plan.anchors[@intCast(index - 1)];
    }
};

pub const LogUniform = struct {
    lo: i64,
    hi: i64,
    first: u6,
    last: u6,

    pub fn init(lo: i64, hi: i64) error{InvalidArgument}!LogUniform {
        if (lo <= 0 or !validBounds(lo, hi)) return error.InvalidArgument;
        return .{
            .lo = lo,
            .hi = hi,
            .first = @intCast(63 - @clz(@as(u64, @intCast(lo)))),
            .last = @intCast(63 - @clz(@as(u64, @intCast(hi)))),
        };
    }

    pub fn sample(plan: LogUniform, source: anytype, comptime draw: anytype) !i64 {
        if (plan.lo == plan.hi) return plan.lo;
        if (plan.last - plan.first <= 1) {
            while (true) {
                const value = try draw(source, plan.lo, plan.hi);
                if (try draw(source, 1, value) <= plan.lo) return value;
            }
        }
        while (true) {
            const exponent: u6 = @intCast(try draw(source, plan.first, plan.last));
            const base = @as(i64, 1) << exponent;
            const offset = try draw(source, 0, base - 1);
            // Check the offset first; even the padded part of the highest
            // block uses exactly representable draw endpoints on all cores.
            if (offset < plan.lo - base or offset > plan.hi - base) continue;
            const value = base + offset;
            if (try draw(source, 1, value) <= base) return value;
        }
    }
};

// Quotient/remainder keeps the largest intermediate inside the exact signed
// integer span, even for a 2^53-wide range and 4,096 output columns.
fn gridOffset(index: usize, denominator: i64, span: i64) i64 {
    const i: i64 = @intCast(index);
    return i * @divTrunc(span, denominator) +
        @divTrunc(i * @mod(span, denominator) + @divTrunc(denominator, 2), denominator);
}

pub fn edgeCurve(plan: Edge, heights: []u16) usize {
    const span = plan.hi - plan.lo;
    const count: usize = @intCast(@min(@as(u64, heights.len), @as(u64, @intCast(span + 1))));
    if (count == 1) {
        heights[0] = 65535;
        return count;
    }
    const n: i64 = @intCast(plan.count);
    const base = fixed.div(fixed.fromInt(n), fixed.fromInt(span + 1 + n));
    @memset(heights[0..count], @intCast(fixed.toIntTrunc(fixed.mul(base, fixed.fromInt(65535)))));
    const denominator: i64 = @intCast(count - 1);
    // Preserve every spike in the nearest column when the chart is compressed.
    var i: usize = 0;
    for (plan.anchors[0..plan.count]) |anchor| {
        const target = anchor - plan.lo;
        while (i + 1 < count) : (i += 1) {
            const left = gridOffset(i, denominator, span);
            const right = gridOffset(i + 1, denominator, span);
            if (2 * (target - left) <= right - left) break;
        }
        heights[i] = 65535;
    }
    return count;
}

pub fn logCurve(plan: LogUniform, heights: []u16) usize {
    const span = plan.hi - plan.lo;
    const count: usize = @intCast(@min(@as(u64, heights.len), @as(u64, @intCast(span + 1))));
    const denominator: i64 = @intCast(count - 1);
    const first = fixed.fromInt(plan.lo);
    for (heights[0..count], 0..) |*point, i| {
        const value = if (denominator == 0) plan.lo else plan.lo + gridOffset(i, denominator, span);
        const relative = fixed.div(first, fixed.fromInt(value));
        point.* = @intCast(fixed.toIntTrunc(fixed.mul(relative, fixed.fromInt(65535))));
    }
    return count;
}

test "edge anchors are ascending, unique, and include signed bounds" {
    const plan = try Edge.init(-3, 10);
    try std.testing.expectEqualSlices(i64, &.{ -3, -2, -1, 0, 1, 2, 3, 4, 5, 7, 8, 9, 10 }, plan.anchors[0..plan.count]);
    try std.testing.expectError(error.InvalidArgument, Edge.init(-exact_limit, 1));
    var heights: [14]u16 = undefined;
    try std.testing.expectEqual(@as(usize, 14), edgeCurve(plan, &heights));
    try std.testing.expectEqual(@as(u16, 65535), heights[0]);
    try std.testing.expect(heights[9] < heights[8] and heights[10] == 65535);
}
