//! Binomial counts using beta-order-statistic splitting and an exact dyadic
//! Bernoulli suffix. Entropy and seeded sources use the same operations.
const fixed = @import("fixed");

pub const max_trials: u32 = 1 << 21;
const direct_trials = 24;

fn bernoulli(source: anytype, input: fixed.Fixed) !bool {
    var probability = input;
    while (true) {
        const scaled: fixed.Fixed = .{ .m = probability.m, .e = probability.e + 32 };
        const integral = fixed.toIntTrunc(scaled);
        const digit: i64 = try source.u32be();
        if (digit != integral) return digit < integral;
        probability = fixed.sub(scaled, fixed.fromInt(integral));
        if (probability.m == 0) return false;
    }
}

pub fn sample(source: anytype, comptime beta: anytype, trials: u32, probability: fixed.Fixed) !i64 {
    const one = fixed.fromInt(1);
    if (trials > max_trials or fixed.cmp(probability, one) > 0 or probability.m < 0)
        return error.InvalidArgument;
    if (probability.m != 0 and probability.e < -1_000_000) return error.NumericError;
    var n = trials;
    var p = probability;
    var offset: i64 = 0;
    while (true) {
        if (n == 0 or p.m == 0) return offset;
        if (fixed.cmp(p, one) == 0) return offset + n;
        if (n <= direct_trials) {
            for (0..n) |_| {
                if (try bernoulli(source, p)) offset += 1;
            }
            return offset;
        }
        const a = n / 2 + 1;
        const b = n + 1 - a;
        const pivot = try beta(source, fixed.fromInt(a), fixed.fromInt(b));
        if (fixed.cmp(p, pivot) < 0) {
            n = a - 1;
            p = fixed.div(p, pivot);
        } else {
            offset += a;
            n = b - 1;
            p = fixed.div(fixed.sub(p, pivot), fixed.sub(one, pivot));
        }
    }
}
