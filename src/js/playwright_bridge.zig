const bun_bridge = @import("bun_bridge.zig");

pub const Attr = bun_bridge.Attr;
pub const Element = bun_bridge.Element;
pub const Rect = bun_bridge.Rect;
pub const StorageEntry = bun_bridge.StorageEntry;
pub const State = bun_bridge.State;
pub const EvalResult = bun_bridge.EvalResult;
pub const CdpInfo = bun_bridge.CdpInfo;

pub const Bridge = struct {
    inner: bun_bridge.Bridge,

    pub fn init(allocator: @import("std").mem.Allocator) !Bridge {
        return .{
            .inner = try bun_bridge.Bridge.initCommand(allocator, &.{ "bun", "run", "playwright/runtime.ts" }),
        };
    }

    pub fn deinit(self: *Bridge) void {
        self.inner.deinit();
    }

    pub usingnamespace bun_bridge.Bridge;
};
