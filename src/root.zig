//! A module contains a biblical text or other related ancient Greek document.
//! Helper functions to load byzantine text and nestle 1904 text as a module
//! are provided.

const std = @import("std");
const testing = std.testing;

pub const BSB = @import("BSB.zig");
pub const Byzantine = @import("Byzantine.zig");
pub const Module = @import("Module.zig");
pub const Nestle = @import("Nestle.zig");

test {
    std.testing.refAllDecls(@This());
}
