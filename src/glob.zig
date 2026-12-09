//! Copyright 2026 Andrea Vaccaro
//! Licensed under the Apache License, Version 2.0
//! http://www.apache.org/licenses/LICENSE-2.0
//!
//! This file is part of "Rapto".
//! It contains the implementation of glob matching.

const std = @import("std");

pub fn classify(string: []const u8) enum { any, literal, pattern } {
    if (std.mem.findAny(u8, string, "*?[\\") == null)
        return .literal;
    if (std.mem.findNone(u8, string, "*") == null)
        return .any;
    return .pattern;
}

/// Glob matching related to https://github.com/gcc-mirror/gcc/blob/master/libiberty/fnmatch.c.
pub fn match(pattern: []const u8, string: []const u8) bool {
    for (pattern, 0..) |token, index| switch (token) {
        '*', '?', '[', '\\' => return matchWild(pattern[index..], string[index..]),
        else => if (index == string.len or token != string[index]) return false,
    };
    return pattern.len == string.len;
}

fn matchWild(pattern: []const u8, string: []const u8) bool {
    var pattern_index: usize = 0;
    var string_index: usize = 0;

    // Only the most recent '*' can extend an already matched prefix.
    var retry_pattern: usize = 0;
    var retry_string: usize = 0;
    var anchor: ?u8 = null;

    while (true) {
        while (pattern_index < pattern.len) {
            const token = pattern[pattern_index];
            pattern_index += 1;

            if (token == '*') {
                // Consecutive wildcards require one byte per '?' and one retry point.
                while (pattern_index < pattern.len) : (pattern_index += 1) {
                    switch (pattern[pattern_index]) {
                        '*' => {},
                        '?' => {
                            if (string_index == string.len) return false;
                            string_index += 1;
                        },
                        else => break,
                    }
                }
                if (pattern_index == pattern.len) return true;

                const suffix = pattern[pattern_index..];
                if (std.mem.findAny(u8, suffix, "*?[\\") == null) {
                    return std.mem.endsWith(u8, string[string_index..], suffix);
                }

                anchor = switch (pattern[pattern_index]) {
                    '[' => null,
                    '\\' => if (pattern_index + 1 < pattern.len)
                        pattern[pattern_index + 1]
                    else
                        return false,
                    else => |literal| literal,
                };
                if (anchor) |literal| {
                    string_index = std.mem.findScalarPos(u8, string, string_index, literal) orelse
                        return false;
                }
                retry_pattern = pattern_index;
                retry_string = string_index;
                continue;
            }

            if (string_index == string.len) return false;
            const byte = string[string_index];
            switch (token) {
                '?' => {},
                '\\' => {
                    if (pattern_index == pattern.len) return false;
                    if (byte != pattern[pattern_index]) break;
                    pattern_index += 1;
                },
                '[' => {
                    const matched = matchClass(pattern, &pattern_index, byte) orelse return false;
                    if (!matched) break;
                },
                else => if (byte != token) break,
            }
            string_index += 1;
        }

        if (pattern_index == pattern.len and string_index == string.len) return true;
        if (retry_pattern == 0 or retry_string == string.len) return false;

        retry_string += 1;
        if (anchor) |literal| {
            retry_string = std.mem.findScalarPos(u8, string, retry_string, literal) orelse
                return false;
        }
        pattern_index = retry_pattern;
        string_index = retry_string;
    }
}

fn matchClass(pattern: []const u8, index: *usize, byte: u8) ?bool {
    var p = index.*;
    const negated = p < pattern.len and (pattern[p] == '!' or pattern[p] == '^');
    if (negated) p += 1;

    var matched = false;
    while (p < pattern.len) {
        if (pattern[p] == '\\') p += 1;
        if (p == pattern.len) return null;
        const first = pattern[p];
        p += 1;

        var last = first;
        if (p + 1 < pattern.len and pattern[p] == '-' and pattern[p + 1] != ']') {
            p += 1;
            if (pattern[p] == '\\') p += 1;
            if (p == pattern.len) return null;
            last = pattern[p];
            p += 1;
        }

        matched = matched or (byte >= first and byte <= last);
        if (p < pattern.len and pattern[p] == ']') {
            index.* = p + 1;
            return matched != negated;
        }
    }

    return null;
}

test "classify" {
    try std.testing.expect(classify("") == .literal);
    try std.testing.expect(classify("*") == .any);
    try std.testing.expect(classify("**") == .any);
    try std.testing.expect(classify("***") == .any);
    try std.testing.expect(classify("****") == .any);
    try std.testing.expect(classify("a") == .literal);
    try std.testing.expect(classify("abc") == .literal);
    try std.testing.expect(classify("abc123") == .literal);
    try std.testing.expect(classify("]") == .literal);
    try std.testing.expect(classify("abc]def") == .literal);
    try std.testing.expect(classify("a*b") == .pattern);
    try std.testing.expect(classify("*a") == .pattern);
    try std.testing.expect(classify("a*") == .pattern);
    try std.testing.expect(classify("*a*") == .pattern);
    try std.testing.expect(classify("***?***") == .pattern);
    try std.testing.expect(classify("?") == .pattern);
    try std.testing.expect(classify("a?b") == .pattern);
    try std.testing.expect(classify("*?") == .pattern);
    try std.testing.expect(classify("[") == .pattern);
    try std.testing.expect(classify("[abc]") == .pattern);
    try std.testing.expect(classify("a[bc]d") == .pattern);
    try std.testing.expect(classify("\\") == .pattern);
    try std.testing.expect(classify("a\\b") == .pattern);
    try std.testing.expect(classify("\\*") == .pattern);
    try std.testing.expect(classify("\\?") == .pattern);
    try std.testing.expect(classify("\\[") == .pattern);
}

test "match" {
    try std.testing.expect(match("", ""));
    try std.testing.expect(!match("", "a"));
    try std.testing.expect(!match("a", ""));
    try std.testing.expect(match("abc", "abc"));
    try std.testing.expect(!match("abc", "abd"));
    try std.testing.expect(!match("abc", "ab"));
    try std.testing.expect(!match("abc", "abcd"));
    try std.testing.expect(!match("ABC", "abc"));

    try std.testing.expect(match("a?c", "abc"));
    try std.testing.expect(!match("a?c", "ac"));
    try std.testing.expect(match("?", "a"));
    try std.testing.expect(!match("?", ""));
    try std.testing.expect(match("???", "abc"));
    try std.testing.expect(!match("???", "ab"));

    try std.testing.expect(match("*", ""));
    try std.testing.expect(match("*", "anything"));
    try std.testing.expect(match("**", "anything"));
    try std.testing.expect(match("***", ""));
    try std.testing.expect(match("a*", "a"));
    try std.testing.expect(match("a*", "ab"));
    try std.testing.expect(!match("a*", "b"));
    try std.testing.expect(match("*a", "ba"));
    try std.testing.expect(!match("*a", "b"));
    try std.testing.expect(match("a*b", "aXXb"));
    try std.testing.expect(!match("a*b", "aXXbY"));
    try std.testing.expect(match("a*b*c", "aXXbYYc"));
    try std.testing.expect(!match("a*b*c", "aXXcYYb"));
    try std.testing.expect(match("a*bc*bc", "abxbcxbc"));
    try std.testing.expect(match("*?*?b", "aab"));
    try std.testing.expect(!match("*a*a*a*b", "aaaaac"));
    try std.testing.expect(match("*.txt", "report.txt"));
    try std.testing.expect(!match("*.txt", "report.md"));
    try std.testing.expect(match("file?.log", "file1.log"));
    try std.testing.expect(!match("file?.log", "file12.log"));

    try std.testing.expect(match("*[0-9]", "abc5"));
    try std.testing.expect(!match("*[0-9]", "abcx"));
    try std.testing.expect(match("*[0-9]*", "abc5def"));
    try std.testing.expect(match("*[0-9]x*ab", "1y2x-ab"));

    try std.testing.expect(match("[abc]", "a"));
    try std.testing.expect(match("[abc]", "b"));
    try std.testing.expect(match("[abc]", "c"));
    try std.testing.expect(!match("[abc]", "d"));
    try std.testing.expect(match("[!abc]", "d"));
    try std.testing.expect(!match("[!abc]", "a"));
    try std.testing.expect(match("[^abc]", "d"));
    try std.testing.expect(!match("[^abc]", "a"));

    try std.testing.expect(match("[a-c]", "a"));
    try std.testing.expect(match("[a-c]", "b"));
    try std.testing.expect(match("[a-c]", "c"));
    try std.testing.expect(!match("[a-c]", "d"));
    try std.testing.expect(!match("[c-a]", "a"));
    try std.testing.expect(!match("[c-a]", "b"));
    try std.testing.expect(!match("[c-a]", "c"));

    try std.testing.expect(match("[\\]]", "]"));
    try std.testing.expect(!match("[\\]]", "a"));
    try std.testing.expect(match("[\\-]", "-"));

    try std.testing.expect(!match("[abc", "a"));
    try std.testing.expect(!match("[abc", "d"));

    try std.testing.expect(match("a\\*b", "a*b"));
    try std.testing.expect(!match("a\\*b", "axb"));
    try std.testing.expect(match("a\\?b", "a?b"));
    try std.testing.expect(!match("a\\?b", "axb"));
    try std.testing.expect(!match("a\\", "a"));

    try std.testing.expect(match("a\\*[0-9]", "a*5"));
    try std.testing.expect(!match("a\\*[0-9]", "a*x"));

    try std.testing.expect(match("[a\\]]", "a"));
    try std.testing.expect(match("[a\\]]", "]"));
    try std.testing.expect(!match("[a\\]]", "a]"));
}
