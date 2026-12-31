//! The benchmarks: the comptime matcher and the runtime automaton over a
//! generated dictionary and two generated haystacks.
//!
//! The dictionary is 1,000 random words of 4 to 10 lowercase letters. The
//! dense haystack is 64 KiB of those words separated by spaces. The miss
//! haystack is 64 KiB of bytes outside the pattern alphabet, so every byte
//! takes the no-class path. The numbers are local, not claims.

const std = @import("std");

const ac = @import("aho-corasick");
const testingx = @import("testingx");

const words = 1000;
const max_word_len = 10;
const text_len = 64 * 1024;

const Bank = struct {
    bytes: [words][max_word_len]u8,
    lengths: [words]u8,
};

const bank = blk: {
    @setEvalBranchQuota(1_000_000);
    var out: Bank = undefined;
    var state: u64 = 0x9e3779b97f4a7c15;
    for (0..words) |i| {
        state = state *% 6364136223846793005 +% 1442695040888963407;
        const len: u8 = @intCast(4 + (state >> 33) % 7);
        out.lengths[i] = len;
        for (0..len) |j| {
            state = state *% 6364136223846793005 +% 1442695040888963407;
            out.bytes[i][j] = 'a' + @as(u8, @intCast((state >> 33) % 26));
        }
    }
    break :blk out;
};

const patterns = blk: {
    var out: [words][]const u8 = undefined;
    for (0..words) |i| out[i] = bank.bytes[i][0..bank.lengths[i]];
    break :blk out;
};

const dense_text = blk: {
    @setEvalBranchQuota(1_000_000);
    var out: [text_len]u8 = undefined;
    var at: usize = 0;
    var i: usize = 0;
    while (at + max_word_len + 1 <= text_len) : (i += 1) {
        const word = patterns[i % words];
        @memcpy(out[at..][0..word.len], word);
        at += word.len;
        out[at] = ' ';
        at += 1;
    }
    @memset(out[at..], ' ');
    break :blk out;
};

const miss_text = blk: {
    @setEvalBranchQuota(1_000_000);
    var out: [text_len]u8 = undefined;
    const alphabet = "0123456789 .,:;-_/";
    var state: u64 = 0x243f6a8885a308d3;
    for (&out) |*byte| {
        state = state *% 6364136223846793005 +% 1442695040888963407;
        byte.* = alphabet[(state >> 33) % alphabet.len];
    }
    break :blk out;
};

const small_patterns = [_][]const u8{ "she", "he", "hers" };
const small_text = blk: {
    @setEvalBranchQuota(1_000_000);
    var out: ["ushers ".len * 4096]u8 = undefined;
    for (0..4096) |i| @memcpy(out[i * 7 ..][0..7], "ushers ");
    break :blk out;
};

const Matcher = ac.Matcher(&patterns, .{});
const FirstMatcher = ac.Matcher(&patterns, .{ .match_kind = .leftmost_first });
const Overlap = ac.Matcher(&small_patterns, .{});

const prefilter_text_len = 100 * 1024;
const prefilter_miss: [prefilter_text_len]u8 = @splat('_');
const one_patterns = &.{"temp"};
const three_patterns = &.{ "temp", "pg_advisory_lock", "set_config" };
const five_patterns = &.{ "alpha", "beta", "gamma", "delta", "epsilon" };
const eight_patterns = &.{
    "alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta",
};
const kiba_patterns = &.{
    "temp", "temporary", "pg_advisory_lock", "pg_try_advisory_lock", "set_config",
};

const PrefilterSet = struct {
    name: []const u8,
    patterns: []const []const u8,
    case_insensitive: bool = false,
    adverse: bool = false,
    prose: bool = false,
};

const prefilter_sets = [_]PrefilterSet{
    .{ .name = "One", .patterns = one_patterns, .adverse = true },
    .{ .name = "OneCi", .patterns = one_patterns, .case_insensitive = true },
    .{ .name = "Three", .patterns = three_patterns, .adverse = true },
    .{ .name = "ThreeCi", .patterns = three_patterns, .case_insensitive = true },
    .{ .name = "Five", .patterns = five_patterns, .adverse = true },
    .{ .name = "FiveCi", .patterns = five_patterns, .case_insensitive = true },
    .{ .name = "Eight", .patterns = eight_patterns, .adverse = true },
    .{ .name = "EightCi", .patterns = eight_patterns, .case_insensitive = true },
    .{
        .name = "Kiba",
        .patterns = kiba_patterns,
        .case_insensitive = true,
        .adverse = true,
        .prose = true,
    },
};

const PrefilterWorkload = enum { miss, frequent, near3, near1, prose };

const BenchText = struct {
    bytes: []const u8,
    storage: ?[]u8 = null,

    fn deinit(self: BenchText) void {
        if (self.storage) |bytes| std.heap.page_allocator.free(bytes);
    }
};

noinline fn initPrefilterText(
    set: PrefilterSet,
    workload: PrefilterWorkload,
    len: usize,
) !BenchText {
    if (workload == .miss) return .{ .bytes = prefilter_miss[0..len] };

    const bytes = try std.heap.page_allocator.alloc(u8, len);
    if (workload == .prose) {
        const sentence =
            "SELECT tem, pg_advisory_loc, set_conf FROM tenant_settings " ++
            "WHERE pg_try_advisory_loc AND status = 'stored'; ";
        for (bytes, 0..) |*byte, i| byte.* = sentence[i % sentence.len];
        return .{ .bytes = bytes, .storage = bytes };
    }

    var at: usize = 0;
    var id: usize = 0;
    while (at < bytes.len) : (id += 1) {
        const pattern = set.patterns[id % set.patterns.len];
        const prefix_len = switch (workload) {
            .frequent => pattern.len,
            .near3 => @min(3, pattern.len - 1),
            .near1 => 1,
            else => unreachable,
        };
        for (pattern[0..prefix_len]) |byte| {
            if (at == bytes.len) break;
            bytes[at] = if (workload == .frequent and set.case_insensitive and id % 2 == 1)
                std.ascii.toUpper(byte)
            else
                byte;
            at += 1;
        }
        if (workload != .frequent and at < bytes.len) {
            bytes[at] = 'X';
            at += 1;
        }
        if (at < bytes.len) {
            bytes[at] = ' ';
            at += 1;
        }
    }
    return .{ .bytes = bytes, .storage = bytes };
}

fn sizeName(comptime len: usize) []const u8 {
    return switch (len) {
        50 => "50",
        1024 => "1K",
        102400 => "100K",
        else => @compileError("unknown prefilter benchmark size"),
    };
}

fn comptimeFindBenchmark(
    comptime M: type,
    comptime text: []const u8,
) fn (*testingx.B) anyerror!void {
    return struct {
        fn run(b: *testingx.B) !void {
            try findBytes(M.find, text, b);
        }
    }.run;
}

fn automatonBenchmark(
    comptime set: PrefilterSet,
    comptime workload: PrefilterWorkload,
    comptime len: usize,
    comptime enabled: bool,
) fn (*testingx.B) anyerror!void {
    return struct {
        fn run(b: *testingx.B) !void {
            var automaton = try initPrefilterAutomaton(
                set.patterns,
                set.case_insensitive,
                enabled,
            );
            defer automaton.deinit();
            const text = try initPrefilterText(set, workload, len);
            defer text.deinit();
            if (workload == .frequent) {
                try findPrefilterIterBytes(&automaton, text.bytes, b);
            } else {
                try findPrefilterBytes(&automaton, text.bytes, b);
            }
        }
    }.run;
}

noinline fn findPrefilterIterBytes(
    automaton: *const ac.Automaton,
    text: []const u8,
    b: *testingx.B,
) !void {
    const hidden = b.blackBox(text);
    b.setBytes(@intCast(text.len));
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        var iter = automaton.findIter(hidden);
        while (iter.next()) |m| sink +%= m.end - m.start;
    }
}

noinline fn initPrefilterAutomaton(
    needle_patterns: []const []const u8,
    case_insensitive: bool,
    enabled: bool,
) !ac.Automaton {
    return .init(std.heap.page_allocator, needle_patterns, .{
        .ascii_case_insensitive = case_insensitive,
        .prefilter = enabled,
    });
}

// All generated rows share this body. The automaton is built before the timed
// loop, and ON/OFF use identical runtime table layouts.
noinline fn findPrefilterBytes(
    automaton: *const ac.Automaton,
    text: []const u8,
    b: *testingx.B,
) !void {
    const hidden = b.blackBox(text);
    b.setBytes(@intCast(text.len));
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        sink += @intFromBool(automaton.find(hidden) != null);
    }
}

fn addFindBenchmark(
    b: *testingx.B,
    comptime name: []const u8,
    comptime set: PrefilterSet,
    comptime workload: PrefilterWorkload,
    comptime len: usize,
    comptime enabled: bool,
) !void {
    try b.add(name, automatonBenchmark(set, workload, len, enabled));
}

fn addFindPair(
    b: *testingx.B,
    comptime name: []const u8,
    comptime set: PrefilterSet,
    comptime workload: PrefilterWorkload,
    comptime len: usize,
) !void {
    try addFindBenchmark(b, name ++ "On", set, workload, len, true);
    try addFindBenchmark(b, name ++ "Off", set, workload, len, false);
}

/// Register the prefilter matrix programmatically. Each configuration still
/// appears as an explicit testingx row, but the wrappers share one definition.
pub fn addPrefilterBenchmarks(b: *testingx.B) !void {
    inline for (prefilter_sets) |set| {
        const On = ac.Matcher(set.patterns, .{
            .ascii_case_insensitive = set.case_insensitive,
        });
        const Off = ac.Matcher(set.patterns, .{
            .ascii_case_insensitive = set.case_insensitive,
            .prefilter = false,
        });
        inline for (.{ 50, 1024, 102400 }) |len| {
            const size = comptime sizeName(len);
            try b.add(
                "Prefilter" ++ set.name ++ size,
                comptimeFindBenchmark(On, prefilter_miss[0..len]),
            );
            try b.add(
                "Prefilter" ++ set.name ++ size ++ "Off",
                comptimeFindBenchmark(Off, prefilter_miss[0..len]),
            );
            if (set.adverse) {
                const prefix = "Prefilter" ++ set.name;
                try addFindPair(b, prefix ++ "Frequent" ++ size, set, .frequent, len);
                try addFindPair(b, prefix ++ "Near3" ++ size, set, .near3, len);
                try addFindPair(b, prefix ++ "Near1" ++ size, set, .near1, len);
            }
            if (set.prose) {
                try addFindPair(b, "PrefilterKibaProse" ++ size, set, .prose, len);
            }
        }
    }
}

fn findBytes(
    comptime find: fn ([]const u8) ?ac.Match,
    text: []const u8,
    b: *testingx.B,
) !void {
    const hidden = b.blackBox(text);
    b.setBytes(@intCast(text.len));
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        sink += @intFromBool(find(hidden) != null);
    }
}

fn isMatchBytes(
    comptime check: fn ([]const u8) bool,
    text: []const u8,
    b: *testingx.B,
) !void {
    const hidden = b.blackBox(text);
    b.setBytes(@intCast(text.len));
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        sink += @intFromBool(check(hidden));
    }
}

pub fn benchmarkByteSum(b: *testingx.B) !void {
    const hidden = b.blackBox(&miss_text);
    b.setBytes(miss_text.len);
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        for (hidden) |byte| sink +%= byte;
    }
}

pub fn benchmarkNextStateMiss(b: *testingx.B) !void {
    const hidden = b.blackBox(&miss_text);
    b.setBytes(miss_text.len);
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        var state: Matcher.State = 0;
        for (hidden) |byte| state = Matcher.nextState(state, byte);
        sink +%= @as(usize, state);
    }
}

pub fn benchmarkComptimeFindMiss(b: *testingx.B) !void {
    try findBytes(Matcher.find, &miss_text, b);
}

pub fn benchmarkComptimeIsMatchMiss(b: *testingx.B) !void {
    try isMatchBytes(Matcher.isMatch, &miss_text, b);
}

pub fn benchmarkComptimeFindIterDense(b: *testingx.B) !void {
    const hidden = b.blackBox(&dense_text);
    b.setBytes(dense_text.len);
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        var iter = Matcher.findIter(hidden);
        while (iter.next()) |m| sink +%= m.end - m.start;
    }
}

pub fn benchmarkLeftmostFindIterDense(b: *testingx.B) !void {
    const hidden = b.blackBox(&dense_text);
    b.setBytes(dense_text.len);
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        var iter = FirstMatcher.findIter(hidden);
        while (iter.next()) |m| sink +%= m.end - m.start;
    }
}

pub fn benchmarkRuntimeFindIterDense(b: *testingx.B) !void {
    var automaton: ac.Automaton = try .init(std.heap.page_allocator, &patterns, .{});
    defer automaton.deinit();

    const hidden = b.blackBox(&dense_text);
    b.setBytes(dense_text.len);
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        var iter = automaton.findIter(hidden);
        while (iter.next()) |m| sink +%= m.end - m.start;
    }
}

pub fn benchmarkRuntimeFindMiss(b: *testingx.B) !void {
    var automaton: ac.Automaton = try .init(std.heap.page_allocator, &patterns, .{});
    defer automaton.deinit();

    const hidden = b.blackBox(&miss_text);
    b.setBytes(miss_text.len);
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        sink += @intFromBool(automaton.find(hidden) != null);
    }
}

pub fn benchmarkAutomatonBuild(b: *testingx.B) !void {
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        var automaton: ac.Automaton = try .init(std.heap.page_allocator, &patterns, .{});
        sink +%= automaton.stateCount();
        automaton.deinit();
    }
}

pub fn benchmarkDfaBuild(b: *testingx.B) !void {
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        var dfa: ac.Dfa = try .init(std.heap.page_allocator, &patterns, .{});
        sink +%= dfa.stateCount();
        dfa.deinit();
    }
}

pub fn benchmarkDfaFindIterDense(b: *testingx.B) !void {
    var dfa: ac.Dfa = try .init(std.heap.page_allocator, &patterns, .{});
    defer dfa.deinit();

    const hidden = b.blackBox(&dense_text);
    b.setBytes(dense_text.len);
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        var iter = dfa.findIter(hidden);
        while (iter.next()) |m| sink +%= m.end - m.start;
    }
}

pub fn benchmarkDfaFindMiss(b: *testingx.B) !void {
    var dfa: ac.Dfa = try .init(std.heap.page_allocator, &patterns, .{});
    defer dfa.deinit();

    const hidden = b.blackBox(&miss_text);
    b.setBytes(miss_text.len);
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        sink += @intFromBool(dfa.find(hidden) != null);
    }
}

pub fn benchmarkOverlappingSmall(b: *testingx.B) !void {
    const hidden = b.blackBox(&small_text);
    b.setBytes(small_text.len);
    b.reportCounters();
    var sink: usize = 0;
    defer b.keepAlive(sink);
    while (try b.loop()) {
        var iter = Overlap.findOverlappingIter(hidden);
        while (iter.next()) |m| sink +%= m.end - m.start;
    }
}
