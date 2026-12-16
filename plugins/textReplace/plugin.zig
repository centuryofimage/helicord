// TextReplace: replaces text in messages you send.
//
// Ported from Vencord: src/plugins/textReplace
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2023 Vendicated and contributors
// Original authors: AutumnVN, TheKodeToad
// Helicord port: bep
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// Not ported yet: "only if includes", and messages you edit. Rules are one line of
// text here, since options can't be lists. Regexes run on Oniguruma, set up to
// read JavaScript's, so that rules made for Vencord work.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");
const onig = @import("oniguruma");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "TextReplace",
    .description = "Replace text in your messages",
    .authors = heli.authors(&.{ devs.AutumnVN, devs.TheKodeToad, devs.bep }),
    .tags = heli.tags(&.{ "Chat", "Customisation", "Utility" }),
    .options = heli.options(&.{
        heli.stringOption("rules", "Rules as find=>replace with | between them, for example: brb=>be right back|:shrug:=>¯\\_(ツ)_/¯. Spaces count, since the message has one on each side: \" u => you \" only changes whole words. \\n is a new line.", ""),
        heli.stringOption("regexRules", "The same with regexes, after the rules above: /find/flags=>replace with | between them, for example: /\\bu\\b/gi=>you|/(\\d+) ?eur/g=>€$1. Without g only the first match is replaced.", ""),
    }),
    .options_changed = &optionsChanged,
    .edit_message = &editMessage,
};

const Rules = struct { buf: [1024]u8 = undefined, len: usize = 0 };
/// Plain and regex.
var shared: [2]Rules = .{ .{}, .{} };
var lock: heli.Lock = .{};

fn optionsChanged(raw: heli.ApiPtr) callconv(.c) void {
    const api = heli.Api.of(raw);
    // Before any other thread can see a rule.
    startRegex();
    var it: RegexRules = .{ .rest = api.optionString("regexRules") };
    var n: usize = 1;
    while (it.next()) |rule| : (n += 1) {
        var why: [onig.ONIG_MAX_ERROR_MESSAGE_LEN]u8 = undefined;
        if (compile(rule orelse {
            say(api, n, "not /find/flags=>replace");
            continue;
        }, &why)) |regex| onig.onig_free(regex) else |_| say(api, n, std.mem.sliceTo(&why, 0));
    }
    for ([_][*:0]const u8{ "rules", "regexRules" }, &shared) |key, *to| {
        const text = api.optionString(key);
        lock.lock();
        defer lock.unlock();
        to.len = @min(text.len, to.buf.len);
        @memcpy(to.buf[0..to.len], text[0..to.len]);
    }
}

fn say(api: heli.Api, n: usize, why: []const u8) void {
    var buf: [200]u8 = undefined;
    api.log(std.fmt.bufPrintSentinel(&buf, "regex rule {d} skipped: {s}", .{ n, why }, 0) catch return);
}

fn editMessage(text: [*c]u8, len: usize, room: usize) callconv(.c) usize {
    lock.lock();
    const rules = shared;
    lock.unlock();
    return applyRegexes(rules[1].buf[0..rules[1].len], text[0..room], apply(rules[0].buf[0..rules[0].len], text[0..room], len));
}

/// `/find/flags=>replace|/find/...`. As in JavaScript, a / inside `find` needs a
/// \ or brackets around it. That leaves no doubt where `find` ends, so it can
/// have | and => in it.
const RegexRules = struct {
    rest: []const u8,

    const Rule = struct { find: []const u8, flags: []const u8, with: []const u8 };

    /// Null at the end, and a null inside that for a rule that isn't one.
    fn next(it: *RegexRules) ??Rule {
        const s = it.rest;
        if (s.len == 0) return null;
        const close = closingSlash(s) orelse return it.skip(0);
        const arrow = std.mem.indexOfPos(u8, s, close, "=>") orelse return it.skip(close);
        const flags = s[close + 1 .. arrow];
        if (close == 1 or std.mem.findNone(u8, flags, "dgimsuvy") != null) return it.skip(close);
        const end = std.mem.indexOfPos(u8, s, arrow + 2, "|/") orelse s.len;
        it.rest = s[@min(end + 1, s.len)..];
        return @as(?Rule, .{ .find = s[1..close], .flags = flags, .with = s[arrow + 2 .. end] });
    }

    fn skip(it: *RegexRules, from: usize) ??Rule {
        const end = std.mem.indexOfPos(u8, it.rest, from, "|/") orelse it.rest.len;
        it.rest = it.rest[@min(end + 1, it.rest.len)..];
        return @as(?Rule, null);
    }

    fn closingSlash(s: []const u8) ?usize {
        if (s[0] != '/') return null;
        var in_class = false;
        var i: usize = 1;
        while (i < s.len) : (i += 1) switch (s[i]) {
            '\\' => i += 1,
            '[' => in_class = true,
            ']' => in_class = false,
            '/' => if (!in_class) return i,
            else => {},
        };
        return null;
    }
};

var syntax: onig.OnigSyntaxType = undefined;
var started = false;

fn startRegex() void {
    if (started) return;
    var encodings = [_]onig.OnigEncoding{&onig.OnigEncodingUTF8};
    _ = onig.onig_initialize(&encodings, encodings.len);
    // Java's is the closest to JavaScript's: it has \uHHHH.
    syntax = onig.OnigSyntaxJava;
    syntax.op2 |= onig.ONIG_SYN_OP2_QMARK_LT_NAMED_GROUP | onig.ONIG_SYN_OP2_ESC_K_NAMED_BACKREF;
    syntax.op2 &= ~@as(c_uint, onig.ONIG_SYN_OP2_CCLASS_SET_OP | onig.ONIG_SYN_OP2_ESC_CAPITAL_Q_QUOTE);
    started = true;
}

fn compile(rule: RegexRules.Rule, why: *[onig.ONIG_MAX_ERROR_MESSAGE_LEN]u8) error{BadRegex}!onig.OnigRegex {
    var options: onig.OnigOptionType = onig.ONIG_OPTION_WORD_IS_ASCII | onig.ONIG_OPTION_DIGIT_IS_ASCII | onig.ONIG_OPTION_CAPTURE_GROUP;
    for (rule.flags) |f| options |= switch (f) {
        'i' => onig.ONIG_OPTION_IGNORECASE,
        // Oniguruma's name for a . that matches new lines.
        's' => onig.ONIG_OPTION_MULTILINE,
        'm' => onig.ONIG_OPTION_NEGATE_SINGLELINE,
        else => 0,
    };
    var regex: onig.OnigRegex = null;
    var info: onig.OnigErrorInfo = undefined;
    const rc = onig.onig_new(&regex, rule.find.ptr, rule.find.ptr + rule.find.len, options, &onig.OnigEncodingUTF8, &syntax, &info);
    if (rc == onig.ONIG_NORMAL) return regex;
    _ = onig.onig_error_code_to_str(why, rc, &info);
    return error.BadRegex;
}

/// As many bytes as the core gives for a message.
const longest = 16_000;

fn applyRegexes(rules: []const u8, room: []u8, before: usize) usize {
    var len = before;
    var it: RegexRules = .{ .rest = rules };
    while (it.next()) |maybe| {
        const rule = maybe orelse continue;
        // Compiled for each message: it takes microseconds, and there is nothing
        // to share between threads.
        var why: [onig.ONIG_MAX_ERROR_MESSAGE_LEN]u8 = undefined;
        const regex = compile(rule, &why) catch continue;
        defer onig.onig_free(regex);
        var buf: [longest]u8 = undefined;
        const new = replaceRegex(regex, rule, room[0..len], buf[0..@min(buf.len, room.len)]) orelse continue;
        const kept = std.mem.trim(u8, new, " \n");
        // A message can't be empty.
        if (kept.len == 0) continue;
        @memcpy(room[0..kept.len], kept);
        len = kept.len;
    }
    return len;
}

/// Null if it doesn't fit, or Oniguruma gives up: then the rule is left out.
fn replaceRegex(regex: onig.OnigRegex, rule: RegexRules.Rule, text: []const u8, buf: []u8) ?[]const u8 {
    const region = onig.onig_region_new() orelse return null;
    defer onig.onig_region_free(region, 1);

    const all = std.mem.findScalar(u8, rule.flags, 'g') != null;
    const end = text.ptr + text.len;
    var out: std.Io.Writer = .fixed(buf);
    var copied: usize = 0;
    var from: usize = 0;
    while (from <= text.len) {
        const rc = onig.onig_search(regex, text.ptr, end, text.ptr + from, end, region, onig.ONIG_OPTION_NONE);
        if (rc == onig.ONIG_MISMATCH) break;
        if (rc < 0) return null;
        const groups: Groups = .{ .regex = regex, .region = region, .text = text };
        const match = groups.get(0).?;
        const at = @intFromPtr(match.ptr) - @intFromPtr(text.ptr);
        out.writeAll(text[copied..at]) catch return null;
        groups.expand(&out, rule.with) catch return null;
        copied = at + match.len;
        if (!all) break;
        // An empty match: go on after the next character, or it never ends.
        from = if (match.len != 0) copied else if (copied < text.len)
            copied + (std.unicode.utf8ByteSequenceLength(text[copied]) catch 1)
        else
            break;
    }
    out.writeAll(text[copied..]) catch return null;
    return out.buffered();
}

const Groups = struct {
    regex: onig.OnigRegex,
    region: *onig.OnigRegion,
    text: []const u8,

    /// Empty if it took no part in the match, null if there is no such group.
    fn get(g: Groups, n: usize) ?[]const u8 {
        if (n >= @as(usize, @intCast(g.region.num_regs))) return null;
        if (g.region.beg[n] < 0) return "";
        return g.text[@intCast(g.region.beg[n])..@intCast(g.region.end[n])];
    }

    /// What JavaScript's replace makes of `with`: $1, $<name>, $&, $`, $' and $$.
    fn expand(g: Groups, out: *std.Io.Writer, with: []const u8) std.Io.Writer.Error!void {
        var i: usize = 0;
        while (i < with.len) {
            const rest = with[i..];
            if (std.mem.startsWith(u8, rest, "\\n")) {
                try out.writeByte('\n');
                i += 2;
            } else if (g.reference(rest)) |r| {
                try out.writeAll(r.text);
                i += r.len;
            } else {
                try out.writeByte(with[i]);
                i += 1;
            }
        }
    }

    fn reference(g: Groups, s: []const u8) ?struct { text: []const u8, len: usize } {
        if (s.len < 2 or s[0] != '$') return null;
        const match = g.get(0).?;
        const start = @intFromPtr(match.ptr) - @intFromPtr(g.text.ptr);
        switch (s[1]) {
            '$' => return .{ .text = "$", .len = 2 },
            '&' => return .{ .text = match, .len = 2 },
            '`' => return .{ .text = g.text[0..start], .len = 2 },
            '\'' => return .{ .text = g.text[start + match.len ..], .len = 2 },
            '0'...'9' => {
                // $12 is group 12 if there is one, or else group 1 and a 2.
                var digits: usize = if (s.len > 2 and std.ascii.isDigit(s[2])) 2 else 1;
                while (digits > 0) : (digits -= 1) {
                    const n = std.fmt.parseInt(usize, s[1..][0..digits], 10) catch unreachable;
                    if (n != 0) if (g.get(n)) |text| return .{ .text = text, .len = 1 + digits };
                }
                return null;
            },
            '<' => {
                if (onig.onig_number_of_names(g.regex) == 0) return null;
                const close = std.mem.findScalar(u8, s, '>') orelse return null;
                const name = s[2..close];
                const n = onig.onig_name_to_backref_number(g.regex, name.ptr, name.ptr + name.len, g.region);
                return .{ .text = if (n > 0) g.get(@intCast(n)).? else "", .len = close + 1 };
            },
            else => return null,
        }
    }
};

/// Each rule goes over what the ones before made of it, like Vencord's.
fn apply(rules: []const u8, room: []u8, before: usize) usize {
    var len = before;
    var it = std.mem.splitScalar(u8, rules, '|');
    while (it.next()) |rule| {
        const arrow = std.mem.indexOf(u8, rule, "=>") orelse continue;
        if (arrow == 0 or len + 2 > room.len) continue;
        @memmove(room[1..][0..len], room[0..len]);
        room[0] = ' ';
        room[len + 1] = ' ';
        len = replaceAll(room, len + 2, rule[0..arrow], rule[arrow + 2 ..]);
        const kept = std.mem.trim(u8, room[0..len], " \n");
        len = kept.len;
        @memmove(room[0..len], kept);
    }
    return len;
}

fn replaceAll(room: []u8, before: usize, find: []const u8, with: []const u8) usize {
    var line_buf: [1024]u8 = undefined;
    const n = std.mem.replace(u8, with, "\\n", "\n", &line_buf);
    const new = line_buf[0 .. with.len - n];
    var len = before;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, room[0..len], i, find)) |at| {
        const after = len - at - find.len;
        if (at + new.len + after > room.len) break;
        @memmove(room[at + new.len ..][0..after], room[at + find.len ..][0..after]);
        @memcpy(room[at..][0..new.len], new);
        i = at + new.len;
        len = i + after;
    }
    return len;
}

fn expectApplied(expected: []const u8, rules: []const u8, text: []const u8) !void {
    var buf: [100]u8 = undefined;
    @memcpy(buf[0..text.len], text);
    try std.testing.expectEqualStrings(expected, buf[0..apply(rules, &buf, text.len)]);
}

test "rules" {
    try expectApplied("be right back, be right back", "brb=>be right back", "brb, brb");
    try expectApplied("you up, you", " u => you ", "u up, u");
    try expectApplied("but", " u => you ", "but");
    try expectApplied("c", "a=>b|b=>c", "a");
    try expectApplied("a\nb", "-=>\\n", "a-b");
    try expectApplied("ab", "x=>", "axb");
    try expectApplied("same", "", "same");
    try expectApplied("same", "nothing|=>x|", "same");
    // A replacement that has what it replaces doesn't go on forever.
    try expectApplied("aa", "a=>aa", "a");
}

fn expectRegex(expected: []const u8, rules: []const u8, text: []const u8) !void {
    startRegex();
    var buf: [100]u8 = undefined;
    @memcpy(buf[0..text.len], text);
    try std.testing.expectEqualStrings(expected, buf[0..applyRegexes(rules, &buf, text.len)]);
}

test "regex rules" {
    try expectRegex("you, but You", "/\\bu\\b/g=>you|/\\bU\\b/=>You", "u, but U");
    try expectRegex("x a", "/a/=>x", "a a");
    try expectRegex("x x", "/A/gi=>x", "a a");
    // | and => inside a regex, / in brackets or after a backslash.
    try expectRegex("1 1 c", "/a|b/g=>1", "a b c");
    try expectRegex("1", "/a=>|\\/=>b/=>1", "/=>b");
    try expectRegex("a-b-c", "/[/|]/g=>-|/x/=>y", "a/b|c");
    try expectRegex("b c", "/nothing|/x/=>y|/a/=>b", "a c");
    try expectRegex("same", "junk|/(/=>x|/a/q=>b|//=>c", "same");
    try expectRegex("a\nb", "/-/=>\\n", "a-b");
    try expectRegex("same", "/.*/=>", "same");
    // m and s.
    try expectRegex("> a\n> b", "/^/gm=>> ", "a\nb");
    try expectRegex("> a\nb", "/^/g=>> ", "a\nb");
    try expectRegex("x", "/a.b/s=>x", "a\nb");
    try expectRegex("a\nb", "/a.b/=>x", "a\nb");
}

test "replacements like JavaScript's" {
    try expectRegex("b-a", "/(a)(b)/=>$2-$1", "ab");
    try expectRegex("$[ab]", "/ab/=>$$[$&]", "ab");
    try expectRegex("x<x|y>y", "/-/=><$`|$'>", "x-y");
    try expectRegex("a2 $2 $0", "/(a)/=>$12 $2 $0", "a");
    try expectRegex("cats", "/(?<what>dog|cat)(?<n>s?) \\1/=>$<what>s$<none>", "cat cat");
    try expectRegex("$<x>", "/a/=>$<x>", "a");
    try expectRegex("[]b", "/(a)?b/=>[$1]b", "b");
}

test "characters of more than one byte" {
    try expectRegex("-é-ツ-", "/(?:)/g=>-", "éツ");
    try expectRegex("x", "/^.$/=>x", "ツ");
    try expectRegex("x", "/\\u30c4/=>x", "ツ");
    // \w is only ASCII in JavaScript.
    try expectRegex("éx", "/\\w/g=>x", "éa");
    try expectRegex("x", "/É/i=>x", "é");
}

const many: *const [60]u8 = &@splat('a');

test "a regex result that doesn't fit is left out" {
    try expectRegex(many, "/a/g=>bb", many);
}

test "what doesn't fit stays" {
    var buf = "aaaa\x00\x00\x00\x00".*;
    const n = apply("a=>bbbb", &buf, 4);
    try std.testing.expectEqualStrings("aaaa", buf[0..n][n - 4 ..]);
}
