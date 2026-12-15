//! Copyright 2026 Andrea Vaccaro
//! Licensed under the Apache License, Version 2.0
//! http://www.apache.org/licenses/LICENSE-2.0
//!
//! This file is part of "Rapto".
//! It contains the implementation of integration test
//! about behavior of commands.

const std = @import("std");
const integration = @import("../integration_tests.zig");

const Client = @import("../Client.zig");

const value = Client.value;
const Value = Client.reply.Value;
const Vec = Client.Batch.Vec;

pub fn run(allocator: std.mem.Allocator, io: std.Io, address: std.Io.net.IpAddress) !void {
    const client_config: Client.Config = .{ .address = address };
    var client: Client = try .open(io, client_config);
    defer client.close(io);

    var batch = try client.batch(allocator, .{});
    defer batch.deinit();

    const TestFn = *const fn (io: std.Io, batch: *Client.Batch) anyerror!void;
    const test_functions: []const TestFn = &.{
        testKeyWriteValidation,
        testDelMissingKey,
        testAddSubOverflow,
        testAddSubMixedTypes,
        testAddSubNonNumeric,
        testAddSubMissingKey,
        testDelCounts,
        testCollectionTypes,
        testCollectionLookup,
        testInvertedListRange,
        testStringReplacementBounds,
        testInsertEmptyListErrors,
    };
    inline for (test_functions) |testFunc| {
        try integration.run(io, &batch, testFunc.*, .{ io, &batch });
    }
}

fn testKeyWriteValidation(io: std.Io, batch: *Client.Batch) !void {
    const long_key: [256]u8 = @splat('a');
    const valid: Vec = .from(long_key[0..255]);
    const too_long: Vec = .from(&long_key);
    const temp: Vec = .from("temp");
    const long_error: Value = .{ .@"error" = .key_too_long };
    const invalid: Value = .{ .@"error" = .invalid_key };

    try batch.set(valid, .{ .integer = 8 }, .{});
    try batch.set(too_long, .void, .{});
    try batch.set(.from(""), .void, .{});
    try batch.set(.from("a*b"), .void, .{});

    try batch.rename(valid, temp, .{});
    try batch.rename(temp, too_long, .{});
    try batch.rename(temp, .from("a*b"), .{});
    try batch.rename(temp, valid, .{});
    try batch.count(.{});

    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{
        .void,
        long_error,
        invalid,
        invalid,
        .{ .integer = 1 },
        long_error,
        invalid,
        .{ .integer = 1 },
        .{ .integer = 1 },
    });

    try batch.get(&.{valid}, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{.{ .integer = 8 }});
}

fn testDelMissingKey(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("key");
    const content: value.Scalar = .{ .string = "dummy content" };

    try batch.set(key, content, .{});
    try batch.del(&.{key}, .{ .get = true });
    try batch.del(&.{key}, .{ .get = true });
    const replies = try batch.flush(io);

    _ = try replies.peekAtAs(0, .void);

    try integration.expectList(try replies.peekAtAs(1, .list), &.{.{ .string = content.string }});
    try integration.expectList(try replies.peekAtAs(2, .list), &.{.{ .@"error" = .key_not_found }});
}

fn testAddSubOverflow(io: std.Io, batch: *Client.Batch) !void {
    const upper: Vec = .from("max");
    const lower: Vec = .from("min");
    const balance: Vec = .from("balance");
    const max = std.math.maxInt(i64);
    const min = std.math.minInt(i64);
    const huge = std.math.floatMax(f64);
    const overflow: Value = .{ .@"error" = .math_overflow };

    try batch.set(upper, .{ .integer = max - 1 }, .{});
    try batch.set(lower, .{ .integer = min + 1 }, .{});
    try batch.set(balance, .{ .decimal = huge }, .{});
    try batch.add(upper, .{ .integer = 1 });
    try batch.sub(lower, .{ .integer = 1 });
    try batch.add(upper, .{ .integer = 1 });
    try batch.sub(lower, .{ .integer = 1 });
    try batch.add(balance, .{ .decimal = huge });
    try batch.sub(balance, .{ .decimal = -huge });
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{
        .void,
        .void,
        .void,
        .{ .integer = max },
        .{ .integer = min },
        overflow,
        overflow,
        overflow,
        overflow,
    });

    try batch.get(&.{ upper, lower, balance }, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{
        .{ .integer = max }, .{ .integer = min }, .{ .decimal = huge },
    });
}

fn testAddSubMixedTypes(io: std.Io, batch: *Client.Batch) !void {
    const integer: Vec = .from("integer");
    const decimal: Vec = .from("decimal");
    const list: Vec = .from("list");
    const mismatch: Value = .{ .@"error" = .mismatch_type };

    try batch.set(integer, .{ .integer = 3 }, .{});
    try batch.set(decimal, .{ .decimal = 1.25 }, .{});
    try batch.appendItem(list, .{ .integer = 7 });
    try batch.add(integer, .{ .decimal = 1.25 });
    try batch.sub(decimal, .{ .integer = 3 });
    try batch.add(list, .{ .integer = 7 });
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{
        .void,    .void,    .{ .integer = 1 },
        mismatch, mismatch, mismatch,
    });

    try batch.get(&.{ integer, decimal }, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{ .{ .integer = 3 }, .{ .decimal = 1.25 } });

    try batch.getItems(list, .{});
    const items = try batch.flushOneAs(io, .list);
    try integration.expectList(items, &.{.{ .integer = 7 }});
}

fn testAddSubNonNumeric(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("key");
    const text: value.Scalar = .{ .string = "text" };
    const mismatch: Value = .{ .@"error" = .mismatch_type };

    try batch.set(key, text, .{});
    try batch.add(key, text);
    try batch.sub(key, text);
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{ .void, mismatch, mismatch });

    try batch.get(&.{key}, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{.{ .string = text.string }});
}

fn testAddSubMissingKey(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("missing");
    const operand: value.Scalar = .{ .integer = 1 };

    try batch.add(key, operand);
    try batch.sub(key, operand);
    try batch.exists(&.{key});
    const replies = try batch.flush(io);
    try integration.expectValue(.@"error", try replies.peekAt(0), .key_not_found);
    try integration.expectValue(.@"error", try replies.peekAt(1), .key_not_found);
    try integration.expectList(try replies.peekAtAs(2, .list), &.{.{ .integer = 0 }});
}

fn testCollectionTypes(io: std.Io, batch: *Client.Batch) !void {
    const list: Vec = .from("list");
    const text: Vec = .from("text");
    const insert: Client.Batch.InsertConfig = .{ .index = 0, .get = false, .replace = false };
    const mismatch: Value = .{ .@"error" = .mismatch_type };

    try batch.set(text, .{ .string = "abcd" }, .{});
    try batch.appendItem(list, .{ .integer = 3 });
    try batch.appendItem(text, .{ .integer = 3 });
    try batch.appendString(list, .{ .string = "abcd" });
    try batch.insertItem(text, .{ .integer = 3 }, insert);
    try batch.insertString(text, .{ .integer = 3 }, insert);
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{
        .void,    .{ .integer = 1 },
        mismatch, mismatch,
        mismatch, mismatch,
    });

    try batch.get(&.{text}, .{});
    const strings = try batch.flushOneAs(io, .list);
    try integration.expectList(strings, &.{.{ .string = "abcd" }});

    try batch.getItems(list, .{});
    const items = try batch.flushOneAs(io, .list);
    try integration.expectList(items, &.{.{ .integer = 3 }});
}

fn testCollectionLookup(io: std.Io, batch: *Client.Batch) !void {
    const text: Vec = .from("text");
    const absent: Vec = .from("absent");
    const insert: Client.Batch.InsertConfig = .{ .index = 0, .get = false, .replace = false };

    try batch.set(text, .{ .string = "abcd" }, .{});
    try batch.insertItem(absent, .{ .integer = 3 }, insert);
    try batch.insertString(absent, .{ .string = "text" }, insert);
    try batch.getItems(absent, .{});
    try batch.getItems(text, .{});
    try batch.countItems(text);
    try batch.typeOfItems(text, .{});
    try batch.delItems(absent, .{});
    const replies = try batch.flush(io);

    const not_found: Value = .{ .@"error" = .key_not_found };
    const mismatch: Value = .{ .@"error" = .mismatch_type };
    try integration.expectReplies(replies, &.{
        .void,    not_found, not_found, not_found,
        mismatch, mismatch,  mismatch,  not_found,
    });
}

fn testInvertedListRange(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("list");
    const range: Client.Batch.Range = .{ .from_index = 1, .to_index = 0 };
    const overflow: Value = .{ .@"error" = .range_overflow };

    try batch.appendItem(key, .{ .integer = 1 });
    try batch.appendItem(key, .{ .integer = 2 });
    try batch.getItems(key, .{ .range = range });
    try batch.typeOfItems(key, .{ .range = range });
    try batch.delItems(key, .{ .range = range });
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{
        .{ .integer = 1 }, .{ .integer = 2 }, overflow, overflow, overflow,
    });

    try batch.getItems(key, .{});
    const items = try batch.flushOneAs(io, .list);
    try integration.expectList(items, &.{ .{ .integer = 1 }, .{ .integer = 2 } });
}

fn testStringReplacementBounds(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("text");
    const content: value.Scalar = .{ .string = "abcd" };

    try batch.set(key, content, .{});
    try batch.insertString(
        key,
        .{ .string = "extra" },
        .{ .index = 2, .get = false, .replace = true },
    );
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{ .void, .{ .@"error" = .range_overflow } });

    try batch.get(&.{key}, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{.{ .string = content.string }});
}

fn testInsertEmptyListErrors(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("list");
    const item: value.Scalar = .{ .integer = 3 };
    const overflow: Value = .{ .@"error" = .range_overflow };

    try batch.appendItem(key, item);
    try batch.delItems(key, .{});
    try batch.insertItem(key, item, .{ .index = 0, .get = true, .replace = false });
    try batch.insertItem(key, item, .{ .index = 0, .get = false, .replace = true });
    const writes = try batch.flush(io);
    try integration.expectReplies(
        writes,
        &.{ .{ .integer = 1 }, .{ .integer = 1 }, overflow, overflow },
    );

    try batch.getItems(key, .{});
    const items = try batch.flushOneAs(io, .list);
    try integration.expectList(items, &.{});
}

fn testDelCounts(io: std.Io, batch: *Client.Batch) !void {
    const first: Vec = .from("session:1");
    const second: Vec = .from("session:2");

    for ([_]Vec{ first, second }) |key| try batch.set(key, .void, .{});
    try batch.del(&.{}, .{});
    try batch.del(&.{.from("session:*")}, .{});
    try batch.del(&.{ first, .from("absent"), second, first }, .{});
    try batch.count(.{});
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{
        .void, .void, .{ .integer = 0 }, .{ .integer = 0 }, .{ .integer = 2 }, .{ .integer = 0 },
    });

    try batch.del(&.{}, .{ .get = true });
    const deleted = try batch.flushOneAs(io, .list);
    try integration.expectList(deleted, &.{});
}
