const std = @import("std");
const randomz = @import("randomz");

test "a downstream Zig package consumes the public randomz module" {
    var seed = [_]u8{0} ** 32;
    seed[31] = 42;
    var state: randomz.Drbg = undefined;
    try std.testing.expectEqual(
        @as(c_int, 0),
        randomz.randomz_drbg_init(&state, &seed),
    );

    var actual: [64]u8 = undefined;
    try std.testing.expectEqual(
        @as(c_int, 0),
        randomz.randomz_drbg_fill(&state, &actual, actual.len),
    );
    var expected_buffer: [64]u8 = undefined;
    const expected = try std.fmt.hexToBytes(
        &expected_buffer,
        "69dfe2e9b579cf6dfe3d71b11024db6eb49d5b9861505b3ecfc3d379a6dc8f04" ++
            "b6900db333d20760661226da010db589c5080aaf5f6068fc0874ce62aca36f60",
    );
    try std.testing.expectEqualSlices(u8, expected, &actual);
}

test "a downstream consumer imports geometric preparation and unsigned BLIP" {
    const p = randomz.geometric.parseProbability("2^-100").?;
    const prepared = try randomz.geometric.Prepared.init(p);
    try std.testing.expectEqual(@as(usize, 38), prepared.tail_bits);
    var magnitude = [_]u8{0} ** 32;
    magnitude[0] = 128;
    const length = try randomz.geometric.encodeInPlace(&magnitude, 1);
    try std.testing.expectEqualSlices(u8, &.{ 129, 128 }, magnitude[0..length]);
}

test "native constructors preserve frozen independent LuaJIT value and cursor vectors" {
    const fixed = randomz.Fixed.fromInt;
    var seed = [_]u8{0} ** 32;
    seed[31] = 42;
    const cases = [_]struct { shape: randomz.BoundedShape, values: [8]i64, cursor: u64 }{
        .{ .shape = .{ .normal = .{ .mean = fixed(0), .stddev = fixed(2) } }, .values = .{ -1, -3, -3, -3, -1, 1, 0, -3 }, .cursor = 72 },
        .{ .shape = .{ .exponential = .{ .anchor = -2, .rate = fixed(1) } }, .values = .{ -1, -2, -2, 1, -2, -1, -2, -2 }, .cursor = 32 },
        .{ .shape = .{ .beta = .{ .alpha = fixed(2), .beta = fixed(5) } }, .values = .{ -1, -1, -2, -1, 1, -2, 0, 0 }, .cursor = 220 },
        .{ .shape = .{ .log_normal = .{ .mean = fixed(0), .stddev = fixed(1) } }, .values = .{ 1, 0, 0, 0, 0, 1, 1, 1 }, .cursor = 64 },
    };
    for (cases) |case| {
        var rng = randomz.Drbg.init(&seed);
        defer rng.zeroize();
        const bounded = try randomz.BoundedInteger.init(-3, 6, case.shape);
        for (case.values) |expected| try std.testing.expectEqual(expected, try bounded.sample(rng.source()));
        try std.testing.expectEqual(case.cursor, rng.position);
    }
    var rng = randomz.Drbg.init(&seed);
    defer rng.zeroize();
    var choices: [6]u64 = undefined;
    try randomz.distinct(rng.source(), std.testing.allocator, 1 << 40, &choices);
    try std.testing.expectEqualSlices(u64, &.{ 1003772039021, 760496724191, 654491358708, 522531363453, 769716406164, 936353992775 }, &choices);
    try std.testing.expectEqual(@as(u64, 48), rng.position);
    try rng.seek(0);
    for ([_]usize{ 3, 1, 1, 1, 1, 1, 3, 3 }) |index| {
        try std.testing.expectEqual(index, try randomz.weightedIndex(rng.source(), &.{ 0, 7, 0, 3 }));
    }
    try std.testing.expectEqual(@as(u64, 32), rng.position);
}

test "static refusals, scratch failure and results wider than u64 are distinct" {
    var seed = [_]u8{0} ** 32;
    seed[31] = 42;
    var rng = randomz.Drbg.init(&seed);
    defer rng.zeroize();
    const p = randomz.geometric.parseProbability("2^-100").?;
    const prepared = try randomz.geometric.Prepared.init(p);
    var scratch: [32]u8 = undefined;
    var out: [1]u64 = undefined;
    try std.testing.expectError(error.BufferTooSmall, randomz.geometricU64(rng.source(), prepared, scratch[0..1]));
    try std.testing.expectError(error.InvalidArgument, randomz.distinct(rng.source(), std.testing.allocator, 0, &out));
    try std.testing.expectError(error.InvalidArgument, randomz.weightedIndex(rng.source(), &.{ 0, 0 }));
    try std.testing.expectEqual(@as(u64, 0), rng.position);
    try std.testing.expectError(error.ResultOverflow, randomz.geometricU64(rng.source(), prepared, &scratch));
    const consumed = rng.position;
    try rng.seek(0);
    const magnitude = try randomz.geometric.sample(prepared, rng.source(), &scratch);
    try std.testing.expect(magnitude > 8);
    try std.testing.expectEqual(consumed, rng.position);
}

fn rejectingFill(context: ?*anyopaque, out: [*]u8, length: usize) callconv(.c) c_int {
    const position: *usize = @ptrCast(@alignCast(context.?));
    position.* += length;
    @memset(out[0..length], 0x80);
    return 0;
}

test "bounded conditional sampling cannot hang on a supported but near-empty interval" {
    var bytes: usize = 0;
    const source: randomz.Source = .{ .fill = rejectingFill, .context = &bytes };
    const shape: randomz.BoundedShape = .{ .exponential = .{ .anchor = -2, .rate = randomz.Fixed.fromInt(1 << 20) } };
    try std.testing.expectError(error.InvalidArgument, randomz.BoundedInteger.init(3, 2, shape));
    try std.testing.expectEqual(@as(i64, 3), try (try randomz.BoundedInteger.init(3, 3, shape)).sample(source));
    try std.testing.expectEqual(@as(usize, 0), bytes);
    try std.testing.expectError(error.SamplingExhausted, (try randomz.BoundedInteger.init(0, 3, shape)).sample(source));
    try std.testing.expectEqual(@as(usize, 4096), bytes);
}
