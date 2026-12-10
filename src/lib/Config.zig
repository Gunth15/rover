const std = @import("std");
const Io = std.Io;
const lib = @import("lib.zig");
const Lua = lib.Lua;
const cli = lib.Util.cli;

const Config = @This();

pub const default_path: [:0]const u8 = "config.lua";

arena: std.heap.ArenaAllocator,
address: std.Io.net.IpAddress,
memory: ?usize,
max_read: usize,
main_file: [:0]const u8,
single_threaded: bool,
lua_threads: usize,
migration_dir: [:0]const u8,
database: [:0]const u8,

pub const Error = error{
    InvalidAddress,
    WrongType,
    OutOfRange,
    LuaError,
} || std.mem.Allocator.Error;

// ---- A single source of settings ------------------------------------------
pub const Partial = struct {
    address: ?std.Io.net.IpAddress = null,
    memory: ?usize = null,
    max_read: ?usize = null,
    main_file: ?[:0]const u8 = null,
    single_threaded: ?bool = null,
    lua_threads: ?usize = null,
    migration_dir: ?[:0]const u8 = null,
    database: ?[:0]const u8 = null,

    pub inline fn merge(base: Partial, over: Partial) Partial {
        var out = base;
        inline for (@typeInfo(Partial).@"struct".field_names) |name| {
            if (@field(over, name)) |v| @field(out, name) = v;
        }
        return out;
    }

    /// Build CLI overrides for `rover run`. Fields the user did not pass stay
    /// null so the corresponding config.lua value is preserved.
    pub inline fn fromRun(args: cli.RunArgs) Partial {
        return .{
            .address = args.addr,
            .memory = args.memory,
            .max_read = args.read,
            .main_file = args.file,
            .single_threaded = args.single_threaded,
            .lua_threads = args.lua_threads,
        };
    }

    pub inline fn fromRoute(args: cli.RouteArgs) Partial {
        return .{ .main_file = args.file };
    }

    pub inline fn fromLua(io: std.Io, alloc: std.mem.Allocator, file_path: [:0]const u8) Error!Partial {
        const f = Io.Dir.cwd().openFile(io, file_path, .{ .path_only = true }) catch return .{};
        f.close(io);

        var lua = Lua.init(.{ .allocator = &alloc }) catch return error.LuaError;
        defer lua.deinit();

        lua.doFile(file_path) catch {
            const msg = lua.to(Lua.String, -1) catch "unknown error";
            std.log.err("Error loading config file {s}: {s}", .{ file_path, msg });
            return error.LuaError;
        };

        var p: Partial = .{};

        if (try readGlobal(&lua, Lua.String, "ADDRESS", .string)) |s| {
            p.address = std.Io.net.IpAddress.parseLiteral(s) catch return error.InvalidAddress;
        }
        if (try readGlobal(&lua, Lua.Integer, "MEMORY", .number)) |n| {
            p.memory = std.math.cast(usize, n) orelse return error.OutOfRange;
        }
        if (try readGlobal(&lua, Lua.Integer, "MAX_READ", .number)) |n| {
            p.max_read = std.math.cast(usize, n) orelse return error.OutOfRange;
        }
        if (try readGlobal(&lua, Lua.String, "MAIN_FILE", .string)) |s| {
            // Copy out of Lua-owned memory before lua.deinit().
            p.main_file = try alloc.dupeSentinel(u8, s, 0);
        }
        if (try readGlobal(&lua, Lua.Bool, "SINGLE_THREADED", .bool)) |b| {
            p.single_threaded = b;
        }
        if (try readGlobal(&lua, Lua.Integer, "LUA_THREADS", .number)) |n| {
            p.lua_threads = std.math.cast(usize, n) orelse return error.OutOfRange;
        }
        if (try readGlobal(&lua, Lua.String, "MIGRATIONS", .string)) |s| {
            p.migration_dir = try alloc.dupeSentinel(u8, s, 0);
        }
        if (try readGlobal(&lua, Lua.String, "DATABASE", .string)) |s| {
            p.database = try alloc.dupeSentinel(u8, s, 0);
        }
        return p;
    }
};

inline fn readGlobal(lua: *Lua, comptime T: type, name: [:0]const u8, expected: Lua.LuaType) Error!?T {
    const tag = lua.getGlobal(name);
    defer lua.pop(1);
    if (tag == .nil) return null;
    if (tag != expected) {
        std.log.err("Config value {s} has the wrong type", .{name});
        return error.WrongType;
    }
    return lua.to(T, -1) catch error.WrongType;
}

inline fn defaults() Partial {
    return .{
        .address = std.Io.net.IpAddress.parse("127.0.0.1", 8080) catch unreachable,
        .memory = null,
        .max_read = 4096,
        .main_file = "main.lua",
        .single_threaded = false,
        .lua_threads = std.Thread.getCpuCount() catch 1,
        .migration_dir = "migrations",
        .database = "database.db",
    };
}

pub fn load(
    config_path: [:0]const u8,
    cli_partial: Partial,
) Error!Config {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    errdefer arena.deinit();
    const a = arena.allocator();

    var threaded = std.Io.Threaded.init_single_threaded;
    defer threaded.deinit();
    const io = threaded.io();

    const lua_partial = try Partial.fromLua(io, a, config_path);
    const merged = defaults().merge(lua_partial).merge(cli_partial);

    return .{
        .arena = arena,
        .address = merged.address.?,
        .memory = merged.memory,
        .max_read = merged.max_read.?,
        .main_file = try a.dupeSentinel(u8, merged.main_file.?, 0),
        .single_threaded = merged.single_threaded.?,
        .lua_threads = if (merged.single_threaded.?) 1 else merged.lua_threads.?,
        .migration_dir = try a.dupeSentinel(u8, merged.migration_dir.?, 0),
        .database = try a.dupeSentinel(u8, merged.database.?, 0),
    };
}

pub fn deinit(config: *Config) void {
    config.arena.deinit();
}

test "CLI omissions leave config file values intact" {
    const lua: Partial = .{
        .max_read = 1024,
        .single_threaded = true,
        .main_file = "lua-main.lua",
    };
    const merged = defaults().merge(lua).merge(Partial.fromRun(.{}));

    try std.testing.expectEqual(@as(usize, 1024), merged.max_read.?);
    try std.testing.expectEqual(true, merged.single_threaded.?);
    try std.testing.expectEqualStrings("lua-main.lua", merged.main_file.?);
}

test "explicit CLI values override config file values" {
    const lua: Partial = .{
        .max_read = 1024,
        .single_threaded = true,
    };
    const merged = defaults().merge(lua).merge(Partial.fromRun(.{
        .read = 2048,
        .single_threaded = false,
    }));

    try std.testing.expectEqual(@as(usize, 2048), merged.max_read.?);
    try std.testing.expectEqual(false, merged.single_threaded.?);
}

test "missing config file leaves defaults intact" {
    var config = try Config.load("this-file-does-not-exist.lua", .{});
    defer config.deinit();

    try std.testing.expectEqual(@as(usize, 4096), config.max_read);
    try std.testing.expectEqualStrings("main.lua", config.main_file);
    try std.testing.expectEqual(false, config.single_threaded);
}
