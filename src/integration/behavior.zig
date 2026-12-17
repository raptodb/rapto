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
        testPing,
        testDelLiteral,
        testDelMatchingSubset,
        testAddSubInteger,
        testAddSubDecimal,
        testSetGet,
        testSetIfNotExists,
        testGet,
        testLiteralTypes,
        testExists,
        testDelGet,
        testCopy,
        testCopyLists,
        testRename,
        testRenameSameOrMissingKey,
        testPurge,
        testAppendItem,
        testAppendString,
        testGetItems,
        testInsertString,
        testInsertStringDefaultIndex,
        testReplaceString,
        testInsertItem,
        testReplaceItem,
        testInsertItemDefaultIndex,
        testDelItems,
        testMatchingOverlap,
        testDelMatching,
        testKeysCursor,
        testCountCursor,
    };
    inline for (test_functions) |testFunc| {
        try integration.run(io, &batch, testFunc.*, .{ io, &batch });
    }
}

fn testPing(io: std.Io, batch: *Client.Batch) !void {
    try batch.ping();
    const pong = try batch.flushOneAs(io, .integer);
    try std.testing.expect(pong == 1);
}

fn testDelLiteral(io: std.Io, batch: *Client.Batch) !void {
    const keys = [_]Vec{ .from("key1"), .from("key2"), .from("key3") };
    const content: value.Scalar = .{ .string = "dummy content" };

    for (keys) |key| try batch.set(key, content, .{});
    try batch.del(&.{ keys[0], keys[2] }, .{});
    const deleted = try batch.flush(io);
    try integration.expectReplies(
        deleted,
        &.{ .void, .void, .void, .{ .integer = 2 } },
    );

    try batch.get(&keys, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(
        values,
        &.{
            .{ .@"error" = .key_not_found },
            .{ .string = content.string },
            .{ .@"error" = .key_not_found },
        },
    );
}

fn testDelMatchingSubset(io: std.Io, batch: *Client.Batch) !void {
    const cases = [_]struct {
        patterns: []const Vec,
        keys: [3]Vec,
    }{
        .{
            .patterns = &.{ .from("star:HD*"), .from("*:Sirius") },
            .keys = .{ .from("star:HD1"), .from("binary:Sirius"), .from("star:Vega") },
        },
        .{
            .patterns = &.{.from("log:2026-01-0[1-3]")},
            .keys = .{ .from("log:2026-01-01"), .from("log:2026-01-03"), .from("log:2026-01-04") },
        },
    };

    for (cases) |case| {
        for (case.keys) |key| try batch.set(key, .{ .integer = 1 }, .{});
        try batch.delMatching(case.patterns, .{});
        const replies = try batch.flush(io);
        try integration.expectReplies(replies, &.{ .void, .void, .void, .{ .integer = 2 } });

        try batch.get(&case.keys, .{});
        const values = try batch.flushOneAs(io, .list);
        try integration.expectList(values, &.{
            .{ .@"error" = .key_not_found },
            .{ .@"error" = .key_not_found },
            .{ .integer = 1 },
        });
    }
}

fn testAddSubInteger(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("counter");

    try batch.set(key, .{ .integer = 10 }, .{});
    try batch.add(key, .{ .integer = -4 });
    try batch.sub(key, .{ .integer = -3 });
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{ .void, .{ .integer = 6 }, .{ .integer = 9 } });

    try batch.get(&.{key}, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{.{ .integer = 9 }});
}

fn testAddSubDecimal(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("balance");

    try batch.set(key, .{ .decimal = 1.25 }, .{});
    try batch.add(key, .{ .decimal = 0.5 });
    try batch.sub(key, .{ .decimal = 0.25 });
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{ .void, .{ .decimal = 1.75 }, .{ .decimal = 1.5 } });

    try batch.get(&.{key}, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{.{ .decimal = 1.5 }});
}

fn testSetGet(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("key");
    const list: Vec = .from("list");

    try batch.set(key, .{ .integer = 5 }, .{ .get = true });
    try batch.set(key, .{ .string = "new" }, .{ .get = true });
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{ .void, .{ .integer = 5 } });

    try batch.appendItem(list, .{ .integer = 1 });
    try batch.set(list, .{ .decimal = 2.5 }, .{ .get = true });
    const replies = try batch.flush(io);
    const appended = try replies.peekAtAs(0, .integer);
    const previous = try replies.peekAtAs(1, .list);
    try std.testing.expect(appended == 1);
    try integration.expectList(previous, &.{.{ .integer = 1 }});

    try batch.get(&.{ key, list }, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{ .{ .string = "new" }, .{ .decimal = 2.5 } });
}

fn testSetIfNotExists(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("key");
    const config: Client.Batch.CreateConfig = .{ .get = true, .if_not_exists = true };

    try batch.set(key, .{ .integer = 11 }, config);
    try batch.set(key, .{ .integer = 22 }, config);
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{ .void, .{ .@"error" = .key_already_exists } });

    try batch.get(&.{key}, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{.{ .integer = 11 }});
}

fn testGet(io: std.Io, batch: *Client.Batch) !void {
    const list: Vec = .from("job:1");
    const text: Vec = .from("text");

    try batch.appendItem(list, .{ .integer = 1 });
    try batch.appendItem(list, .{ .integer = 2 });
    try batch.set(text, .{ .string = "complete" }, .{});
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{ .{ .integer = 1 }, .{ .integer = 2 }, .void });

    try batch.get(&.{}, .{});
    const empty = try batch.flushOneAs(io, .list);
    try integration.expectList(empty, &.{});

    const keys = [_]Vec{ list, text, .from("job:*"), list };
    const items = [_]Value{ .{ .integer = 1 }, .{ .integer = 2 } };
    const configs = [_]Client.Batch.GetConfig{
        .{},
        .{ .limit = .init(1) },
        .{ .limit = .init(0) },
    };
    for (configs, [_]usize{ 2, 1, 0 }) |config, len| {
        try batch.get(&keys, config);
        const values = try batch.flushOneAs(io, .list);
        try std.testing.expect(values.count() == keys.len);

        const first = try values.peekAtAs(0, .list);
        const string = try values.peekAtAs(1, .string);
        const absent = try values.peekAtAs(2, .@"error");
        const repeated = try values.peekAtAs(3, .list);

        try integration.expectList(first, items[0..len]);
        try std.testing.expectEqualStrings("complete", string);
        try std.testing.expectEqual(.key_not_found, absent);
        try integration.expectList(repeated, items[0..len]);
    }
}

fn testLiteralTypes(io: std.Io, batch: *Client.Batch) !void {
    const scalar_keys = [_]Vec{
        .from("job:1"),
        .from("integer"),
        .from("decimal"),
        .from("string"),
        .from("point"),
    };
    const scalars = [_]value.Scalar{
        .void,
        .{ .integer = 3 },
        .{ .decimal = 2.5 },
        .{ .string = "" },
        .{ .point = .{ .x = 1, .y = -4, .z = 0.5 } },
    };
    const list_key: Vec = .from("list");

    for (scalar_keys, scalars) |key, scalar| try batch.set(key, scalar, .{});
    try batch.appendItem(list_key, .void);
    const writes = try batch.flush(io);
    try integration.expectReplies(
        writes,
        &.{ .void, .void, .void, .void, .void, .{ .integer = 1 } },
    );

    const keys = scalar_keys ++ [_]Vec{ list_key, .from("job:*") };
    try batch.typeOf(&keys);
    const types = try batch.flushOneAs(io, .list);
    try integration.expectList(types, &.{
        .{ .string = "void" },
        .{ .string = "integer" },
        .{ .string = "decimal" },
        .{ .string = "string" },
        .{ .string = "point" },
        .{ .string = "list" },
        .{ .@"error" = .key_not_found },
    });

    try batch.typeOf(&.{});
    const empty = try batch.flushOneAs(io, .list);
    try integration.expectList(empty, &.{});
}

fn testExists(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("job:1");

    try batch.set(key, .void, .{});
    _ = try batch.flushOneAs(io, .void);

    try batch.exists(&.{ key, .from("absent") });
    const existence = try batch.flushOneAs(io, .list);
    try integration.expectList(existence, &.{ .{ .integer = 1 }, .{ .integer = 0 } });

    try batch.exists(&.{});
    const empty = try batch.flushOneAs(io, .list);
    try integration.expectList(empty, &.{});
}

fn testDelGet(io: std.Io, batch: *Client.Batch) !void {
    const scalar: Vec = .from("scalar");
    const list: Vec = .from("list");

    try batch.set(scalar, .{ .integer = 17 }, .{});
    try batch.appendItem(list, .{ .string = "item" });
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{ .void, .{ .integer = 1 } });

    try batch.del(&.{ scalar, list }, .{ .get = true });
    const deleted = try batch.flushOneAs(io, .list);
    try std.testing.expect(deleted.count() == 2);
    const number = try deleted.peekAtAs(0, .integer);
    const items = try deleted.peekAtAs(1, .list);
    try std.testing.expect(number == 17);
    try integration.expectList(items, &.{.{ .string = "item" }});

    try batch.exists(&.{ scalar, list });
    const existence = try batch.flushOneAs(io, .list);
    try integration.expectList(existence, &.{ .{ .integer = 0 }, .{ .integer = 0 } });
}

fn testCopy(io: std.Io, batch: *Client.Batch) !void {
    const source: Vec = .from("stock");
    const backup: Vec = .from("backup");
    const quantity: Value = .{ .integer = 7 };
    const reserved = "reserved";

    try batch.set(source, .{ .integer = quantity.integer }, .{});
    try batch.copy(source, backup, .{ .get = true });
    const created = try batch.flush(io);
    try integration.expectReplies(created, &.{ .void, .void });

    try batch.get(&.{backup}, .{});
    const initial = try batch.flushOneAs(io, .list);
    try integration.expectList(initial, &.{quantity});

    try batch.set(backup, .{ .string = reserved }, .{});
    try batch.copy(source, backup, .{ .if_not_exists = true });
    try batch.copy(source, backup, .{ .get = true, .if_not_exists = true });

    try batch.copy(.from("absent"), backup, .{ .get = true });
    try batch.copy(source, backup, .{ .get = true });
    try batch.copy(backup, backup, .{ .get = true });
    const replaced = try batch.flush(io);
    try integration.expectReplies(replaced, &.{
        .void,
        .{ .integer = 0 },
        .void,
        .{ .@"error" = .key_not_found },
        .{ .string = reserved },
        quantity,
    });

    try batch.get(&.{ source, backup }, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{ quantity, quantity });
}

fn testCopyLists(io: std.Io, batch: *Client.Batch) !void {
    const source: Vec = .from("source");
    const dest: Vec = .from("dest");

    try batch.appendItem(source, .{ .string = "item" });
    try batch.copy(source, dest, .{});
    try batch.appendItem(dest, .{ .integer = 2 });
    const writes = try batch.flush(io);
    try integration.expectReplies(
        writes,
        &.{ .{ .integer = 1 }, .{ .integer = 1 }, .{ .integer = 2 } },
    );

    try batch.getItems(source, .{});
    try batch.del(&.{source}, .{});
    try batch.getItems(dest, .{});
    const replies = try batch.flush(io);
    const original = try replies.peekAtAs(0, .list);
    const deleted = try replies.peekAtAs(1, .integer);
    const copied = try replies.peekAtAs(2, .list);
    try integration.expectList(original, &.{.{ .string = "item" }});
    try std.testing.expect(deleted == 1);
    try integration.expectList(copied, &.{ .{ .string = "item" }, .{ .integer = 2 } });
}

fn testRename(io: std.Io, batch: *Client.Batch) !void {
    const source: Vec = .from("source");
    const dest: Vec = .from("dest");

    try batch.appendItem(source, .{ .string = "item" });
    try batch.set(dest, .{ .string = "old" }, .{});
    try batch.rename(source, dest, .{});
    const skipped = try batch.flush(io);
    try integration.expectReplies(skipped, &.{ .{ .integer = 1 }, .void, .{ .integer = 0 } });

    try batch.get(&.{dest}, .{});
    const preserved = try batch.flushOneAs(io, .list);
    try integration.expectList(preserved, &.{.{ .string = "old" }});

    try batch.rename(source, dest, .{ .if_not_exists = false });
    try batch.typeOf(&.{ source, dest });
    try batch.getItems(dest, .{});
    const moved = try batch.flush(io);

    const renamed = try moved.peekAtAs(0, .integer);
    const types = try moved.peekAtAs(1, .list);
    const items = try moved.peekAtAs(2, .list);
    try std.testing.expect(renamed == 1);
    try integration.expectList(types, &.{ .{ .@"error" = .key_not_found }, .{ .string = "list" } });
    try integration.expectList(items, &.{.{ .string = "item" }});

    try batch.delItems(dest, .{});
    try batch.rename(dest, source, .{});
    const cleared = try batch.flush(io);
    try integration.expectReplies(cleared, &.{ .{ .integer = 1 }, .{ .integer = 1 } });

    try batch.getItems(source, .{});
    const empty = try batch.flushOneAs(io, .list);
    try integration.expectList(empty, &.{});
}

fn testRenameSameOrMissingKey(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("key");
    const absent: Vec = .from("absent");

    try batch.set(key, .{ .integer = 1 }, .{});
    try batch.rename(key, key, .{});
    try batch.rename(absent, absent, .{});
    try batch.rename(absent, key, .{});
    try batch.rename(absent, .from("new"), .{});
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{
        .void,
        .{ .integer = 1 },
        .{ .integer = 1 },
        .{ .integer = 0 },
        .{ .@"error" = .key_not_found },
    });

    try batch.get(&.{key}, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{.{ .integer = 1 }});
}

fn testPurge(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("key");

    for ([_]Vec{ key, .from("other") }) |name| try batch.set(name, .void, .{});
    try batch.purge();
    try batch.count(.{});
    try batch.set(key, .{ .integer = 3 }, .{});
    const replies = try batch.flush(io);
    try integration.expectReplies(replies, &.{ .void, .void, .void, .{ .integer = 0 }, .void });

    try batch.get(&.{key}, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{.{ .integer = 3 }});
}

fn testAppendItem(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("jobs");

    try batch.appendItem(key, .{ .integer = 7 });
    try batch.appendItem(key, .{ .string = "second" });
    try batch.countItems(key);
    const lengths = try batch.flush(io);
    try integration.expectReplies(
        lengths,
        &.{ .{ .integer = 1 }, .{ .integer = 2 }, .{ .integer = 2 } },
    );

    try batch.getItems(key, .{});
    const items = try batch.flushOneAs(io, .list);
    try integration.expectList(items, &.{ .{ .integer = 7 }, .{ .string = "second" } });
}

fn testAppendString(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("text");
    const empty: Vec = .from("empty");

    try batch.appendString(key, .{ .string = "hello" });
    try batch.appendString(key, .{ .string = "!" });
    try batch.appendString(empty, .{ .string = "" });
    const lengths = try batch.flush(io);
    try integration.expectReplies(
        lengths,
        &.{ .{ .integer = 5 }, .{ .integer = 6 }, .{ .integer = 0 } },
    );

    try batch.get(&.{ key, empty }, .{});
    const strings = try batch.flushOneAs(io, .list);
    try integration.expectList(strings, &.{ .{ .string = "hello!" }, .{ .string = "" } });
}

fn testGetItems(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("data");
    const point: value.Point = .{ .x = -2, .y = 0.25, .z = 17 };

    try batch.appendItem(key, .void);
    try batch.appendItem(key, .{ .string = "text" });
    try batch.appendItem(key, .{ .point = point });
    const writes = try batch.flush(io);
    try integration.expectReplies(
        writes,
        &.{ .{ .integer = 1 }, .{ .integer = 2 }, .{ .integer = 3 } },
    );

    const items = [_]Value{ .void, .{ .string = "text" }, .{ .point = point } };
    const types = [_]Value{
        .{ .string = "void" },
        .{ .string = "string" },
        .{ .string = "point" },
    };
    const cases = [_]struct {
        config: Client.Batch.ItemsConfig = .{},
        from: usize = 0,
        to: usize = items.len,
    }{
        .{},
        .{
            .config = .{ .range = .{ .from_index = -2, .to_index = -2 } },
            .from = 1,
            .to = 2,
        },
        .{ .config = .{ .limit = .init(1) }, .to = 1 },
        .{ .config = .{ .limit = .init(0) }, .to = 0 },
    };

    for (cases) |case| {
        try batch.getItems(key, case.config);
        try batch.typeOfItems(key, case.config);
        const replies = try batch.flush(io);

        const actual_items = try replies.peekAtAs(0, .list);
        const actual_types = try replies.peekAtAs(1, .list);
        try integration.expectList(actual_items, items[case.from..case.to]);
        try integration.expectList(actual_types, types[case.from..case.to]);
    }
}

fn testInsertString(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("text");
    const cases = [_]struct { index: i64, expected: []const u8 }{
        .{ .index = 2, .expected = "abXYcd" },
        .{ .index = -1, .expected = "abcXYd" },
        .{ .index = 90, .expected = "abcXYd" },
        .{ .index = -90, .expected = "XYabcd" },
    };

    for (cases) |case| {
        try batch.set(key, .{ .string = "abcd" }, .{});
        try batch.insertString(key, .{ .string = "XY" }, .{
            .index = @bitCast(case.index),
            .get = true,
            .replace = false,
        });
        const inserted = try batch.flush(io);
        try integration.expectReplies(inserted, &.{ .void, .{ .string = "abcd" } });

        try batch.get(&.{key}, .{});
        const values = try batch.flushOneAs(io, .list);
        try integration.expectList(values, &.{.{ .string = case.expected }});
    }
}

fn testInsertStringDefaultIndex(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("text");

    try batch.set(key, .{ .string = "abcd" }, .{});
    try batch.insertString(key, .{ .string = "XY" }, .{ .get = false, .replace = false });
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{ .void, .void });

    try batch.get(&.{key}, .{});
    const strings = try batch.flushOneAs(io, .list);
    try integration.expectList(strings, &.{.{ .string = "abcXYd" }});
}

fn testReplaceString(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("text");

    try batch.set(key, .{ .string = "abcd" }, .{});
    try batch.insertString(key, .{ .string = "XY" }, .{ .index = 2, .get = true, .replace = true });
    try batch.insertString(key, .{ .string = "" }, .{ .index = 0, .get = true, .replace = true });
    const replaced = try batch.flush(io);
    try integration.expectReplies(
        replaced,
        &.{ .void, .{ .string = "abcd" }, .{ .string = "abXY" } },
    );

    try batch.get(&.{key}, .{});
    const values = try batch.flushOneAs(io, .list);
    try integration.expectList(values, &.{.{ .string = "abXY" }});
}

fn testInsertItem(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("list");
    const cases = [_]struct { index: i64, old: i64, expected: [3]i64 }{
        .{ .index = 1, .old = 2, .expected = .{ 1, 9, 2 } },
        .{ .index = -2, .old = 1, .expected = .{ 9, 1, 2 } },
        .{ .index = 100, .old = 2, .expected = .{ 1, 9, 2 } },
    };

    for (cases) |case| {
        try batch.appendItem(key, .{ .integer = 1 });
        try batch.appendItem(key, .{ .integer = 2 });
        try batch.insertItem(key, .{ .integer = 9 }, .{
            .index = @bitCast(case.index),
            .get = true,
            .replace = false,
        });
        const inserted = try batch.flush(io);
        try integration.expectReplies(inserted, &.{
            .{ .integer = 1 }, .{ .integer = 2 }, .{ .integer = case.old },
        });

        try batch.getItems(key, .{});
        var items = try batch.flushOneAs(io, .list);
        try std.testing.expect(items.count() == case.expected.len);
        for (case.expected) |expected| {
            const item = (try items.takeAs(.integer)).?;
            try std.testing.expect(item == expected);
        }

        try batch.del(&.{key}, .{});
        const deleted = try batch.flushOneAs(io, .integer);
        try std.testing.expect(deleted == 1);
    }
}

fn testReplaceItem(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("list");

    for ([_]i64{ 1, 2, 3 }) |item| try batch.appendItem(key, .{ .integer = item });
    try batch.insertItem(key, .{ .string = "two" }, .{ .index = 1, .get = true, .replace = true });
    const replaced = try batch.flush(io);
    try integration.expectReplies(replaced, &.{
        .{ .integer = 1 },
        .{ .integer = 2 },
        .{ .integer = 3 },
        .{ .integer = 2 },
    });

    try batch.getItems(key, .{});
    const items = try batch.flushOneAs(io, .list);
    try integration.expectList(
        items,
        &.{ .{ .integer = 1 }, .{ .string = "two" }, .{ .integer = 3 } },
    );
}

fn testInsertItemDefaultIndex(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("list");

    try batch.appendItem(key, .{ .integer = 1 });
    try batch.appendItem(key, .{ .integer = 2 });
    try batch.insertItem(key, .{ .integer = 8 }, .{ .get = false, .replace = false });
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{ .{ .integer = 1 }, .{ .integer = 2 }, .void });

    try batch.getItems(key, .{});
    const items = try batch.flushOneAs(io, .list);
    try integration.expectList(items, &.{
        .{ .integer = 1 }, .{ .integer = 8 }, .{ .integer = 2 },
    });

    try batch.delItems(key, .{});
    try batch.insertItem(key, .{ .integer = 7 }, .{ .get = false, .replace = false });
    const refill = try batch.flush(io);
    try integration.expectReplies(refill, &.{ .{ .integer = 3 }, .void });

    try batch.getItems(key, .{});
    const refilled = try batch.flushOneAs(io, .list);
    try integration.expectList(refilled, &.{.{ .integer = 7 }});
}

fn testDelItems(io: std.Io, batch: *Client.Batch) !void {
    const key: Vec = .from("list");
    const range: Client.Batch.Range = .{ .from_index = 1, .to_index = 2 };

    for ([_]i64{ 1, 2, 3, 4 }) |item| try batch.appendItem(key, .{ .integer = item });
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{
        .{ .integer = 1 }, .{ .integer = 2 }, .{ .integer = 3 }, .{ .integer = 4 },
    });

    try batch.delItems(key, .{ .range = range, .get = true });
    const middle = try batch.flushOneAs(io, .list);
    try integration.expectList(middle, &.{ .{ .integer = 2 }, .{ .integer = 3 } });

    try batch.delItems(key, .{ .limit = .init(0), .get = true });
    const skipped = try batch.flushOneAs(io, .list);
    try integration.expectList(skipped, &.{});

    try batch.delItems(key, .{ .limit = .init(1), .get = true });
    const deleted = try batch.flushOneAs(io, .list);
    try integration.expectList(deleted, &.{.{ .integer = 1 }});

    try batch.getItems(key, .{});
    const remaining = try batch.flushOneAs(io, .list);
    try integration.expectList(remaining, &.{.{ .integer = 4 }});

    try batch.delItems(key, .{});
    try batch.delItems(key, .{});
    try batch.countItems(key);
    const removed = try batch.flush(io);
    try integration.expectReplies(removed, &.{
        .{ .integer = 1 }, .{ .integer = 0 }, .{ .integer = 0 },
    });

    try batch.getItems(key, .{});
    const empty = try batch.flushOneAs(io, .list);
    try integration.expectList(empty, &.{});
}

fn testMatchingOverlap(io: std.Io, batch: *Client.Batch) !void {
    const all: []const Vec = &.{.from("*")};

    try batch.keysMatching(all, .{});
    const empty = try batch.flushOneAs(io, .list);
    try integration.expectList(empty, &.{});

    try batch.countMatching(all, .{});
    const count = try batch.flushOneAs(io, .integer);
    try std.testing.expect(count == 0);

    const keys = [_]Vec{ .from("job:1"), .from("job:2"), .from("job:12") };
    const patterns: []const Vec = &.{ .from("job:1"), .from("job:?") };

    for (keys) |key| try batch.set(key, .void, .{});
    try batch.countMatching(patterns, .{});
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{ .void, .void, .void, .{ .integer = 2 } });

    try batch.keysMatching(patterns, .{});
    const matches = try batch.flushOneAs(io, .list);
    const first = try matches.peekAtAs(0, .string);
    const expected: [2]Value = if (std.mem.eql(u8, first, "job:1"))
        .{ .{ .string = "job:1" }, .{ .string = "job:2" } }
    else
        .{ .{ .string = "job:2" }, .{ .string = "job:1" } };
    try integration.expectList(matches, &expected);
}

fn testDelMatching(io: std.Io, batch: *Client.Batch) !void {
    const keys = [_]Vec{ .from("log:1"), .from("log:2"), .from("log:3"), .from("other") };
    const patterns: []const Vec = &.{.from("*")};

    for (keys) |key| try batch.set(key, .void, .{});
    try batch.delMatching(&.{}, .{});
    try batch.delMatching(patterns, .{ .limit = .init(0) });
    try batch.delMatching(keys[0..1], .{});
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{
        .void,             .void,             .void,             .void,
        .{ .integer = 0 }, .{ .integer = 0 }, .{ .integer = 1 },
    });

    try batch.exists(&keys);
    const existence = try batch.flushOneAs(io, .list);
    try integration.expectList(existence, &.{
        .{ .integer = 0 }, .{ .integer = 1 }, .{ .integer = 1 }, .{ .integer = 1 },
    });

    try batch.delMatching(patterns, .{ .limit = .init(1) });
    try batch.count(.{});

    try batch.delMatching(patterns, .{});
    try batch.delMatching(patterns, .{});
    try batch.count(.{});
    const deleted = try batch.flush(io);
    try integration.expectReplies(deleted, &.{
        .{ .integer = 1 },
        .{ .integer = 2 },
        .{ .integer = 2 },
        .{ .integer = 0 },
        .{ .integer = 0 },
    });
}

fn testKeysCursor(io: std.Io, batch: *Client.Batch) !void {
    try batch.set(.from("job:1"), .void, .{});
    try batch.set(.from("other"), .void, .{});
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{ .void, .void });

    const cursor = batch.cursor();
    var pages = cursor.keysIterator(&.{.from("job:*")}, 1, 2);
    const keys = (try pages.next(io)).?;
    try integration.expectList(keys, &.{.{ .string = "job:1" }});
    try std.testing.expect((try pages.next(io)) == null);
}

fn testCountCursor(io: std.Io, batch: *Client.Batch) !void {
    const keys = [_]Vec{ .from("job:1"), .from("job:2"), .from("job:3") };

    for (keys) |key| try batch.set(key, .void, .{});
    const writes = try batch.flush(io);
    try integration.expectReplies(writes, &.{ .void, .void, .void });

    const cursor = batch.cursor();
    var counts = cursor.countIterator(&.{.from("job:*")}, 2, keys.len);
    const first = (try counts.next(io)).?;
    try std.testing.expect(first == 2);
    const second = (try counts.next(io)).?;
    try std.testing.expect(second == 1);
    try std.testing.expect((try counts.next(io)) == null);
}
