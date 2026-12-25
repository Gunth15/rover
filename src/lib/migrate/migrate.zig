io: std.Io,
arena: std.heap.ArenaAllocator,
dir: std.Io.Dir,
db: Sql,
fail_str: ?[]const u8,

const std = @import("std");
const lib = @import("../lib.zig");
const Sql = lib.Sqlite;
const Migrator = @This();
const MIGRATION_TEMPLATE =
    \\-- RoverUp
    \\
    \\
    \\
    \\
    \\-- RoverDown
    \\
    \\
    \\
    \\
;
const CREATE_MIGRATION_TABLE_STATEMENT =
    \\CREATE TABLE IF NOT EXISTS rover_migrations (
    \\  version INTEGER PRIMARY KEY,
    \\  applied_at DATETIME,
    \\  name TEXT NOT NULL UNIQUE
    \\);
;

const ADD_MIGRATION =
    \\INSERT INTO rover_migrations (name, applied_at) 
    \\VALUES (?,NULL)
    \\ON CONFLICT(name) DO NOTHING;
    \\; 
;
const GET_CURRENT_VERSION =
    \\SELECT COALESCE(MAX(version),0)
    \\FROM rover_migrations
    \\WHERE applied_at IS NOT NULL
    \\;
;
const GET_OLDEST_POSSIBLE_VERSION =
    \\SELECT COALESCE(MAX(version),0)
    \\FROM rover_migrations
    \\;
;

const UPDATE_APPLIED_AT =
    \\UPDATE rover_migrations
    \\SET applied_at = CURRENT_TIMESTAMP
    \\WHERE version = ?;
;
const GET_MIGRATIONS_UP_TO_N =
    \\SELECT version, name, applied_at
    \\FROM rover_migrations 
    \\WHERE version <= ? AND version > (
    \\  SELECT COALESCE(MAX(version),0)
    \\  FROM rover_migrations
    \\  WHERE applied_at IS NOT NULL
    \\)
    \\ORDER BY version ASC; 
;
const GET_MIGRATIONS_DOWN_TO_N =
    \\SELECT version, name, applied_at
    \\FROM rover_migrations 
    \\WHERE version > ? AND version <= (
    \\  SELECT COALESCE(MAX(version),0)
    \\  FROM rover_migrations
    \\  WHERE applied_at IS NOT NULL
    \\)
    \\ORDER BY version DESC; 
;
const DELETE_MIGRATION =
    \\DELETE FROM rover_migrations
    \\WHERE version = ?;
;
const GET_ALL_MIGRATIONS =
    \\SELECT version, name, COALESCE(applied_at,"Pending")
    \\FROM rover_migrations 
    \\ORDER BY version ASC; 
;

const MigrationRow = struct {
    version: u64,
    name: Sql.Text,
    applied_at: ?Sql.Text,
};
const MigrationTarget = struct {
    version: u64,
    name: []const u8,
};
const MigrationFile = struct {
    const Token = enum {
        begin,
        rover_up,
        rover_down,
        eof,
    };
    up: []const u8,
    down: []const u8,
    fn parse(r: *std.Io.Reader, allocator: std.mem.Allocator) !MigrationFile {
        var alloc_writer: std.Io.Writer.Allocating = .init(allocator);
        defer alloc_writer.deinit();

        const RoverUp = "-- RoverUp\n";
        const RoverDown = "-- RoverDown\n";

        var mfile: MigrationFile = undefined;
        token: switch (Token.begin) {
            .begin => {
                if (std.mem.eql(u8, RoverUp, try r.peek(RoverUp.len))) {
                    r.toss(RoverUp.len);
                    continue :token .rover_up;
                }
                _ = try r.streamDelimiter(&alloc_writer.writer, '\n');
                _ = try r.streamExact(&alloc_writer.writer, 1);
                continue :token .begin;
            },
            .rover_up => {
                if (std.mem.eql(u8, RoverDown, try r.peek(RoverDown.len))) {
                    r.toss(RoverDown.len);
                    mfile.up = try alloc_writer.toOwnedSlice();
                    if (std.mem.trim(u8, mfile.up, " \t\r\n").len == 0) {
                        allocator.free(mfile.up);
                        return error.EmptyRoverUp;
                    }
                    alloc_writer.clearRetainingCapacity();
                    continue :token .rover_down;
                }
                _ = try r.streamDelimiter(&alloc_writer.writer, '\n');
                _ = try r.streamExact(&alloc_writer.writer, 1);
                continue :token .rover_up;
            },
            .rover_down => {
                _ = try r.streamRemaining(&alloc_writer.writer);
                mfile.down = try alloc_writer.toOwnedSlice();
                if (std.mem.trim(u8, mfile.down, " \t\r\n").len == 0) {
                    allocator.free(mfile.down);
                    allocator.free(mfile.up);
                    return error.EmptyRoverDown;
                }
                continue :token .eof;
            },
            .eof => return mfile,
        }
        unreachable;
    }
    fn deinit(self: *MigrationFile, allocator: std.mem.Allocator) void {
        allocator.free(self.up);
        allocator.free(self.down);
        self.* = undefined;
    }
};

pub inline fn init(io: std.Io, allocator: std.mem.Allocator, migration_dir: []const u8, database_file: [:0]const u8) !Migrator {
    const dir = std.Io.Dir.cwd().openDir(io, migration_dir, .{ .iterate = true }) catch |e| switch (e) {
        error.FileNotFound => dir: {
            try std.Io.Dir.cwd().createDir(io, migration_dir, .default_dir);
            break :dir try std.Io.Dir.cwd().openDir(io, migration_dir, .{ .iterate = true });
        },
        else => return e,
    };
    errdefer dir.close(io);

    var db = try Sql.open(database_file);
    errdefer db.close();

    try db.exec(CREATE_MIGRATION_TABLE_STATEMENT);

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        const filename = entry.name;

        //INSERT INTO DATABSE IF NOT EXIST
        var add_stmt = try db.prepare(ADD_MIGRATION);
        defer add_stmt.finalize();

        try add_stmt.bind(1, Sql.Text{ .data = filename });
        try add_stmt.exec();
    }

    return .{
        .io = io,
        .dir = dir,
        .arena = std.heap.ArenaAllocator.init(allocator),
        .db = db,
        .fail_str = null,
    };
}
pub inline fn deinit(m: *Migrator) void {
    m.db.close();
    m.arena.deinit();
    m.dir.close(m.io);
}

pub fn create(m: *Migrator, filename: []const u8) error{MigrationFailed}!void {
    var name_buff: [256]u8 = undefined;
    var fname: std.ArrayList(u8) = .initBuffer(&name_buff);

    var v_stmt = m.db.prepare(GET_OLDEST_POSSIBLE_VERSION) catch
        return m.fail("Failed to create migration '{s}': preparing version query: {s}", .{ filename, m.db.errmsg() });
    defer v_stmt.finalize();

    const version = (v_stmt.QueryOnce(struct { u64 }) catch
        return m.fail("Failed to create migration '{s}': reading version: {s}", .{ filename, m.db.errmsg() })).@"0";

    fname.printBounded("{d:0>4}_{s}.sql", .{ version, filename }) catch
        return m.fail("Failed to create migration '{s}': filename is too long", .{filename});

    const new_migration = m.dir.createFile(m.io, fname.items, .{ .exclusive = true }) catch |e| switch (e) {
        error.PathAlreadyExists => return m.fail("Failed to create migration '{s}': file '{s}' already exists", .{ filename, fname.items }),
        else => return m.fail("Failed to create migration '{s}': creating file '{s}': {s}", .{ filename, fname.items, @errorName(e) }),
    };

    new_migration.writeStreamingAll(m.io, MIGRATION_TEMPLATE) catch |e| {
        new_migration.close(m.io);
        m.dir.deleteFile(m.io, fname.items) catch {};
        return m.fail("Failed to create migration '{s}': writing file '{s}': {s}", .{ filename, fname.items, @errorName(e) });
    };
    new_migration.close(m.io);

    errdefer m.dir.deleteFile(m.io, fname.items) catch {};

    var add_stmt = m.db.prepare(ADD_MIGRATION) catch
        return m.fail("Failed to create migration '{s}': preparing insert: {s}", .{ fname.items, m.db.errmsg() });
    defer add_stmt.finalize();

    add_stmt.bind(1, Sql.Text{ .data = fname.items }) catch
        return m.fail("Failed to create migration '{s}': binding filename: {s}", .{ fname.items, m.db.errmsg() });

    add_stmt.exec() catch
        return m.fail("Failed to create migration '{s}': recording migration: {s}", .{ fname.items, m.db.errmsg() });
}

pub fn upTo(m: *Migrator, version: u64) error{MigrationFailed}!void {
    const allocator = m.arena.allocator();
    const targets = try m.collectTargets(GET_MIGRATIONS_UP_TO_N, version, false, "upgrade");

    var update_smt = m.db.prepare(UPDATE_APPLIED_AT) catch
        return m.fail("Failed to upgrade to version {d}: preparing applied_at update: {s}", .{ version, m.db.errmsg() });
    defer update_smt.finalize();

    for (targets) |target| {
        var rbuff: [4096]u8 = undefined;

        //TRANSACTION START
        m.db.exec("BEGIN IMMEDIATE") catch return m.fail("Failed to upgrade to version {d}: starting transaction for '{s}': {s}", .{ version, target.name, m.db.errmsg() });
        errdefer m.db.exec("ROLLBACK") catch {};

        const file = m.dir.openFile(m.io, target.name, .{}) catch |e| return m.fail("Failed to upgrade to version {d}: opening '{s}': {s}", .{ version, target.name, @errorName(e) });
        defer file.close(m.io);

        var reader = file.reader(m.io, &rbuff);

        var migration = MigrationFile.parse(&reader.interface, allocator) catch |e| switch (e) {
            error.EmptyRoverUp => return m.fail("Failed to upgrade to version {d}: migration '{s}' has an empty RoverUp section", .{ version, target.name }),
            error.EmptyRoverDown => return m.fail("Failed to upgrade to version {d}: migration '{s}' has an empty RoverDown section", .{ version, target.name }),
            else => return m.fail("Failed to upgrade to version {d}: parsing '{s}': {s}", .{ version, target.name, @errorName(e) }),
        };
        defer migration.deinit(allocator);

        m.db.exec(migration.up) catch |e| return m.fail("Failed to upgrade to version {d}: executing '{s}': {s} ({s})", .{ version, target.name, m.db.errmsg(), @errorName(e) });

        update_smt.bind(1, target.version) catch return m.fail("Failed to upgrade to version {d}: binding record update for '{s}': {s}", .{ version, target.name, m.db.errmsg() });
        update_smt.exec() catch return m.fail("Failed to upgrade to version {d}: recording '{s}': {s}", .{ version, target.name, m.db.errmsg() });
        update_smt.reset() catch return m.fail("Failed to upgrade to version {d}: resetting record update for '{s}': {s}", .{ version, target.name, m.db.errmsg() });

        m.db.exec("COMMIT") catch return m.fail("Failed to upgrade to version {d}: committing '{s}': {s}", .{ version, target.name, m.db.errmsg() });
        //TRANSACTION END
    }
}

pub fn downTo(m: *Migrator, version: u64) error{MigrationFailed}!void {
    const allocator = m.arena.allocator();
    const targets = try m.collectTargets(GET_MIGRATIONS_DOWN_TO_N, version, true, "downgrade");

    var del_smt = m.db.prepare(DELETE_MIGRATION) catch
        return m.fail("Failed to downgrade to version {d}: preparing migration delete: {s}", .{ version, m.db.errmsg() });
    defer del_smt.finalize();

    for (targets) |target| {
        var rbuff: [4096]u8 = undefined;

        //TRANSACTION BEGIN
        m.db.exec("BEGIN IMMEDIATE") catch return m.fail("Failed to downgrade to version {d}: starting transaction for '{s}': {s}", .{ version, target.name, m.db.errmsg() });
        errdefer m.db.exec("ROLLBACK") catch {};

        const file = m.dir.openFile(m.io, target.name, .{}) catch |e| return m.fail("Failed to downgrade to version {d}: opening '{s}': {s}", .{ version, target.name, @errorName(e) });
        defer file.close(m.io);

        var reader = file.reader(m.io, &rbuff);

        var migration = MigrationFile.parse(&reader.interface, allocator) catch |e| switch (e) {
            error.EmptyRoverUp => return m.fail("Failed to downgrade to version {d}: migration '{s}' has an empty RoverUp section", .{ version, target.name }),
            error.EmptyRoverDown => return m.fail("Failed to downgrade to version {d}: migration '{s}' has an empty RoverDown section", .{ version, target.name }),
            else => return m.fail("Failed to downgrade to version {d}: parsing '{s}': {s}", .{ version, target.name, @errorName(e) }),
        };
        defer migration.deinit(allocator);

        m.db.exec(migration.down) catch |e| return m.fail("Failed to downgrade to version {d}: executing '{s}': {s} ({s})", .{ version, target.name, m.db.errmsg(), @errorName(e) });

        del_smt.bind(1, target.version) catch return m.fail("Failed to downgrade to version {d}: binding delete for '{s}': {s}", .{ version, target.name, m.db.errmsg() });
        del_smt.exec() catch return m.fail("Failed to downgrade to version {d}: deleting record for '{s}': {s}", .{ version, target.name, m.db.errmsg() });
        del_smt.reset() catch return m.fail("Failed to downgrade to version {d}: resetting delete for '{s}': {s}", .{ version, target.name, m.db.errmsg() });

        m.db.exec("COMMIT") catch return m.fail("Failed to downgrade to version {d}: committing '{s}': {s}", .{ version, target.name, m.db.errmsg() });
        //TRANSACTION END
    }
}
pub fn getVersion(m: *Migrator, writer: *std.Io.Writer) error{MigrationFailed}!void {
    var stmt = m.db.prepare(GET_CURRENT_VERSION) catch
        return m.fail("Failed to get database version: preparing query: {s}", .{m.db.errmsg()});
    defer stmt.finalize();

    const version = (stmt.QueryOnce(struct { u64 }) catch |e|
        return m.fail("Failed to get database version: reading query: {s} ({s})", .{ m.db.errmsg(), @errorName(e) })).@"0";

    writer.print("Database version: {d:0>4}\n", .{version}) catch |e|
        return m.fail("Failed to write database version: {s}", .{@errorName(e)});
}
pub fn status(m: *Migrator, writer: *std.Io.Writer) error{MigrationFailed}!void {
    var stmt = m.db.prepare(GET_ALL_MIGRATIONS) catch
        return m.fail("Failed to list migrations: preparing query: {s}", .{m.db.errmsg()});
    defer stmt.finalize();

    writer.writeAll("Applied At                  Migration  \n") catch |e| return m.fail("Failed to write migration status: {s}", .{@errorName(e)});
    writer.writeAll("=======================================\n") catch |e| return m.fail("Failed to write migration status: {s}", .{@errorName(e)});

    var iter = stmt.Query(MigrationRow);
    while (iter.next() catch return m.fail(
        "Failed to list migrations: {s}",
        .{m.db.errmsg()},
    )) {
        const mig = iter.row() catch |e| return m.fail("Failed to read migration row: {s}", .{@errorName(e)});

        writer.print("{s} -- {s}\n", .{
            mig.applied_at.?.data,
            mig.name.data,
        }) catch |e| return m.fail("Failed to write migration status: {s}", .{@errorName(e)});
    }
}

fn collectTargets(
    m: *Migrator,
    query: []const u8,
    version: u64,
    only_applied: bool,
    action: []const u8,
) error{MigrationFailed}![]MigrationTarget {
    const allocator = m.arena.allocator();

    var stmt = m.db.prepare(query) catch return m.fail("Failed to {s} to version {d}: preparing migration query: {s}", .{ action, version, m.db.errmsg() });
    defer stmt.finalize();

    stmt.bind(1, version) catch return m.fail("Failed to {s} to version {d}: binding target version: {s}", .{ action, version, m.db.errmsg() });

    var iter = stmt.Query(MigrationRow);
    var targets: std.ArrayList(MigrationTarget) = .empty;

    while (iter.next() catch return m.fail(
        "Failed to {s} to version {d}: listing migrations: {s}",
        .{ action, version, m.db.errmsg() },
    )) {
        const row = iter.row() catch |e| return m.fail("Failed to {s} to version {d}: reading migration row: {s}", .{ action, version, @errorName(e) });

        if ((row.applied_at != null) != only_applied) continue;

        const name = allocator.dupe(u8, row.name.data) catch return m.fail("Failed to {s} to version {d}: out of memory copying migration name", .{ action, version });

        targets.append(allocator, .{ .version = row.version, .name = name }) catch return m.fail("Failed to {s} to version {d}: out of memory collecting migrations", .{ action, version });
    }

    return targets.items;
}

inline fn fail(m: *Migrator, comptime fmt: []const u8, args: anytype) error{MigrationFailed} {
    const allocator = m.arena.allocator();

    var str_builder: std.ArrayList(u8) = .empty;
    str_builder.print(allocator, fmt ++ "\n", args) catch @panic("Unrecoverable error while formatting error string");

    m.fail_str = str_builder.items;
    return error.MigrationFailed;
}

const TestEnvironment = struct {
    tmp: std.testing.TmpDir,
    migration_dir_path: std.ArrayList(u8),
    db_name: std.ArrayList(u8),

    fn deinit(env: *TestEnvironment, allocator: std.mem.Allocator) void {
        env.migration_dir_path.deinit(allocator);
        env.db_name.deinit(allocator);
        env.tmp.cleanup();
    }

    fn openMigrator(env: *TestEnvironment, io: std.Io, allocator: std.mem.Allocator) !Migrator {
        return init(
            io,
            allocator,
            env.migration_dir_path.items[0 .. env.migration_dir_path.items.len - 1],
            @as([:0]const u8, @ptrCast(env.db_name.items)),
        );
    }
};

fn initTestEnvironment(io: std.Io, allocator: std.mem.Allocator) !TestEnvironment {
    var path_buf: [4096]u8 = undefined;

    var test_dir = std.testing.tmpDir(.{});
    errdefer test_dir.cleanup();

    try test_dir.dir.createDirPath(io, "./migrations");

    const len = try test_dir.dir.realPath(io, &path_buf);

    var migration_dir_path: std.ArrayList(u8) = try .initCapacity(allocator, 4096 + 14);
    errdefer migration_dir_path.deinit(allocator);
    migration_dir_path.appendSliceAssumeCapacity(path_buf[0..len]);
    migration_dir_path.appendSliceAssumeCapacity("/migrations");
    migration_dir_path.appendAssumeCapacity(0);

    var db_name: std.ArrayList(u8) = try .initCapacity(allocator, 4096 + 14);
    errdefer db_name.deinit(allocator);
    db_name.appendSliceAssumeCapacity(path_buf[0..len]);
    db_name.appendSliceAssumeCapacity("/database.sql");
    db_name.appendAssumeCapacity(0);

    return .{
        .tmp = test_dir,
        .migration_dir_path = migration_dir_path,
        .db_name = db_name,
    };
}

fn writeMigration(m: *Migrator, filename: []const u8, contents: []const u8) !void {
    var f = try m.dir.openFile(m.io, filename, .{ .mode = .write_only });
    defer f.close(m.io);
    try f.writeStreamingAll(m.io, contents);
}

const TEST_MIGRATION =
    \\-- RoverUp
    \\CREATE TABLE books (
    \\    id INTEGER PRIMARY KEY,
    \\    title TEXT NOT NULL,
    \\    author TEXT
    \\);
    \\
    \\-- RoverDown
    \\DROP TABLE books;
    \\
;
test "create migration file" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;

    var env = try initTestEnvironment(io, allocator);
    defer env.deinit(allocator);

    var migrator = try env.openMigrator(io, allocator);
    defer migrator.deinit();

    migrator.create("test_migration") catch |e| {
        std.testing.failPrint("Failed to create migration test: {s}", .{migrator.fail_str orelse @errorName(e)});
        return e;
    };
}
test "can update db" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;

    var env = try initTestEnvironment(io, allocator);
    defer env.deinit(allocator);

    var migrator = try env.openMigrator(io, allocator);
    defer migrator.deinit();

    migrator.create("test_migration") catch |e| {
        std.testing.failPrint("Failed to create migration test: {s}", .{migrator.fail_str orelse @errorName(e)});
        return e;
    };

    try writeMigration(&migrator, "0000_test_migration.sql", TEST_MIGRATION);

    migrator.upTo(1) catch |e| {
        std.testing.failPrint("Failed to update test: {s}", .{migrator.fail_str orelse @errorName(e)});
        return e;
    };
}
test "can rollback db" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;

    var env = try initTestEnvironment(io, allocator);
    defer env.deinit(allocator);

    var migrator = try env.openMigrator(io, allocator);
    defer migrator.deinit();

    migrator.create("test_migration") catch |e| {
        std.testing.failPrint("Failed to create migration test: {s}", .{migrator.fail_str orelse @errorName(e)});
        return e;
    };

    try writeMigration(&migrator, "0000_test_migration.sql", TEST_MIGRATION);

    migrator.upTo(1) catch |e| {
        std.testing.failPrint("Failed to update test: {s}", .{migrator.fail_str orelse @errorName(e)});
        return e;
    };

    migrator.downTo(0) catch |e| {
        std.testing.failPrint("Failed to update test: {s}", .{migrator.fail_str orelse @errorName(e)});
        return e;
    };
}
