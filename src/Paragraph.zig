/// A paragraph is a small unit of text that belongs to a module.
/// A paragraph contains of words that can be tagged. Verse numbers
/// are attached to words in a paragraph.
pub const Paragraph = @This();

/// Base text of the paragraph.
text: []const u8,

/// A pointer to each word in the paragraph.
words: []Word,

/// List of verse markers that appear in this paragraph
verses: []Verse,

pub fn deinit(self: *Paragraph, gpa: Allocator) void {
    if (self.text.len > 0) gpa.free(self.text);
    if (self.words.len > 0) gpa.free(self.words);
    if (self.verses.len > 0) gpa.free(self.verses);
    self.* = undefined;
}

pub fn writeBinary(self: *const Paragraph, writer: *Writer) Writer.Error!void {
    try writer.writeInt(u32, @as(u32, @intCast(self.text.len)), .little);
    try writer.writeAll(self.text);
    try writer.writeInt(u16, @as(u16, @intCast(self.words.len)), .little);
    for (self.words) |word| {
        try writer.writeInt(u16, @as(u16, @intCast(word.text_start)), .little);
        try writer.writeInt(u16, @as(u16, @intCast(word.text_end)), .little);
        try writer.writeInt(u16, @as(u16, @intCast(word.word_start)), .little);
        try writer.writeInt(u16, @as(u16, @intCast(word.word_end)), .little);
        const parsing: u32 = @backingInt(word.parsing);
        try writer.writeInt(u32, @as(u32, parsing), .little);
    }
    try writer.writeInt(u16, @as(u16, @intCast(self.verses.len)), .little);
    for (self.verses) |verse| {
        try writer.writeInt(u16, @as(u16, @intCast(verse.index)), .little);
        try writer.writeInt(u16, @as(u16, @backingInt(verse.reference.book)), .little);
        try writer.writeInt(u16, @as(u16, @intCast(verse.reference.chapter)), .little);
        try writer.writeInt(u16, @as(u16, @intCast(verse.reference.verse)), .little);
    }
}

pub fn readBinary(
    gpa: Allocator,
    reader: *Reader,
    module_type: praxis.Module,
    paragraph_counter: u32,
) (Reader.Error || Allocator.Error || Error)!Paragraph {
    const len = try reader.takeInt(u32, .little);
    if (len == 0) {
        err("read paragraph text failed.  paragraph text length is zero.", .{});
        return Error.InvalidModuleData;
    }
    const text = try gpa.alloc(u8, len);
    errdefer gpa.free(text);
    reader.readSliceAll(text) catch |e| {
        err("read paragraph text failed. len={d} err={t}", .{ len, e });
        return e;
    };
    const word_count = try reader.takeInt(u16, .little);
    if (word_count == 0) {
        err("read paragraph text failed.  paragraph word count is zero.", .{});
        return Error.InvalidModuleData;
    }
    var words = try gpa.alloc(Word, word_count);
    errdefer gpa.free(words);
    for (0..word_count) |i| {
        words[i] = .{
            .text_start = try reader.takeInt(u16, .little),
            .text_end = try reader.takeInt(u16, .little),
            .word_start = try reader.takeInt(u16, .little),
            .word_end = try reader.takeInt(u16, .little),
            .parsing = @fromBackingInt(try reader.takeInt(u32, .little)),
        };
    }
    var verses: []Verse = &.{};
    errdefer if (verses.len > 0) gpa.free(verses);
    const verse_count = try reader.takeInt(u16, .little);
    if (verse_count > 0) {
        verses = try gpa.alloc(Verse, verse_count);
        for (0..verse_count) |i| {
            verses[i] = .{
                .index = try reader.takeInt(u16, .little),
                .reference = .{
                    .module = module_type,
                    .book = @fromBackingInt(@intCast(try reader.takeInt(u16, .little))),
                    .chapter = try reader.takeInt(u16, .little),
                    .verse = try reader.takeInt(u16, .little),
                },
                .paragraph = paragraph_counter,
            };
        }
    }

    return .{
        .text = text,
        .words = words,
        .verses = verses,
    };
}

test "readBinary" {
    // Manually construct a paragraph record to save and load.
    var words: [2]Word = .{
        .{
            .text_start = 0,
            .text_end = 4,
            .word_start = 0,
            .word_end = 4,
            .parsing = try praxis.Byzantine.parse("N-NSM"),
        },
        .{
            .text_start = 5,
            .text_end = 8,
            .word_start = 5,
            .word_end = 8,
            .parsing = try praxis.Byzantine.parse("N-NPF"),
        },
    };
    var verses: [1]Verse = .{.{
        .reference = .{ .book = .john, .chapter = 1, .verse = 1 },
        .paragraph = 0,
        .index = 0,
    }};
    const p: Paragraph = .{
        .text = "ἐν ἀρχῇ",
        .words = &words,
        .verses = &verses,
    };
    var out = Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    try p.writeBinary(&out.writer);
    var reader = Reader.fixed(out.written());
    var p2 = try Paragraph.readBinary(std.testing.allocator, &reader, .unknown, 0);
    defer p2.deinit(std.testing.allocator);

    try expectEqual(1, p2.verses.len);
    try expectEqual(2, p2.words.len);

    try expectEqual(0, p2.words[0].text_start);
    try expectEqual(4, p2.words[0].text_end);
    try expectEqual(try praxis.Byzantine.parse("N-NSM"), p2.words[0].parsing);
    try expectEqual(5, p2.words[1].word_start);
    try expectEqual(8, p2.words[1].word_end);
    try expectEqual(try praxis.Byzantine.parse("N-NPF"), p2.words[1].parsing);
}

const std = @import("std");
const err = std.log.err;
const expectEqual = std.testing.expectEqual;

const Reader = std.Io.Reader;
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;

const praxis = @import("praxis");
const Parsing = praxis.Parsing;

const module = @import("Module.zig");
const Word = module.Word;
const Verse = module.Verse;
const Error = module.Error;
