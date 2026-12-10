const std = @import("std");
const lib = @import("lib/lib.zig");
const zio = @import("zio");
const Lua = lib.Lua;
const Runtime = lib.Runtime;
const route = lib.Router;
const Router = route.Router(c_int, .{ .lua = true });
const cli = lib.Util.cli;
const parse = cli.parse;
const CLI = cli.CLI;
const Config = lib.Config;
const migrate = lib.migrate;

pub fn main(init: std.process.Init) !void {
    var wbuff: [4096]u8 = undefined;
    var w_out = std.Io.File.stdout().writer(init.io, &wbuff);

    var ebuff: [4096]u8 = undefined;
    var w_err = std.Io.File.stderr().writer(init.io, &ebuff);

    const parsed = parse(&w_err.interface, &w_out.interface, init.minimal.args);
    switch (parsed.command) {
        .run => |args| return run(args),
        .routes => |args| return routes(args),
        .tests => |args| return tests(args),
        .config => |args| return config(args),
        .migrations => |args| return migrations(args),
        .help => unreachable,
    }
}

inline fn run(args: cli.RunArgs) !void {
    const config_path = args.config orelse Config.default_path;
    var conf = try Config.load(config_path, .fromRun(args));
    defer conf.deinit();

    lib.Util.ctrlC.init();

    var debug_allocator = std.heap.DebugAllocator(.{
        .enable_memory_limit = true,
    }).init;
    if (conf.memory) |memory| debug_allocator.requested_memory_limit = memory;

    defer {
        if (debug_allocator.detectLeaks() != 0) {
            std.debug.print("LEAKED MEMORY\n", .{});
        }
    }

    const alloc = debug_allocator.allocator();
    var threaded = if (conf.single_threaded) std.Io.Threaded.init_single_threaded else std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var runtime: Runtime = try .init(alloc, io, .{
        .max_read = conf.max_read,
        .lvm_opts = .{
            .vm_count = conf.lua_threads,
            .is_concurrency = !conf.single_threaded,
        },
    });
    defer runtime.deinit();

    try runtime.initVms(conf.main_file, config_path);

    try lib.Logger.init(io, .{ .level = .TRACE });
    defer lib.Logger.Instance.deinit();

    //TODO: allow timout to be configurable
    try runtime.serve(conf.address, .fromMilliseconds(500));
}

inline fn routes(args: cli.RouteArgs) !void {
    const config_path = args.config orelse Config.default_path;
    var conf = try Config.load(config_path, .fromRoute(args));
    defer conf.deinit();

    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var buff: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writer(io, &buff);
    defer writer.flush() catch {};

    var runtime: Runtime = try .init(alloc, io, .{});

    try runtime.initVms(conf.main_file, config_path);
    defer runtime.deinit();

    try writer.interface.print("{s:<10} {s}\n", .{ "METHOD", "PATH" });
    try writer.interface.print("{s}\n", .{@as([50]u8, @splat('-'))});

    runtime.router.?.print(alloc, &writer.interface);
}

inline fn tests(args: cli.TestArgs) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var runtime: Runtime = try .init(alloc, io, .{});
    defer runtime.deinit();

    //TODO: test file needs to be converted in conf
    //TODO: test not working right now
    try runtime.runTestMode(args.dir orelse "test");
}

//TODO: make config file a general setting
inline fn config(args: cli.ConfigArgs) !void {
    const config_path = args.config orelse Config.default_path;

    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var runtime: Runtime = try .init(alloc, io, .{});
    defer runtime.deinit();

    try runtime.initVms(null, config_path);
    try runtime.printConfigFile();
}

inline fn migrations(args: cli.MigrationsArgs) !void {
    const config_path = args.config orelse Config.default_path;
    var conf = try Config.load(config_path, .{});
    defer conf.deinit();

    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var buff: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writer(io, &buff);
    defer writer.flush() catch {};

    const migration_dir = std.Io.Dir.cwd().openDir(io, conf.migration_dir, .{ .iterate = true }) catch |e| switch (e) {
        error.FileNotFound => dir: {
            try std.Io.Dir.cwd().createDir(io, conf.migration_dir, .default_dir);
            break :dir try std.Io.Dir.cwd().openDir(io, conf.migration_dir, .{ .iterate = true });
        },
        else => return e,
    };
    defer migration_dir.close(io);

    switch (args.action) {
        .create => |fname| try migrate.create(io, migration_dir, conf.database, fname),
        .status => try migrate.status(io, &writer.interface, migration_dir, conf.database),
        .up_to => |version| try migrate.upTo(io, alloc, migration_dir, conf.database, version),
        .down_to => |version| try migrate.downTo(io, alloc, migration_dir, conf.database, version),
        .help => unreachable,
    }
}
