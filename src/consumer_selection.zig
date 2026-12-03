//! Versioned sparse uniform and weighted selection, independent of their byte source.
const std = @import("std");

pub const domain: u64 = 1 << 53;
pub const Error = error{InvalidArgument};
pub const WeightError = enum(u8) { negative = 1, overflow = 2, zero_total = 3 };

pub fn weightAdd(total: i64, weight: i64) Error!i64 {
    const signed_domain: i64 = domain;
    if (total < 0 or weight < 0 or total > signed_domain or weight > signed_domain - total)
        return error.InvalidArgument;
    return total + weight;
}

pub fn weightTotal(weights: []const i64, why: *?WeightError) Error!i64 {
    var total: i64 = 0;
    for (weights) |weight| {
        total = weightAdd(total, weight) catch {
            why.* = if (weight < 0) .negative else .overflow;
            return error.InvalidArgument;
        };
    }
    if (total == 0) {
        why.* = .zero_total;
        return error.InvalidArgument;
    }
    return total;
}

pub fn weightedIndex(weights: []const i64, draw: anytype, source: anytype, why: *?WeightError) !usize {
    const total = try weightTotal(weights, why);
    var remaining = try draw(source, 1, total);
    for (weights, 0..) |weight, index| {
        if (remaining <= weight) return index;
        remaining -= weight;
    }
    unreachable; // The library's draw returns a validated value in [1,total].
}

/// Partial Fisher-Yates over a virtual [0,n) array. Allocate before drawing;
/// the caller must discard the output if a source error interrupts sampling.
pub fn distinct(allocator: std.mem.Allocator, n: u64, out: []u64, draw: anytype, source: anytype) !void {
    if (n > domain or out.len > n) return error.InvalidArgument;
    if (out.len == 0) return;
    var swaps: std.AutoHashMapUnmanaged(u64, u64) = .empty;
    defer swaps.deinit(allocator);
    try swaps.ensureTotalCapacity(allocator, std.math.cast(u32, out.len) orelse return error.OutOfMemory);
    for (out, 0..) |*value, offset| {
        const last = n - 1 - offset;
        const index: u64 = @intCast(try draw(source, 0, @intCast(last)));
        value.* = swaps.get(index) orelse index;
        const tail = if (swaps.fetchRemove(last)) |entry| entry.value else last;
        if (index != last) swaps.putAssumeCapacity(index, tail);
    }
}
