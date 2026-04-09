const std = @import("std");

pub const TaskFn = *const fn (ctx: *anyopaque) anyerror!?u32;

pub const Task = struct {
    name: []const u8,
    interval_ms: u32,
    next_run_ms: u64,
    ctx: *anyopaque,
    callback: TaskFn,
    enabled: bool = true,
    oneshot: bool = false,
};

pub const Scheduler = struct {
    allocator: std.mem.Allocator,
    tasks: std.ArrayListUnmanaged(Task) = .{},

    pub fn init(allocator: std.mem.Allocator) Scheduler {
        return .{
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Scheduler) void {
        self.tasks.deinit(self.allocator);
    }

    pub fn add(self: *Scheduler, name: []const u8, interval_ms: u32, ctx: *anyopaque, callback: TaskFn) !void {
        try self.tasks.append(self.allocator, .{
            .name = name,
            .interval_ms = interval_ms,
            .next_run_ms = 0,
            .ctx = ctx,
            .callback = callback,
        });
    }

    pub fn addOneshot(self: *Scheduler, name: []const u8, delay_ms: u32, ctx: *anyopaque, callback: TaskFn) !void {
        try self.tasks.append(self.allocator, .{
            .name = name,
            .interval_ms = delay_ms,
            .next_run_ms = delay_ms,
            .ctx = ctx,
            .callback = callback,
            .oneshot = true,
        });
    }

    pub fn runDue(self: *Scheduler, now_ms: u64) !void {
        for (self.tasks.items) |*task| {
            if (!task.enabled or task.next_run_ms > now_ms) continue;

            const next_interval = try task.callback(task.ctx);
            if (task.oneshot) {
                task.enabled = false;
                continue;
            }
            if (next_interval) |interval_ms| {
                task.next_run_ms = now_ms + interval_ms;
            } else {
                task.next_run_ms = now_ms + task.interval_ms;
            }
        }
    }

    pub fn reset(self: *Scheduler) void {
        for (self.tasks.items) |*task| {
            task.next_run_ms = 0;
        }
    }

    pub fn hasPendingOneshot(self: *const Scheduler) bool {
        for (self.tasks.items) |task| {
            if (task.enabled and task.oneshot) return true;
        }
        return false;
    }
};

test "scheduler runs due tasks" {
    const T = struct {
        count: usize = 0,

        fn tick(ctx: *anyopaque) !?u32 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.count += 1;
            return 10;
        }
    };

    var gpa = std.heap.DebugAllocator(.{}){};
    const allocator = gpa.allocator();
    defer _ = gpa.deinit();

    var scheduler = Scheduler.init(allocator);
    defer scheduler.deinit();

    var state = T{};
    try scheduler.add("counter", 10, &state, T.tick);

    try scheduler.runDue(0);
    try scheduler.runDue(5);
    try scheduler.runDue(10);

    try std.testing.expectEqual(@as(usize, 2), state.count);
}
