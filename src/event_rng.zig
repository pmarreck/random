//! Experimental semantic event address framing, independent of the
//! sequential seed KDF. Only existing empty-message XOF states escape.
const std = @import("std");
const Blake3 = std.crypto.hash.Blake3;

pub const master_context = "random event-addressed master v1";

pub fn derive(
    seed: *const [32]u8,
    namespace: []const u8,
    event_id: *const [16]u8,
    key: *[32]u8,
) error{InvalidArgument}!void {
    if (namespace.len == 0 or namespace.len > 255) return error.InvalidArgument;
    var master: [32]u8 = undefined;
    defer std.crypto.secureZero(u8, &master);
    {
        var kdf = Blake3.initKdf(master_context, .{});
        defer std.crypto.secureZero(u8, std.mem.asBytes(&kdf));
        kdf.update(seed);
        kdf.final(&master);
    }
    var addressed = Blake3.init(.{ .key = master });
    defer std.crypto.secureZero(u8, std.mem.asBytes(&addressed));
    addressed.update(&.{@intCast(namespace.len)});
    addressed.update(namespace);
    addressed.update(event_id);
    addressed.final(key);
}
