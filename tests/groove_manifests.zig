// SPDX-License-Identifier: MPL-2.0
const std = @import("std");
const Discovery = @import("discovery");

test "generated passive CLI manifest advertises its custom capability" {
    const manifest = try Discovery.parse(std.testing.allocator, @embedFile("passive_manifest"));
    try std.testing.expectEqual(Discovery.Mode.passive, manifest.mode);
    try std.testing.expectEqual(@as(usize, 1), manifest.count);
    try std.testing.expect(manifest.has("custom"));
}

test "published Gossamer manifest discovers the panel runtime" {
    const manifest = try Discovery.parse(std.testing.allocator, @embedFile("gossamer_manifest"));
    try std.testing.expectEqual(Discovery.Mode.active, manifest.mode);
    try std.testing.expect(manifest.has("panel-ui"));
}

test "published Burble manifest discovers all seven advertised capability types" {
    const manifest = try Discovery.parse(std.testing.allocator, @embedFile("burble_manifest"));
    try std.testing.expectEqual(Discovery.Mode.active, manifest.mode);
    for ([_][]const u8{ "presence", "recording", "spatial-audio", "stt", "text", "tts", "voice" }) |cap| {
        try std.testing.expect(manifest.has(cap));
    }
    try std.testing.expect(!manifest.has("spatial_audio"));
}
