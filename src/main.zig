const std = @import("std");
const lib = @import("lib/lib.zig");
const zio = @import("zio");
const Lua = lib.Lua;
const Runtime = lib.Runtime;
const route = lib.Router;
const Router = route.Router(c_int, .{ .lua = true });
const parse = lib.Util.cli.parse;
const CLI = lib.Util.cli.CLI;
const Config = lib.Config;
const migrate = lib.migrate;

pub fn main(init: std.process.Init) !void {
    var wbuff: [4096]u8 = undefined;
    var w_out = std.Io.File.stdout().writer(init.io, &wbuff);

    var ebuff: [4096]u8 = undefined;
    var w_err = std.Io.File.stderr().writer(init.io, &ebuff);

    const cli = parse(w_err, w_out, init.minimal.args);
    switch (cli.command) {
        .run => return run(cli),
        .routes => return routes(cli),
        .tests => return tests(cli),
        .config => return config(cli),
        .migrations => return migrations(cli),
        else => @panic("Command recognized, but does not do anything.... FATAL"),
    }
}

inline fn run(args: Cli) !void {
    var conf = try Config.load(args.config, .fromArgs(args));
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

    try runtime.initVms(conf.main_file, args.config);

    try lib.Logger.init(io, .{ .level = .TRACE });
    defer lib.Logger.Instance.deinit();

    //TODO: allow timout to be configurable
    try runtime.serve(conf.address, .fromMilliseconds(500));
}

inline fn routes(args: Cli) !void {
    var conf = try Config.load(args.config, .fromArgs(args));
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

    try runtime.initVms(conf.main_file, args.config);
    defer runtime.deinit();

    try writer.interface.print("{s:<10} {s}\n", .{ "METHOD", "PATH" });
    try writer.interface.print("{s}\n", .{@as([50]u8, @splat('-'))});

    runtime.router.?.print(alloc, &writer.interface);
}

inline fn tests(cli: Cli) !void {
    var conf = try Config.load(args.config, .fromArgs(args));
    defer conf.deinit();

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
    try runtime.runTestMode("test");
}

//TODO: make config file a general setting
inline fn config(cli: Cli) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var runtime: Runtime = try .init(alloc, io, .{});
    defer runtime.deinit();

    try runtime.initVms(null, args.config);
    try runtime.printConfigFile();
}

inline fn migrations(cli: CLI) !void {
    var conf = try Config.load(cli.config, .fromArgs(cli));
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

    switch (cli.command.migrations) {
        .create => |fname| migrate.create(io, conf.migration_dir, conf.database, fname),
        .status => migrate.status(io, writer, conf.migration_dir, conf.database),
        .up => |num| migrate.up(io, alloc, conf.migration_dir, conf.database, num),
        .down => |num| migrate.down(io, alloc, conf.migration_dir, conf.database, num),
        .up_to => |version| migrate.upTo(io, alloc, conf.migration_dir, conf.database, version),
        .down_to => |version| migrate.downTo(io, alloc, conf.migration_dir, conf.database, version),
        else => unreachable,
    }
}
