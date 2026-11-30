// SPDX-License-Identifier: MPL-2.0
//! The discovery projection of a Groove manifest. The publishing schema also
//! validates service and capability metadata that native lookup does not use.
const std = @import("std");

pub const Mode = enum { active, passive };
pub const max_name = 64;
const max_caps = 32;

mode: Mode = .active,
names: [max_caps][max_name]u8 = @splat(@splat(0)),
count: usize = 0,

const Discovery = @This();

pub fn parse(allocator: std.mem.Allocator, body: []const u8) !Discovery {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidManifest;

    var discovery: Discovery = .{};
    if (parsed.value.object.get("mode")) |mode| {
        if (mode != .string) return error.InvalidMode;
        discovery.mode = std.meta.stringToEnum(Mode, mode.string) orelse return error.InvalidMode;
    }
    const caps = parsed.value.object.get("capabilities") orelse return error.InvalidManifest;
    switch (caps) {
        .object => |map| for (map.values()) |record| {
            if (record == .object) discovery.add(record.object.get("type"));
        },
        // Pre-v1 providers used an array with a "type" or "name" member.
        .array => |list| for (list.items) |record| {
            if (record == .object) discovery.add(record.object.get("type") orelse record.object.get("name"));
        },
        else => return error.InvalidManifest,
    }
    return discovery;
}

fn add(self: *Discovery, value: ?std.json.Value) void {
    const field = value orelse return;
    if (field != .string) return;
    const name = field.string;
    if (self.count == max_caps or name.len == 0 or name.len >= max_name or
        std.mem.indexOfScalar(u8, name, 0) != null) return;
    @memcpy(self.names[self.count][0..name.len], name);
    self.count += 1;
}

pub fn has(self: *const Discovery, name: []const u8) bool {
    for (self.names[0..self.count]) |*cap| {
        if (std.mem.eql(u8, std.mem.sliceTo(cap, 0), name)) return true;
    }
    return false;
}

test "discovery mode applies only at the root and defaults to active" {
    const implicit = try parse(std.testing.allocator,
        \\{"capabilities":{"display":{"mode":"passive","type":"panel-ui"}}}
    );
    try std.testing.expectEqual(Mode.active, implicit.mode);
    try std.testing.expect(implicit.has("panel-ui"));

    const passive = try parse(std.testing.allocator,
        \\{"capabilities":{},"mode":"passive"}
    );
    try std.testing.expectEqual(Mode.passive, passive.mode);
}

test "discovery rejects invalid mode values" {
    inline for (.{ "\"soft\"", "\"hard\"", "\"Active\"", "null", "0", "true", "[]", "{}" }) |value| {
        try std.testing.expectError(error.InvalidMode, parse(std.testing.allocator, "{\"capabilities\":{},\"mode\":" ++ value ++ "}"));
    }
}

test "legacy capability arrays remain discoverable" {
    const result = try parse(std.testing.allocator,
        \\{"mode":"active","capabilities":[{"name":"older"},{"name":"alias","type":"voice"}]}
    );
    try std.testing.expectEqual(Mode.active, result.mode);
    try std.testing.expect(result.has("older"));
    try std.testing.expect(result.has("voice"));
    try std.testing.expect(!result.has("alias"));
}
