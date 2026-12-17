//! Copyright 2026 Andrea Vaccaro
//! Licensed under the Apache License, Version 2.0
//! http://www.apache.org/licenses/LICENSE-2.0
//!
//! This file is part of "Rapto".
//! It contains integration tests that coordinate more than one client.

const std = @import("std");
const integration = @import("../integration_tests.zig");
const assert = std.debug.assert;

const Client = @import("../Client.zig");

const Value = Client.reply.Value;
const Vec = Client.Batch.Vec;

pub fn run(allocator: std.mem.Allocator, io: std.Io, address: std.Io.net.IpAddress) !void {
    const client_config: Client.Config = .{ .address = address };
    const client: Client = try .open(io, client_config);
    defer client.close(io);
    const peer: Client = try .open(io, client_config);
    defer peer.close(io);

    var client_batch = try client.batch(allocator, .{});
    defer client_batch.deinit();
    var peer_batch = try peer.batch(allocator, .{});
    defer peer_batch.deinit();

    const TestFn = *const fn (
        allocator: std.mem.Allocator,
        io: std.Io,
        client_batch: *Client.Batch,
        peer_batch: *Client.Batch,
    ) anyerror!void;
    const test_functions: []const TestFn = &.{
        testLockVisibility,
        testLockedWrites,
        testDelLockedKeys,
        testLockAfterRewrite,
        testCopyLockedSource,
        testLockAtomically,
        testLockContention,
        testMatchingLocks,
        testUnlockMatching,
        testDelMatchingLockedKeys,
        testRenameLockedKey,
        testIndependentBatches,
    };
    inline for (test_functions) |testFunc| {
        assert(peer_batch.queued == 0);
        try integration.run(
            io,
            &client_batch,
            testFunc.*,
            .{ allocator, io, &client_batch, &peer_batch },
        );
    }
}

fn testLockVisibility(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const counter: Vec = .from("counter");
    const increment: Client.value.Scalar = .{ .integer = 2 };

    try client_batch.set(counter, .{ .integer = 1 }, .{});
    _ = try client_batch.flushOneAs(io, .void);

    var lock = try client_batch.lock(allocator, io, &.{counter}, .{});
    defer if (lock.state == .locked) lock.unlock(io) catch {};

    try lock.batch.add(counter, increment);
    const updated = try lock.batch.flushOneAs(io, .integer);
    try std.testing.expect(updated == 3);

    try peer_batch.get(&.{counter}, .{});
    try peer_batch.keysMatching(&.{.from("count*")}, .{});
    try peer_batch.add(counter, increment);
    const replies = try peer_batch.flush(io);

    const values = try replies.peekAtAs(0, .list);
    const keys = try replies.peekAtAs(1, .list);
    const write_error = try replies.peekAtAs(2, .@"error");
    try integration.expectList(values, &.{.{ .integer = 3 }});
    try integration.expectList(keys, &.{.{ .string = "counter" }});
    try std.testing.expectEqual(.locked, write_error);

    try lock.unlock(io);

    try peer_batch.add(counter, increment);
    const unlocked_value = try peer_batch.flushOneAs(io, .integer);
    try std.testing.expect(unlocked_value == 5);
}

fn testLockedWrites(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const counter: Vec = .from("counter");
    const list: Vec = .from("list");
    const free: Vec = .from("free");

    try client_batch.set(counter, .{ .integer = 3 }, .{});
    try client_batch.set(free, .{ .integer = 3 }, .{});
    try client_batch.appendItem(list, .{ .integer = 4 });
    const setup = try client_batch.flush(io);
    try integration.expectReplies(setup, &.{ .void, .void, .{ .integer = 1 } });

    var lock = try client_batch.lock(allocator, io, &.{ counter, list }, .{});
    defer if (lock.state == .locked) lock.unlock(io) catch {};

    try peer_batch.set(counter, .{ .integer = 8 }, .{});
    try peer_batch.sub(counter, .{ .integer = 1 });

    const insert: Client.Batch.InsertConfig = .{ .index = 0, .get = false, .replace = false };
    try peer_batch.appendItem(list, .void);
    try peer_batch.insertItem(list, .void, insert);
    try peer_batch.delItems(list, .{});

    try peer_batch.appendString(counter, .{ .string = "extra" });
    try peer_batch.insertString(counter, .{ .string = "extra" }, insert);

    try peer_batch.rename(counter, .from("new"), .{});
    try peer_batch.rename(free, counter, .{ .if_not_exists = false });
    try peer_batch.copy(free, counter, .{});

    const writes = try peer_batch.flush(io);
    const locked: [10]Value = @splat(.{ .@"error" = .locked });
    try integration.expectReplies(writes, &locked);

    try peer_batch.getItems(list, .{});
    const items = try peer_batch.flushOneAs(io, .list);
    try integration.expectList(items, &.{.{ .integer = 4 }});

    try lock.unlock(io);
}

fn testDelLockedKeys(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const active: Vec = .from("session:active");
    const expired: Vec = .from("session:expired");
    const stale: Vec = .from("session:stale");

    for ([_]Vec{ active, expired, stale }) |key| try client_batch.set(key, .{ .integer = 3 }, .{});
    const setup = try client_batch.flush(io);
    try integration.expectReplies(setup, &.{ .void, .void, .void });

    var lock = try client_batch.lock(allocator, io, &.{active}, .{});
    defer if (lock.state == .locked) lock.unlock(io) catch {};

    try peer_batch.del(&.{ active, expired }, .{});
    try peer_batch.del(&.{ active, stale }, .{ .get = true });
    try peer_batch.exists(&.{active});
    const replies = try peer_batch.flush(io);

    const deleted = try replies.peekAtAs(0, .integer);
    const removed = try replies.peekAtAs(1, .list);
    const existence = try replies.peekAtAs(2, .list);
    try std.testing.expect(deleted == 1);
    try integration.expectList(removed, &.{ .{ .@"error" = .locked }, .{ .integer = 3 } });
    try integration.expectList(existence, &.{.{ .integer = 1 }});

    try lock.unlock(io);
}

fn testLockAfterRewrite(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const profile: Vec = .from("profile");
    const old_profile: Vec = .from("old-profile");

    try client_batch.set(profile, .{ .string = "short" }, .{});
    try client_batch.set(old_profile, .void, .{});
    const setup = try client_batch.flush(io);
    try integration.expectReplies(setup, &.{ .void, .void });

    var lock = try client_batch.lock(allocator, io, &.{ profile, old_profile }, .{});
    defer if (lock.state == .locked) lock.unlock(io) catch {};

    try lock.batch.set(profile, .{ .string = "a longer string" }, .{});
    try lock.batch.del(&.{old_profile}, .{});
    const writes = try lock.batch.flush(io);
    try integration.expectReplies(writes, &.{ .void, .{ .integer = 1 } });

    try peer_batch.set(profile, .{ .string = "new" }, .{});
    const write_error = try peer_batch.flushOneAs(io, .@"error");
    try std.testing.expectEqual(.locked, write_error);

    try lock.unlock(io);

    try peer_batch.set(profile, .{ .string = "new" }, .{});
    _ = try peer_batch.flushOneAs(io, .void);
}

fn testCopyLockedSource(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const source: Vec = .from("source");
    const dest: Vec = .from("dest");

    try client_batch.set(source, .{ .integer = 3 }, .{});
    _ = try client_batch.flushOneAs(io, .void);

    var lock = try client_batch.lock(allocator, io, &.{source}, .{});
    defer if (lock.state == .locked) lock.unlock(io) catch {};

    try peer_batch.copy(source, dest, .{});
    try peer_batch.get(&.{ source, dest }, .{});
    try peer_batch.set(source, .void, .{});
    const replies = try peer_batch.flush(io);

    const copied = try replies.peekAtAs(0, .integer);
    const values = try replies.peekAtAs(1, .list);
    const write_error = try replies.peekAtAs(2, .@"error");
    try std.testing.expect(copied == 1);
    try integration.expectList(values, &.{ .{ .integer = 3 }, .{ .integer = 3 } });
    try std.testing.expectEqual(.locked, write_error);

    try lock.unlock(io);
}

fn testLockAtomically(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const available: Vec = .from("available");
    const held: Vec = .from("held");

    try client_batch.set(available, .void, .{});
    try client_batch.set(held, .void, .{});
    const setup = try client_batch.flush(io);
    try integration.expectReplies(setup, &.{ .void, .void });

    var lock = try client_batch.lock(allocator, io, &.{held}, .{});
    defer if (lock.state == .locked) lock.unlock(io) catch {};

    var blocked = peer_batch.lock(allocator, io, &.{ available, held }, .{});
    try expectLockError(io, error.Locked, &blocked);

    var missing_key = peer_batch.lock(allocator, io, &.{ available, .from("absent") }, .{});
    try expectLockError(io, error.KeyNotFound, &missing_key);

    var available_lock = try peer_batch.lock(allocator, io, &.{available}, .{});
    try available_lock.unlock(io);
    try lock.unlock(io);
}

fn testLockContention(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const keys: []const Vec = &.{.from("key")};

    try client_batch.set(keys[0], .void, .{});
    _ = try client_batch.flushOneAs(io, .void);

    const config: Client.Lock.Config = .{};
    var client_attempt = try io.concurrent(
        Client.Batch.lock,
        .{ client_batch, allocator, io, keys, config },
    );
    var peer_result = peer_batch.lock(allocator, io, keys, config);
    var client_result = client_attempt.await(io);

    const winner, const loser, const retry_batch = if (client_result) |_|
        .{ &client_result, &peer_result, peer_batch }
    else |_|
        .{ &peer_result, &client_result, client_batch };

    const lock = if (winner.*) |*acquired| acquired else |err| return err;
    defer if (lock.state == .locked) lock.unlock(io) catch {};

    try expectLockError(io, error.Locked, loser);
    try lock.unlock(io);

    var retry = try retry_batch.lock(allocator, io, keys, config);
    try retry.unlock(io);
}

fn testMatchingLocks(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const first_job: Vec = .from("job:1");
    const second_job: Vec = .from("job:2");
    const other: Vec = .from("other");
    const patterns: []const Vec = &.{ .from("job:*"), .from("job:1") };

    for ([_]Vec{ first_job, second_job, other }) |key| try client_batch.set(key, .void, .{});
    const setup = try client_batch.flush(io);
    try integration.expectReplies(setup, &.{ .void, .void, .void });

    var empty = try client_batch.lockMatching(allocator, io, &.{.from("absent:*")}, .{});
    try empty.unlock(io);

    var peer_lock = try peer_batch.lock(allocator, io, &.{second_job}, .{});
    defer if (peer_lock.state == .locked) peer_lock.unlock(io) catch {};

    var blocked = client_batch.lockMatching(allocator, io, patterns, .{});
    try expectLockError(io, error.Locked, &blocked);

    var first_lock = try client_batch.lock(allocator, io, &.{first_job}, .{});
    try first_lock.unlock(io);
    try peer_lock.unlock(io);

    var matching = try client_batch.lockMatching(allocator, io, patterns, .{});
    defer if (matching.state == .locked) matching.unlock(io) catch {};

    try peer_batch.set(first_job, .void, .{});
    try peer_batch.set(second_job, .void, .{});
    try peer_batch.set(other, .void, .{});
    const writes = try peer_batch.flush(io);
    try integration.expectReplies(
        writes,
        &.{ .{ .@"error" = .locked }, .{ .@"error" = .locked }, .void },
    );

    try matching.unlock(io);
}

fn testUnlockMatching(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const original: Vec = .from("job:1");
    const later: Vec = .from("job:2");

    try client_batch.set(original, .void, .{});
    _ = try client_batch.flushOneAs(io, .void);

    var matching = try client_batch.lockMatching(allocator, io, &.{.from("job:*")}, .{});
    defer if (matching.state == .locked) matching.unlock(io) catch {};

    try peer_batch.set(later, .void, .{});
    _ = try peer_batch.flushOneAs(io, .void);

    var later_lock = try peer_batch.lock(allocator, io, &.{later}, .{});
    defer if (later_lock.state == .locked) later_lock.unlock(io) catch {};

    // Unlock applies the pattern to keys added after the original lock.
    try matching.unlock(io);

    for ([_]Vec{ original, later }) |key| try client_batch.set(key, .{ .integer = 6 }, .{});
    const writes = try client_batch.flush(io);
    try integration.expectReplies(writes, &.{ .void, .void });
    try later_lock.unlock(io);
}

fn testDelMatchingLockedKeys(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const keys = [_]Vec{ .from("protected:1"), .from("free") };
    const all: []const Vec = &.{.from("*")};

    for (keys) |key| try client_batch.set(key, .{ .integer = 1 }, .{});
    const setup = try client_batch.flush(io);
    try integration.expectReplies(setup, &.{ .void, .void });

    var lock = try client_batch.lockMatching(allocator, io, &.{.from("protected:*")}, .{});
    defer if (lock.state == .locked) lock.unlock(io) catch {};

    try peer_batch.delMatching(all, .{});
    const deleted = try peer_batch.flushOneAs(io, .integer);
    try std.testing.expect(deleted == 1);

    try peer_batch.exists(&keys);
    const existence = try peer_batch.flushOneAs(io, .list);
    try integration.expectList(existence, &.{ .{ .integer = 1 }, .{ .integer = 0 } });

    try lock.batch.delMatching(all, .{});
    try lock.batch.count(.{});
    const removed = try lock.batch.flush(io);
    try integration.expectReplies(removed, &.{ .{ .integer = 1 }, .{ .integer = 0 } });

    try lock.unlock(io);
}

fn testRenameLockedKey(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    const source: Vec = .from("source");
    const dest: Vec = .from("dest");

    try client_batch.set(source, .{ .integer = 3 }, .{});
    _ = try client_batch.flushOneAs(io, .void);

    var lock = try client_batch.lock(allocator, io, &.{source}, .{});
    defer if (lock.state == .locked) lock.unlock(io) catch {};

    try lock.batch.rename(source, dest, .{});
    const renamed = try lock.batch.flushOneAs(io, .integer);
    try std.testing.expect(renamed == 1);

    try lock.unlock(io);

    // Releasing the old literal name leaves the renamed record locked.
    try peer_batch.set(dest, .void, .{});
    try peer_batch.get(&.{ source, dest }, .{});
    const replies = try peer_batch.flush(io);

    const write_error = try replies.peekAtAs(0, .@"error");
    const values = try replies.peekAtAs(1, .list);
    try std.testing.expectEqual(.locked, write_error);
    try integration.expectList(values, &.{ .{ .@"error" = .key_not_found }, .{ .integer = 3 } });
}

fn testIndependentBatches(
    allocator: std.mem.Allocator,
    io: std.Io,
    client_batch: *Client.Batch,
    peer_batch: *Client.Batch,
) !void {
    _ = allocator;

    const counter: Vec = .from("counter");
    const message: Vec = .from("message");

    try client_batch.set(counter, .{ .integer = 10 }, .{});
    try peer_batch.get(&.{counter}, .{});
    try peer_batch.set(message, .{ .string = "peer" }, .{});

    _ = try client_batch.flushOneAs(io, .void);
    const replies = try peer_batch.flush(io);

    const values = try replies.peekAtAs(0, .list);
    try integration.expectList(values, &.{.{ .integer = 10 }});
    _ = try replies.peekAtAs(1, .void);

    try client_batch.get(&.{message}, .{});
    const strings = try client_batch.flushOneAs(io, .list);
    try integration.expectList(strings, &.{.{ .string = "peer" }});
}

fn expectLockError(io: std.Io, expected: anyerror, result: *Client.Lock.Error!Client.Lock) !void {
    if (result.*) |*acquired| {
        try acquired.unlock(io);
        return error.TestExpectedError;
    } else |actual| {
        try std.testing.expectEqual(expected, actual);
    }
}
