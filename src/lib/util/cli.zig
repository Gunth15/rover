const std = @import("std");
const HELP =
    \\Rover 0.0.1
    \\Cameron W.
    \\
    \\Usage: rover <command> [options]
    \\
    \\Commands:
    \\  run                 Runs a Rover program(defaults to main.lua)
    \\  help                Show all commands
    \\  routes              Displays all routes
    \\  tests               Runs test out of the test directory(defaults to ./test)
    \\  config              Print the current configuration
    \\  migrations          Migrations hub
;
const HELPRUN =
    \\Rover 0.0.1
    \\Cameron W.
    \\
    \\Usage:
    \\  rover run [options]
    \\
    \\Options:
    \\  -f, --file <path>         Lua script entry point
    \\  -m, --memory <bytes>      Limits memory allocations made by the entire process.
    \\  -c, --config <path>       Specify config file
    \\  -r, --read <bytes>        Max read buffer per connection (rounded to power of two)
    \\  -a, --addr <addr:port>    Address to bind (e.g. 127.0.0.1:8080)
    \\  -s, --single_threaded     Runs server in single threaded mode
    \\  -l, --lua_threads         Number of threads dedicated to lua workers
    \\  -h, --help                Show this help message
    \\
;
const HELPROUTES =
    \\Rover 0.0.1
    \\Cameron W.
    \\
    \\Usage:
    \\  rover routes [options]
    \\
    \\Options:
    \\  -f, --file <path>         Lua script to execute
    \\  -h, --help                Show this help message
    \\
;

const HELPTEST =
    \\Rover 0.0.1
    \\Cameron W.
    \\
    \\Usage:
    \\  rover tests [options]
    \\
    \\Options:
    \\  -d, --dir <dir>         Directory to look for test
    \\  -h, --help              Show this help message
    \\
;
const HELPCONFIG =
    \\Rover 0.0.1
    \\Cameron W.
    \\
    \\Usage:
    \\  rover config 
    \\
    \\Options:
    \\  -c, --config <path>       Specify config file
;
const HELPMIGRATIONS =
    \\Rover 0.0.1
    \\Cameron W.
    \\
    \\Usage:
    \\  rover migrations <sub-command> 
    \\
    \\Sub Commands:
    \\  create <filename>                Create a new migration
    \\  up      [<number-to-apply]       Apllies specified number of updates or all if no number is given.
    \\  down    [number-to-apply]        Rollbacks specified number of times or to zero if no argument is given.
    \\  up-to   <version>                Upgrades database to given version
    \\  down-to <version>                Downgrades database to given version
    \\  status                           Print status of all migrations
    \\  version                          Print current database version
    \\  help                             Print this help message
;

pub fn parse(w_err: *std.Io.Writer, w_out: *std.Io.Writer, args: std.process.Args) CLI {
    var cli: CLI = .{};

    var iter = args.iterate();
    _ = iter.next();
    const command = iter.next() orelse return args;
    if (std.mem.eql(u8, "help", command)) {
        cli.command = .help;
    } else if (std.mem.eql(u8, "run", command)) {
        cli.command = .{ .run = .{} };
    } else if (std.mem.eql(u8, "routes", command)) {
        cli.command = .{ .routes = .{} };
    } else if (std.mem.eql(u8, "tests", command)) {
        cli.command = .{ .tests = .{} };
    } else if (std.mem.eql(u8, "config", command)) {
        cli.command = .{ .config = .{} };
    } else if (std.mem.eql(u8, "migrations", command)) {
        cli.command = .{ .migrations = .{} };
    } else exitError(w_err, HELP, "Invalid command: {s}", .{command orelse "NULL"});

    cli.parseFlags(w_err, w_out, iter);

    return cli;
}

pub const CLI = struct {
    command: union(enum) {
        run: RunArgs,
        routes: RouteArgs,
        tests: TestArgs,
        config: ConfigArgs,
        migrations: MigrationArgs,
        help,
    } = .help,
    inline fn parseFlags(cli: *CLI, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        switch (cli.command) {
            .run => |args| args.parseFlags(w_err, w_out, iter),
            .routes => |args| args.parseFlags(w_err, w_out, iter),
            .tests => |args| args.parseFlags(w_err, w_out, iter),
            .config => |args| args.parseFlags(w_err, w_out, iter),
            .migrations => |args| args.parseFlags(w_err, w_out, iter),
            .help => exitHelp(w_out, HELP),
        }
    }
};

const RunArgs = struct {
    file: ?[:0]const u8 = null,
    memory: ?usize = null,
    config: ?[:0]const u8 = null,
    read: ?usize = null,
    addr: ?std.Io.net.IpAddress = null,
    single_threaded: bool = false,
    lua_threads: ?usize = null,
    inline fn parseFlags(args: *RunArgs, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        while (iter.next()) |arg| {
            const flag = std.mem.sliceTo(arg, 0);
            if (isarg(flag, "f", "file")) {
                args.file = iter.next() orelse args.err(w_err, "File name expected", .{});
            } else if (isarg(flag, "c", "config")) {
                args.config = iter.next() orelse exitError(w_err, HELPRUN, "No config file specified", .{});
            } else if (isarg(flag, "m", "memory")) {
                const maybe_value = iter.next();
                args.memory = parseInt(maybe_value) catch args.err(w_err, "Invalid argument for memory: {s}", .{maybe_value orelse "NULL"});
            } else if (isarg(flag, "r", "read")) {
                const maybe_value = iter.next();
                args.read = parseInt(maybe_value) catch args.err(w_err, "Invalid argument for read buffer size: {s}", .{maybe_value orelse "NULL"});
            } else if (isarg(flag, "a", "addr")) {
                const maybe_addr = iter.next();
                args.addr = parseIP(maybe_addr) catch args.err(w_err, "Unable to parse ip: {s}", .{maybe_addr orelse "NULL"});
            } else if (isarg(flag, "h", "help")) {
                return exitHelp(w_out, HELPRUN);
            } else if (isarg(flag, "s", "single_threaded")) {
                args.single_threaded = true;
            } else if (isarg(flag, "l", "lua_threads")) {
                const maybe_thread_count = iter.next();
                args.lua_threads = parseInt(maybe_thread_count) catch args.err(w_err, "Invalid argument for thread_count: {s}", .{maybe_thread_count orelse "NULL"});
            } else args.err(w_err, "Invalid flag: {s}", .{flag});
        }
    }
    inline fn err(_: *RunArgs, w_err: *std.Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
        exitError(w_err, HELPRUN, fmt, args);
    }
};
const TestArgs = struct {
    dir: ?[:0]const u8 = null,
    inline fn parseFlags(args: *TestArgs, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        while (iter.next()) |arg| {
            const flag = std.mem.sliceTo(arg, 0);
            if (isarg(flag, "f", "file")) {
                args.file = iter.next() orelse args.err(w_err, "File name expected", .{});
            } else if (isarg(flag, "h", "help")) {
                return exitHelp(w_out, HELPTEST);
            } else args.err(w_err, "Invalid flag: {s}", .{flag});
        }
    }
    inline fn err(_: *TestArgs, w_err: *std.Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
        exitError(w_err, HELPTEST, fmt, args);
    }
};
const RouteArgs = struct {
    file: ?[:0]const u8 = null,
    inline fn parseFlags(args: *RouteArgs, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        while (iter.next()) |arg| {
            const flag = std.mem.sliceTo(arg, 0);
            if (isarg(flag, "f", "file")) {
                args.file = iter.next() orelse args.err(w_err, "File name expected", .{});
            } else if (isarg(flag, "h", "help")) {
                return exitHelp(w_out, HELPROUTES);
            } else args.err(w_err, "Invalid flag: {s}", .{flag});
        }
    }
    inline fn err(_: *RouteArgs, w_err: *std.Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
        exitError(w_err, HELPROUTES, fmt, args);
    }
};
const ConfigArgs = struct {
    config: ?[:0]const u8 = null,
    inline fn parseFlags(args: *ConfigArgs, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        while (iter.next()) |arg| {
            const flag = std.mem.sliceTo(arg, 0);
            if (isarg(flag, "c", "config")) {
                args.config = iter.next() orelse args.err(w_err, "Config file not specified", .{});
            } else if (isarg(flag, "h", "help")) {
                return exitHelp(w_out, HELPCONFIG);
            } else args.err(w_err, "Invalid flag: {s}", .{flag});
        }
    }
    inline fn err(_: *ConfigArgs, w_err: *std.Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
        exitError(w_err, HELPCONFIG, fmt, args);
    }
};

const MigrationArgs = union(enum) {
    create: [:0]const u8,
    up: usize,
    down: usize,
    up_to: usize,
    down_to: usize,
    status,
    help,
    inline fn parseFlags(args: *MigrationArgs, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        const command = iter.next() orelse args.err(w_err, "Expected a command", .{});
        if (std.mem.eql(u8, "create", command)) {
            const migration_name = iter.next();
            args = .{ .create = migration_name };
        } else if (std.mem.eql(u8, "up", command)) {
            const number = number: {
                const maybe_number = iter.next() or break :number std.math.maxInt(usize);
                break :number parseInt(maybe_number) catch args.err(w_err, "Invalid number up: {s}", .{maybe_number.?});
            };
            args = .{ .up = number };
        } else if (std.mem.eql(u8, "down", command)) {
            const number = number: {
                const maybe_number = iter.next() or break :number std.math.maxInt(usize);
                break :number parseInt(maybe_number) catch args.err(w_err, "Invalid number down: {s}", .{maybe_number.?});
            };
            args = .{ .down = number };
        } else if (std.mem.eql(u8, "up_to", command)) {} else if (std.mem.eql(u8, "down_to", command)) {
            const number = number: {
                const maybe_number = iter.next() or break :number std.math.maxInt(usize);
                break :number parseInt(maybe_number) catch args.err(w_err, "Invalid number down: {s}", .{maybe_number.?});
            };
            args = .{ .up_to = number };
        } else if (std.mem.eql(u8, "status", command)) {
            args = .{.status};
        } else if (std.mem.eql(u8, "help", command)) exitHelp(w_out, HELPMIGRATIONS)
        //
        else args.err(w_err, "Invalid command: {s}", .{command});
    }
    inline fn err(_: *MigrationArgs, w_err: *std.Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
        exitError(w_err, HELPMIGRATIONS, fmt, args);
    }
};

inline fn isarg(comptime flag: []const u8, comptime short: []const u8, long: [:0]const u8) bool {
    return std.mem.eql(u8, flag, "-" ++ short) or std.mem.eql(u8, flag, "--" ++ long);
}

inline fn parseInt(maybe_arg: ?[:0]const u8) error{InvalidArg}!usize {
    const arg = maybe_arg orelse error.InvalidArg;
    return std.fmt.parseInt(usize, arg, 0) catch return error.InvalidArg;
}
inline fn parseIP(maybe_arg: ?[:0]const u8) error{InvalidArg}!std.Io.net.IpAddress {
    const addr = maybe_arg orelse return error.InvalidArg;
    return std.Io.net.IpAddress(usize, addr, 0) catch return error.InvalidArg;
}
inline fn exitError(w_err: *std.Io.Writer, help: []const u8, comptime fmt: []const u8, args: anytype) noreturn {
    defer w_err.flush();
    w_err.print(fmt ++ "\n", args) catch {};
    w_err.writeAll(help) catch {};
    std.process.exit(1);
}
inline fn exitHelp(w_out: *std.Io.Writer, help: []const u8) noreturn {
    w_out.writeAll(help) catch {};
    std.process.exit(0);
}
