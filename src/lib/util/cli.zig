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
    \\  migration           Migrations hub
    \\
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
    \\  -c, --config <path>       Specify config file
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
    \\
;
const HELPMIGRATIONS =
    \\Rover 0.0.1
    \\Cameron W.
    \\
    \\Usage:
    \\  rover migration [options] <sub-command> 
    \\
    \\Options:
    \\  -c, --config <path>              Specify config file
    \\  -h, --help                       Print this help message
    \\
    \\Sub Commands:
    \\  create <filename>                Create a new migration
    \\  up_to   <version>                Upgrades database to given version or the highest version possible
    \\  down_to <version>                Downgrades database to given version
    \\  status                           Print status of all migrations
    \\  version                          Print current database version
    \\  help                             Print this help message
    \\
;

pub fn parse(w_err: *std.Io.Writer, w_out: *std.Io.Writer, args: std.process.Args) CLI {
    var cli: CLI = .{};

    var iter = args.iterate();
    _ = iter.next();
    const command = iter.next() orelse exitError(w_err, HELP, "No command specified", .{});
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
    } else if (std.mem.eql(u8, "migration", command)) {
        cli.command = .{ .migrations = .{} };
    } else exitError(w_err, HELP, "Invalid command: {s}", .{command});

    cli.parseFlags(w_err, w_out, &iter);

    return cli;
}

pub const CLI = struct {
    command: union(enum) {
        run: RunArgs,
        routes: RouteArgs,
        tests: TestArgs,
        config: ConfigArgs,
        migrations: MigrationsArgs,
        help,
    } = .help,
    inline fn parseFlags(cli: *CLI, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        switch (cli.command) {
            .run => |*args| args.parseFlags(w_err, w_out, iter),
            .routes => |*args| args.parseFlags(w_err, w_out, iter),
            .tests => |*args| args.parseFlags(w_err, w_out, iter),
            .config => |*args| args.parseFlags(w_err, w_out, iter),
            .migrations => |*args| args.parseFlags(w_err, w_out, iter),
            .help => exitHelp(w_out, HELP),
        }
    }
};

pub const RunArgs = struct {
    file: ?[:0]const u8 = null,
    memory: ?usize = null,
    config: ?[:0]const u8 = null,
    read: ?usize = null,
    addr: ?std.Io.net.IpAddress = null,
    single_threaded: ?bool = null,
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
pub const TestArgs = struct {
    dir: ?[:0]const u8 = null,
    inline fn parseFlags(args: *TestArgs, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        while (iter.next()) |arg| {
            const flag = std.mem.sliceTo(arg, 0);
            if (isarg(flag, "d", "dir")) {
                args.dir = iter.next() orelse args.err(w_err, "File name expected", .{});
            } else if (isarg(flag, "h", "help")) {
                return exitHelp(w_out, HELPTEST);
            } else args.err(w_err, "Invalid flag: {s}", .{flag});
        }
    }
    inline fn err(_: *TestArgs, w_err: *std.Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
        exitError(w_err, HELPTEST, fmt, args);
    }
};
pub const RouteArgs = struct {
    file: ?[:0]const u8 = null,
    config: ?[:0]const u8 = null,
    inline fn parseFlags(args: *RouteArgs, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        while (iter.next()) |arg| {
            const flag = std.mem.sliceTo(arg, 0);
            if (isarg(flag, "f", "file")) {
                args.file = iter.next() orelse args.err(w_err, "File name expected", .{});
            } else if (isarg(flag, "c", "config")) {
                args.config = iter.next() orelse args.err(w_err, "No config file specified", .{});
            } else if (isarg(flag, "h", "help")) {
                return exitHelp(w_out, HELPROUTES);
            } else args.err(w_err, "Invalid flag: {s}", .{flag});
        }
    }
    inline fn err(_: *RouteArgs, w_err: *std.Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
        exitError(w_err, HELPROUTES, fmt, args);
    }
};
pub const ConfigArgs = struct {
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

pub const MigrationsArgs = struct {
    config: ?[:0]const u8 = null,
    action: MigrationArgs = .help,

    inline fn parseFlags(args: *MigrationsArgs, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        while (iter.next()) |raw| {
            const flag = std.mem.sliceTo(raw, 0);
            if (isarg(flag, "c", "config")) {
                args.config = iter.next() orelse args.err(w_err, "No config file specified", .{});
            } else if (isarg(flag, "h", "help")) {
                return exitHelp(w_out, HELPMIGRATIONS);
            } else {
                args.action.parse(flag, w_err, w_out, iter);

                // Allow options after the sub-command, e.g.
                // `rover migrations status -c prod.lua`.
                while (iter.next()) |rest| {
                    const rest_flag = std.mem.sliceTo(rest, 0);
                    if (isarg(rest_flag, "c", "config")) {
                        args.config = iter.next() orelse args.err(w_err, "No config file specified", .{});
                    } else if (isarg(rest_flag, "h", "help")) {
                        return exitHelp(w_out, HELPMIGRATIONS);
                    } else {
                        args.err(w_err, "Unexpected argument: {s}", .{rest_flag});
                    }
                }
                return;
            }
        }
        args.err(w_err, "Expected a command", .{});
    }

    inline fn err(_: *MigrationsArgs, w_err: *std.Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
        exitError(w_err, HELPMIGRATIONS, fmt, args);
    }
};

pub const MigrationArgs = union(enum) {
    create: [:0]const u8,
    up_to: usize,
    down_to: usize,
    status,
    version,
    help,
    inline fn parse(args: *MigrationArgs, command: []const u8, w_err: *std.Io.Writer, w_out: *std.Io.Writer, iter: *std.process.Args.Iterator) void {
        if (std.mem.eql(u8, "create", command)) {
            const migration_name = iter.next() orelse args.err(w_err, "No migration file name specified", .{});
            args.* = .{ .create = migration_name };
        } else if (std.mem.eql(u8, "up_to", command)) {
            const number = number: {
                const maybe_number = iter.next() orelse break :number std.math.maxInt(isize);
                break :number parseInt(maybe_number) catch args.err(w_err, "Invalid number for up_to: {s}", .{maybe_number});
            };
            args.* = .{ .up_to = number };
        } else if (std.mem.eql(u8, "down_to", command)) {
            const number = number: {
                const maybe_number = iter.next() orelse break :number 0;
                break :number parseInt(maybe_number) catch args.err(w_err, "Invalid number down_to: {s}", .{maybe_number});
            };
            args.* = .{ .down_to = number };
        } else if (std.mem.eql(u8, "status", command)) {
            args.* = .status;
        } else if (std.mem.eql(u8, "version", command)) {
            args.* = .version;
        } else if (std.mem.eql(u8, "help", command)) exitHelp(w_out, HELPMIGRATIONS)
        //
        else args.err(w_err, "Invalid command: {s}", .{command});
    }
    inline fn err(_: *MigrationArgs, w_err: *std.Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
        exitError(w_err, HELPMIGRATIONS, fmt, args);
    }
};

inline fn isarg(flag: []const u8, comptime short: []const u8, long: [:0]const u8) bool {
    return std.mem.eql(u8, flag, "-" ++ short) or std.mem.eql(u8, flag, "--" ++ long);
}

inline fn parseInt(maybe_arg: ?[:0]const u8) error{InvalidArg}!usize {
    const arg = maybe_arg orelse return error.InvalidArg;
    return std.fmt.parseInt(usize, arg, 0) catch return error.InvalidArg;
}
inline fn parseIP(maybe_arg: ?[:0]const u8) error{InvalidArg}!std.Io.net.IpAddress {
    const addr = maybe_arg orelse return error.InvalidArg;
    return std.Io.net.IpAddress.parseLiteral(addr) catch return error.InvalidArg;
}
inline fn exitError(w_err: *std.Io.Writer, help: []const u8, comptime fmt: []const u8, args: anytype) noreturn {
    w_err.print(fmt ++ "\n", args) catch {};
    w_err.writeAll(help) catch {};
    w_err.flush() catch {};
    std.process.exit(1);
}
inline fn exitHelp(w_out: *std.Io.Writer, help: []const u8) noreturn {
    w_out.writeAll(help) catch {};
    w_out.flush() catch {};
    std.process.exit(0);
}
