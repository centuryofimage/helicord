// ClearURLs: removes tracking parameters from links in messages you send.
//
// Ported from Vencord: src/plugins/clearURLs
// (https://github.com/Vendicated/Vencord, commit 7d6d15f29979cd557232362909290060dbc22cdc).
//
// Copyright (c) 2022 Vendicated and contributors
// Original authors: adryd, thororen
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
// Not ported yet: messages you edit, and the ClearURLs project's own rules,
// which Vencord downloads when it starts. They're regexes; the list below is
// ours and shorter.

const std = @import("std");
const heli = @import("helicord");
const devs = @import("devs");

pub const plugin: heli.Plugin = .{
    .api_version = heli.api_version,
    .name = "ClearURLs",
    .description = "Automatically removes tracking elements from URLs you send",
    .authors = heli.authors(&.{ devs.adryd, devs.thororen, devs.bep }),
    .tags = heli.tags(&.{ "Privacy", "Utility" }),
    .edit_message = &editMessage,
};

const Rule = struct {
    /// A domain and everything under it; "amazon.*" for any ending. Empty for
    /// every site.
    site: []const u8 = "",
    /// Names of query parameters, separated by spaces. `*` at the end matches
    /// the rest.
    params: []const u8,
};

// Only parameters that the page works the same without.
const rules = [_]Rule{
    .{ .params = "utm_* fbclid gclid gclsrc dclid gbraid wbraid msclkid twclid ttclid yclid igshid mc_cid mc_eid mkt_tok _hsenc _hsmi __hssc __hstc __hsfp hsCtaTracking vero_id vero_conv oly_enc_id oly_anon_id _openstat wickedid ml_subscriber ml_subscriber_hash srsltid action_object_map action_type_map action_ref_map" },
    .{ .site = "youtube.com", .params = "si feature kw pp" },
    .{ .site = "youtu.be", .params = "si feature" },
    .{ .site = "spotify.com", .params = "si" },
    .{ .site = "twitter.com", .params = "s t ref_src ref_url cn cxt" },
    .{ .site = "x.com", .params = "s t ref_src ref_url cn cxt" },
    .{ .site = "instagram.com", .params = "igsh" },
    .{ .site = "facebook.com", .params = "__tn__ __xts__* __cft__* hc_ref fref mibextid" },
    .{ .site = "tiktok.com", .params = "_r _t is_copy_url is_from_webapp sender_device sender_web_id share_app_id share_link_id tt_from u_code web_id" },
    .{ .site = "reddit.com", .params = "share_id ref_source ref_campaign correlation_id $deep_link _branch_match_id rdt" },
    .{ .site = "amazon.*", .params = "pd_rd_* pf_rd_* qid sr ref ref_ sprefix crid dib dib_tag _encoding content-id linkCode linkId ascsubtag tag" },
    .{ .site = "ebay.*", .params = "_trkparms _trksid mkcid mkrid mkevt campid toolid customid amdata _from" },
    .{ .site = "aliexpress.*", .params = "spm scm pvid algo_* aff_* btsid ws_ab_test" },
    .{ .site = "google.*", .params = "ved ei sca_esv gs_lcp gs_lcrp gs_ssp sclient aqs sourceid oq uact bih biw dpr sxsrf iflsig rlz esrc cad" },
    .{ .site = "bing.com", .params = "cvid form" },
    .{ .site = "linkedin.com", .params = "trk trackingId lipi refId midToken midSig trkEmail rcm" },
    .{ .site = "twitch.tv", .params = "tt_content tt_medium" },
    .{ .site = "bilibili.com", .params = "spm_id_from from_spmid vd_source share_source share_medium share_plat share_session_id share_tag unique_k" },
    .{ .site = "netflix.com", .params = "trackId tctx trkid" },
    .{ .site = "imdb.com", .params = "ref_ pf_rd_*" },
};

fn editMessage(text: [*c]u8, len: usize, _: usize) callconv(.c) usize {
    return clean(text[0..len]);
}

/// Cleans every link, moving what follows it up. Returns the new length.
fn clean(text: []u8) usize {
    var from: usize = 0;
    var to: usize = 0;
    while (nextLink(text, from)) |link| {
        to = move(text, to, from, link[0]);
        to = cleanLink(text, to, link[0], link[1]);
        from = link[1];
    }
    return move(text, to, from, text.len);
}

fn move(text: []u8, to: usize, from: usize, end: usize) usize {
    if (to != from) std.mem.copyForwards(u8, text[to..][0 .. end - from], text[from..end]);
    return to + end - from;
}

/// Where the next link starts and ends. Punctuation at its end belongs to the
/// sentence, as in Vencord and Discord itself.
fn nextLink(text: []const u8, from: usize) ?[2]usize {
    var at = from;
    while (std.mem.indexOfPos(u8, text, at, "http")) |start| {
        const rest = text[start..];
        const scheme: usize = if (std.mem.startsWith(u8, rest, "https://")) 8 else if (std.mem.startsWith(u8, rest, "http://")) 7 else {
            at = start + 4;
            continue;
        };
        var end = std.mem.indexOfAnyPos(u8, text, start, " \t\r\n<") orelse text.len;
        while (end > start + scheme and std.mem.indexOfScalar(u8, ".,:;\"'>)|]", text[end - 1]) != null) end -= 1;
        return .{ start, end };
    }
    return null;
}

/// Writes text[start..end] without its tracking parameters at `out`, which is
/// at or before `start`. Returns where it ended.
fn cleanLink(text: []u8, out: usize, start: usize, end: usize) usize {
    const link = text[start..end];
    const fragment = start + (std.mem.indexOfScalar(u8, link, '#') orelse link.len);
    const query = start + (std.mem.indexOfScalar(u8, text[start..fragment], '?') orelse return move(text, out, start, end));
    // The site is read from where the link was moved to: moving it may have
    // written over where it was.
    var to = move(text, out, start, query);
    const site = host(text[out..to]);

    var first = true;
    var at = query + 1;
    while (at <= fragment) {
        const stop = std.mem.indexOfScalarPos(u8, text[0..fragment], at, '&') orelse fragment;
        const name = text[at .. std.mem.indexOfScalarPos(u8, text[0..stop], at, '=') orelse stop];
        if (!tracks(site, name)) {
            text[to] = if (first) '?' else '&';
            first = false;
            to = move(text, to + 1, at, stop);
        }
        at = stop + 1;
    }
    return move(text, to, fragment, end);
}

/// "www.example.com" of "https://user@www.example.com:80/path".
fn host(link: []const u8) []const u8 {
    const from = (std.mem.indexOf(u8, link, "://") orelse return "") + 3;
    var h = link[from .. std.mem.indexOfScalarPos(u8, link, from, '/') orelse link.len];
    if (std.mem.lastIndexOfScalar(u8, h, '@')) |at| h = h[at + 1 ..];
    return h[0 .. std.mem.indexOfScalar(u8, h, ':') orelse h.len];
}

fn tracks(site: []const u8, name: []const u8) bool {
    if (name.len == 0) return false;
    for (rules) |r| {
        if (!onSite(r.site, site)) continue;
        var it = std.mem.tokenizeScalar(u8, r.params, ' ');
        while (it.next()) |p| {
            if (std.mem.endsWith(u8, p, "*")) {
                if (std.mem.startsWith(u8, name, p[0 .. p.len - 1])) return true;
            } else if (std.mem.eql(u8, p, name)) return true;
        }
    }
    return false;
}

fn onSite(want: []const u8, have: []const u8) bool {
    if (want.len == 0) return true;
    if (std.mem.endsWith(u8, want, ".*")) {
        // amazon.com, www.amazon.co.uk: the name, then one or two endings.
        const name = want[0 .. want.len - 2];
        var labels = std.mem.splitBackwardsScalar(u8, have, '.');
        _ = labels.next();
        for (0..2) |_| if (std.ascii.eqlIgnoreCase(labels.next() orelse return false, name)) return true;
        return false;
    }
    if (!std.ascii.endsWithIgnoreCase(have, want)) return false;
    return have.len == want.len or have[have.len - want.len - 1] == '.';
}

fn expectClean(want: []const u8, message: []const u8) !void {
    var buf: [512]u8 = undefined;
    @memcpy(buf[0..message.len], message);
    try std.testing.expectEqualStrings(want, buf[0..clean(buf[0..message.len])]);
}

test "tracking goes, the rest stays" {
    try expectClean("https://youtu.be/abc?t=42", "https://youtu.be/abc?si=xyz&t=42");
    try expectClean("https://youtu.be/abc", "https://youtu.be/abc?si=xyz");
    try expectClean("https://www.youtube.com/watch?v=abc&t=1", "https://www.youtube.com/watch?v=abc&feature=share&t=1");
    try expectClean("https://example.com/?a=1#frag", "https://example.com/?utm_source=x&a=1&utm_medium=y#frag");
    try expectClean("https://example.com/#frag", "https://example.com/?fbclid=1#frag");
    try expectClean("https://www.amazon.co.uk/dp/B0?th=1", "https://www.amazon.co.uk/dp/B0?pd_rd_w=1&th=1&tag=me-20");
}

test "links inside messages" {
    try expectClean("look (https://x.com/a/status/1), and https://youtu.be/b?t=3!", "look (https://x.com/a/status/1?s=20), and https://youtu.be/b?si=1&t=3!");
    try expectClean("<https://open.spotify.com/track/1> \u{e9}\u{1f600}", "<https://open.spotify.com/track/1?si=2> \u{e9}\u{1f600}");
    try expectClean("http https:// httpx ?si=1", "http https:// httpx ?si=1");
}

test "links that aren't ours to change" {
    // Not those sites, however much they look like them.
    for ([_][]const u8{
        "https://notyoutube.com/?si=1",
        "https://youtube.com.example.org/?si=1",
        "https://amazon.shop.example.org/?tag=1",
        "https://youtube.com@example.org/?si=1",
        "https://example.com/?a&&b=&=c",
        "https://example.com/?",
        "https://example.com/#/page?si=1&utm_source=2",
    }) |s| try expectClean(s, s);
}
