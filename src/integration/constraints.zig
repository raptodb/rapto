//! Copyright 2026 Andrea Vaccaro
//! Licensed under the Apache License, Version 2.0
//! http://www.apache.org/licenses/LICENSE-2.0
//!
//! This file is part of "Rapto".
//! It contains the implementation of integration test
//! about behavior of commands.

const std = @import("std");
const assert = std.debug.assert;

const Client = @import("../Client.zig");

const value = Client.value;
const Vec = Client.Batch.Vec;

pub fn run(allocator: std.mem.Allocator, io: std.Io, address: std.Io.net.IpAddress) !void {
    const client_config: Client.Config = .{ .address = address };
    var client: Client = try .open(io, client_config);
    defer client.close(io);

    var batch = try client.batch(allocator, .{});
    defer batch.deinit();

    const TestFn = *const fn (io: std.Io, batch: *Client.Batch) anyerror!void;
    const test_functions: []const TestFn = &.{
        testKeyBoundaries,
    };
    for (test_functions) |testFunc| {
        assert(batch.queued == 0);
        try testFunc(io, &batch);

        // Cleanup dataset after test.
        try batch.purge();
        _ = try batch.flushOneAs(io, .void);
    }
}

fn testKeyBoundaries(io: std.Io, batch: *Client.Batch) !void {
    const too_short_key: Vec = .from("");
    const ok_key: Vec = .from(&@as([255]u8, @splat('a')));
    const too_long_key: Vec = .from(&@as([256]u8, @splat('a')));

    const dummy_content: value.Scalar = .{ .string = "dummy content" };

    try batch.set(too_short_key, dummy_content, .{});
    try batch.set(ok_key, dummy_content, .{});
    try batch.set(too_long_key, dummy_content, .{});

    var replies = try batch.flush(io);

    try std.testing.expect((try replies.takeAs(.@"error")) == .invalid_key);
    _ = (try replies.takeAs(.void)).?;
    try std.testing.expect((try replies.takeAs(.@"error")) == .key_too_long);
}

fn expectValue(
    comptime actual_value_type: Client.value.Type,
    actual_value: Client.reply.Value,
    expected_field: anytype,
) !void {
    const actual_type = actual_value.type() orelse return error.TestExpectedEqual;
    try std.testing.expect(actual_type == actual_value_type);
    const actual_value_field = @field(actual_value, @tagName(actual_value_type));
    try std.testing.expectEqualDeep(
        actual_value_field,
        @as(@TypeOf(actual_value_field), expected_field),
    );
}
