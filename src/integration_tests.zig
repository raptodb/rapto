//! Copyright 2026 Andrea Vaccaro
//! Licensed under the Apache License, Version 2.0
//! http://www.apache.org/licenses/LICENSE-2.0
//!
//! This file is part of "Rapto".
//! It contains the implementation of integration test entry point.

const std = @import("std");
const cli = @import("cli.zig");
const assert = std.debug.assert;
const integration = .{
    .behavior = @import("integration/behavior.zig"),
    .constrains = @import("integration/constraints.zig"),
    .concurrency = @import("integration/concurrency.zig"),
};

const Server = @import("Server.zig");
const Client = @import("Client.zig");

test "integration" {
    const allocator, const io = .{ std.testing.allocator, std.testing.io };

    const server_config: cli.Command.Server = .default;
    var context: Server.Context = try .init(allocator, io, &server_config);
    defer context.deinit(allocator, io);
    const server = context.server();

    var future = try io.concurrent(Server.run, .{ server, allocator, io });
    defer {
        shutdownServer(allocator, io, server_config.address) catch |err|
            std.debug.print("server shutdown failed: {t}\n", .{err});
        future.await(io) catch |err|
            std.debug.print("server returned error: {t}\n", .{err});
    }

    errdefer if (@errorReturnTrace()) |trace| {
        // The test runner hides part of the error trace,
        // so we print full stack trace before cleanup.
        std.debug.dumpErrorReturnTrace(trace);
    };

    // All integration tests.
    try integration.behavior.run(allocator, io, server_config.address);
    try integration.constrains.run(allocator, io, server_config.address);
    try integration.concurrency.run(allocator, io, server_config.address);
}

fn shutdownServer(
    allocator: std.mem.Allocator,
    io: std.Io,
    server_address: std.Io.net.IpAddress,
) !void {
    const client_config: Client.Config = .{ .address = server_address };
    var client: Client = try .open(io, client_config);
    defer client.close(io);

    const batch_config: Client.Batch.Config = .{
        // Each buffer gets 8 bytes. The DOWN request frame uses 6.
        .pipeline_preserved_size = 16,
    };
    var batch = try client.batch(allocator, batch_config);
    defer batch.deinit();

    // Procedure to shutdown server.
    try batch.down();
    _ = try batch.flushOneAs(io, .void);
}

pub fn run(
    io: std.Io,
    batch: *Client.Batch,
    function: anytype,
    // Asserts that `function` is a fn type.
    args: std.meta.ArgsTuple(@TypeOf(function)),
) !void {
    assert(batch.queued == 0);
    try @call(.auto, function, args);
    assert(batch.queued == 0);

    // Cleanup dataset after test.
    try batch.purge();
    _ = try batch.flushOneAs(io, .void);
}

pub fn expectList(list: Client.reply.List, expected: []const Client.reply.Value) !void {
    try std.testing.expect(list.count() == expected.len);
    var items = list;
    for (expected) |value| {
        try std.testing.expectEqualDeep(value, (try items.take()).?);
    }
    try std.testing.expect((try items.take()) == null);
}

pub fn expectReplies(replies: Client.reply.Iterator, expected: []const Client.reply.Value) !void {
    try std.testing.expect(replies.len == expected.len);
    var items = replies;
    for (expected) |value| {
        try std.testing.expectEqualDeep(value, (try items.take()).?);
    }
    try std.testing.expect((try items.take()) == null);
}

pub fn expectValue(
    comptime field_type: Client.value.Type,
    actual: Client.reply.Value,
    expected: Client.reply.Value.FieldType(field_type),
) !void {
    try std.testing.expectEqual(field_type, actual.type());
    try std.testing.expectEqualDeep(expected, @field(actual, @tagName(field_type)));
}
