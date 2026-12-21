/// An arbitrarily large number of tokens that should be impossible to reach.
/// If we hit this number the tokenizer is likly not performing correctly.
pub const max_token_guard: usize = 10000000;

/// A module is a sequence of paragraphs that we will display to a reader.
pub const Module = @This();

module: praxis.Module,

/// A list of all paragraphs in the module, along with internal
/// verse number markers.
paragraphs: []Paragraph,

/// A list of all verses in the module.
verses: []Verse,

/// An empty module to prepare for calling `read()`
pub const empty: Module = .{
    .module = .unknown,
    .paragraphs = &.{},
    .verses = &.{},
};

pub fn deinit(self: *Module, gpa: Allocator) void {
    if (self.paragraphs.len > 0) {
        for (self.paragraphs) |*paragraph| {
            paragraph.deinit(gpa);
        }
        gpa.free(self.paragraphs);
    }
    if (self.verses.len > 0) gpa.free(self.verses);
    self.* = undefined;
}

/// Return a book iterator that returns each book in the module in
/// the sequence contained in the module.
pub fn books(self: *const Module) struct {
    i: usize,
    module: *const Module,
    pub fn next(iter: *@This()) ?Book {
        if (iter.i >= iter.module.verses.len) return null;
        if (iter.i == 0) {
            iter.i += 1;
            return iter.module.verses[0].reference.book;
        }
        const current_book = iter.module.verses[iter.i].reference.book;
        while (iter.i < iter.module.verses.len) : (iter.i += 1) {
            if (current_book != iter.module.verses[iter.i].reference.book)
                return iter.module.verses[iter.i].reference.book;
        }
        return null;
    }
} {
    return .{ .i = 0, .module = self };
}

/// Return a chapter iterator that returns each known chapter in
/// a book, in the sequence contained in the book.
pub fn chapters(self: *const Module, book: Book) struct {
    i: usize,
    chapter: u16,
    module: *const Module,
    book: Book,
    pub fn next(iter: *@This()) ?u16 {
        if (iter.i >= iter.module.verses.len) return null;
        if (iter.module.verses[iter.i].reference.book != iter.book) return null;
        while (iter.i < iter.module.verses.len) : (iter.i += 1) {
            if (iter.module.verses[iter.i].reference.chapter != iter.chapter) break;
            if (iter.book != iter.module.verses[iter.i].reference.book) return null;
        }
        if (iter.i >= iter.module.verses.len) return null;
        if (iter.book != iter.module.verses[iter.i].reference.book) return null;
        iter.chapter = iter.module.verses[iter.i].reference.chapter;
        return iter.chapter;
    }
} {
    var i: usize = 0;
    while (i < self.verses.len) : (i += 1) {
        if (self.verses[i].reference.book == book) break;
    }
    return .{ .i = i, .chapter = 0, .book = book, .module = self };
}

/// Fill the contents of this module using a custom `reader` that
/// understands the data format of that content source.
pub fn import(
    allocator: Allocator,
    io: std.Io,
    reader: anytype,
) (error{UnexpectedCharacter} || Dir.ReadFileAllocError || Allocator.Error || Writer.Error || praxis.Parsing.Error)!Module {
    const module = reader.module();
    debug("reading {t} module data", .{module});

    // Build a new paragraph list to overwrite into this module.
    var paragraphs: ArrayList(Paragraph) = .empty;
    var all_verses: ArrayList(Verse) = .empty;
    defer paragraphs.deinit(allocator);
    defer for (paragraphs.items) |*paragraph| paragraph.deinit(allocator);
    defer all_verses.deinit(allocator);

    // For each paragraph, build a list of text, verses, and words.
    var verses: ArrayList(Verse) = .empty;
    var words: ArrayList(Word) = .empty;
    var text: Writer.Allocating = .init(allocator);
    defer verses.deinit(allocator);
    defer words.deinit(allocator);
    defer text.deinit();

    var token_count: usize = 0;
    var annotation_skip = false;
    var previous_word: ?*Word = null;

    while (true) {
        if (token_count > max_token_guard) break;
        const t = nextToken(allocator, io, reader) catch |e| {
            err("Failed reading {s} module. '{s}' {any}", .{
                @tagName(reader.module()),
                reader.debug_slice(),
                e,
            });
            return e;
        };
        if (annotation_skip == true and t != .variant_end) {
            continue;
        }

        switch (t) {
            .paragraph => {
                if (text.written().len == 0) continue;
                try paragraphs.append(allocator, .{
                    .text = if (text.written().len == 0) "" else try allocator.dupe(u8, text.written()),
                    .verses = if (verses.items.len == 0) &.{} else try verses.toOwnedSlice(allocator),
                    .words = if (words.items.len == 0) &.{} else try words.toOwnedSlice(allocator),
                });
                text.clearRetainingCapacity();
                verses = .empty;
                words = .empty;
                previous_word = null;
            },
            .verse => {
                if (text.written().len > 0) try text.writer.writeByte(' ');
                const ref = t.verse;
                if (ref.verse == 1) {
                    try text.writer.print("{d}:{d}", .{
                        ref.chapter,
                        ref.verse,
                    });
                } else {
                    try text.writer.print("{d}", .{
                        ref.verse,
                    });
                }
                //try text.appendSlice(allocator, try reader.value());
                try verses.append(allocator, .{
                    .reference = t.verse,
                    .paragraph = @as(u32, @intCast(paragraphs.items.len)),
                    .index = text.written().len,
                });
                try all_verses.append(allocator, .{
                    .reference = t.verse,
                    .paragraph = @as(u32, @intCast(paragraphs.items.len)),
                    .index = text.written().len,
                });
                previous_word = null;
            },
            .word => {
                // word token  text is a slice of a temporary buffer.
                // append word bytes to paragraph along with `Word`
                // index/slice pointers to the word.
                if (previous_word) |word| {
                    if (word.parsing == Parsing.default and module != .bsb) {
                        std.log.err("Previous word missing parsing: {s} ___ {s}", .{
                            word.text(text.written()),
                            t.word.text,
                        });
                    }
                }

                if (text.written().len > 0) try text.writer.writeByte(' ');
                const i = text.written().len;
                try text.writer.writeAll(t.word.text);

                if (t.word.text.len > std.math.maxInt(u16)) {
                    err("Invalid word length: {d}", .{t.word.text.len});
                }
                if (t.word.word.len > std.math.maxInt(u16)) {
                    err("Invalid word length: {d}", .{t.word.word.len});
                }
                if (t.word.word.len > t.word.text.len) {
                    err("Invalid word length: {d} > {d}", .{ t.word.word.len, t.word.text.len });
                }
                const word = try words.addOne(allocator);
                const text_start: u16 = @as(u16, @intCast(i));
                const text_end: u16 = text_start + @as(u16, @intCast(t.word.text.len));
                const word_start: u16 = text_start + @as(u16, @intCast(t.word.word.ptr - t.word.text.ptr));
                const word_end: u16 = word_start + @as(u16, @intCast(t.word.word.len));
                word.* = .{
                    .text_start = text_start,
                    .text_end = text_end,
                    .word_start = word_start,
                    .word_end = word_end,
                    .parsing = .default,
                };
                previous_word = word;
            },
            .strongs => {
                //
            },
            .parsing => {
                if (previous_word) |word| {
                    word.parsing = t.parsing;
                    //debug("add parsing {s} <- {f}", .{ word.word(text.written()), t.parsing });
                } else {
                    err("found parsing token '{f}' without preceeding word.", .{t.parsing});
                }
            },
            .variant_end => {
                previous_word = null;
                annotation_skip = false;
            },
            .variant_mark, .variant_alt => {
                annotation_skip = true;
                previous_word = null;
            },
            .eof => {
                if (text.written().len > 0) {
                    try paragraphs.append(allocator, .{
                        .text = if (text.written().len == 0) "" else try allocator.dupe(u8, text.written()),
                        .verses = if (verses.items.len == 0) &.{} else try verses.toOwnedSlice(allocator),
                        .words = if (words.items.len == 0) &.{} else try words.toOwnedSlice(allocator),
                    });
                    text.clearRetainingCapacity();
                    verses = .empty;
                    words = .empty;
                }
                break;
            },
            .unknown => {
                unreachable;
            },
            .invalid_token => {
                err(
                    "Failed reading {s} module. '{s}' invalid_token",
                    .{ @tagName(reader.module()), reader.debug_slice() },
                );
                return error.UnexpectedCharacter;
            },
        }
        token_count += 1;
    }

    debug("found {d} tokens, {d} paragraphs, {d} verses in {s} module data", .{
        token_count,
        paragraphs.items.len,
        all_verses.items.len,
        @tagName(reader.module()),
    });

    const p = try paragraphs.toOwnedSlice(allocator);
    errdefer allocator.free(p);
    const v = try all_verses.toOwnedSlice(allocator);
    return .{
        .module = module,
        .paragraphs = p,
        .verses = v,
    };
}

/// Output a module in a plain human readable text format.
pub fn saveText(
    self: *Module,
    allocator: Allocator,
    io: std.Io,
    folder: *Dir,
) (Allocator.Error || File.OpenError || Writer.Error)!void {
    const filename = try allocator.print("{t}.txt", .{self.module});
    defer allocator.free(filename);
    info("outputting text module {t} to {s}", .{ self.module, filename });

    const file = try folder.createFile(io, filename, .{ .truncate = true });
    defer file.close(io);
    var buffer: [1024 * 5]u8 = undefined;
    var out = file.writer(io, &buffer);
    var writer = &out.interface;

    var reference: Reference = .unknown;
    for (self.paragraphs) |paragraph| {
        if (paragraph.verses.len > 0) {
            if (reference.book != paragraph.verses[0].reference.book) {
                debug("generating next paragraph.verses={d} for {s} ({any})", .{
                    paragraph.verses.len,
                    filename,
                    paragraph.verses[0].reference.module,
                });
                reference = paragraph.verses[0].reference;
                const book_info = reference.book.info();
                try writer.print("# {s}", .{book_info.english});
                try writer.writeAll("\n\n");
            }
        }
        try writer.writeAll(paragraph.text);
        try writer.writeAll("\n\n");
    }
    try writer.flush();
    debug("generated {s}", .{filename});
}

/// Save the module in a binary format.
pub fn saveBinary(
    self: *const Module,
    allocator: Allocator,
    io: std.Io,
    folder: *Dir,
) (Writer.Error || File.OpenError || Allocator.Error)!void {
    const filename = try allocator.print("{t}.bin", .{self.module});
    defer allocator.free(filename);
    info("outputting binary module {t} to {s}", .{ self.module, filename });

    const file = try folder.createFile(io, filename, .{ .truncate = true });
    defer file.close(io);

    var buffer: [1024 * 5]u8 = undefined;
    var out = file.writer(io, &buffer);
    var writer = &out.interface;

    try self.writeBinary(writer);
    try writer.flush();

    debug("generated {s}", .{filename});
}

/// Write the module to a writer in binary format.
fn writeBinary(
    self: *const Module,
    writer: *Writer,
) Writer.Error!void {
    var header: [6]u8 = undefined;
    header[0] = @as(u8, @intCast(praxis.random.random(255)));
    header[1] = @as(u8, @intCast(praxis.random.random(255)));
    header[2] = @as(u8, @intCast(praxis.random.random(255)));
    header[3] = header[0] ^ 99;
    header[4] = header[1] ^ 109;
    header[5] = header[2] ^ 213;
    try writer.writeAll(&header);
    try writer.writeByte(1);

    try writer.writeInt(u16, @as(u16, @backingInt(self.module)), .little);
    try writer.writeInt(u32, @as(u32, @intCast(self.paragraphs.len)), .little);

    for (self.paragraphs) |paragraph| {
        try paragraph.writeBinary(writer);
    }
}

/// Read a binary module file
pub fn loadBinary(
    gpa: Allocator,
    io: std.Io,
    file: *File,
) (File.OpenError || Reader.Error || Error || Allocator.Error)!Module {
    var buffer: [1024 * 5]u8 = undefined;
    var reader = file.reader(io, &buffer);
    return readBinary(gpa, &reader.interface);
}

pub fn readBinary(
    gpa: Allocator,
    reader: *Reader,
) (Reader.Error || Error || Allocator.Error)!Module {
    var header: [6]u8 = undefined;
    try reader.readSliceAll(&header);

    const version = try reader.takeByte();
    if (version != 1) return Error.InvalidModuleVersion;
    const module: praxis.Module = @fromBackingInt(@intCast(try reader.takeInt(u16, .little)));

    const paragraph_counter: u32 = try reader.takeInt(u32, .little);
    if (paragraph_counter == 0) return Error.InvalidModuleData;

    debug("Reading version={d} module={t} paragraphs={d}", .{ version, module, paragraph_counter });

    var i: usize = 0;
    var verse_counter: usize = 0;
    const paragraphs: []Paragraph = try gpa.alloc(Paragraph, paragraph_counter);
    errdefer gpa.free(paragraphs);
    errdefer for (0..i) |x| paragraphs[x].deinit(gpa);
    while (i < paragraph_counter) : (i += 1) {
        paragraphs[i] = try Paragraph.readBinary(gpa, reader, module, @intCast(i));
        verse_counter += paragraphs[i].verses.len;
        //debug("read paragraph {d}/{d} {s}", .{ i, paragraph_counter, paragraphs[i].text });
    }

    var verses: []Verse = try gpa.alloc(Verse, verse_counter);
    errdefer gpa.free(paragraphs);
    var index: usize = 0;
    for (paragraphs) |paragraph| {
        @memcpy(verses[index .. index + paragraph.verses.len], paragraph.verses);
        index += paragraph.verses.len;
    }

    return .{
        .module = module,
        .paragraphs = paragraphs,
        .verses = verses,
    };
}

/// Return the slice of verses that match a particular reference.
pub fn search(self: *const Module, ref: Reference) []Verse {
    var start: usize = 0;
    while (start < self.verses.len) : (start += 1) {
        if (ref.match(&self.verses[start].reference) != .gt) break;
    }
    if (start == self.verses.len) return &.{};
    var end: usize = start;
    while (end < self.verses.len) : (end += 1) {
        if (ref.match(&self.verses[end].reference) != .eq) break;
    }
    return self.verses[start..end];
}

/// Check if a reference exists. Returns true
/// if `search(ref)` would return content.
pub fn exists(self: *const Module, ref: Reference) bool {
    var start: usize = 0;
    while (start < self.verses.len) : (start += 1) {
        if (ref.match(&self.verses[start].reference) != .gt) break;
    }
    if (start == self.verses.len) return false;
    return ref.match(&self.verses[start].reference) == .eq;
}

pub const Error = error{
    InvalidModuleVersion,
    InvalidModuleData,
};

var previous: ?Token = null;
var next_carry: ?Token = null;

/// Ensure all chapter markers are preceeded by a paragraph.
fn nextToken(
    allocator: Allocator,
    io: std.Io,
    reader: anytype,
) (Dir.OpenError || Dir.ReadFileAllocError || Parsing.Error || Allocator.Error)!Token {
    if (next_carry) |n| {
        next_carry = null;
        previous = n;
        return n;
    }
    const next = try nextTokenParagraphOrdered(allocator, io, reader);
    if (previous != null and previous.? != .paragraph) {
        if (next == .verse and next.verse.verse == 1) {
            next_carry = next;
            previous = .{ .paragraph = {} };
            return previous.?;
        }
    }
    previous = next;
    return next;
}

var vp_carry: ?Token = null;

/// Ensure paragraph markers appear before their associated verse marker.
fn nextTokenParagraphOrdered(
    allocator: Allocator,
    io: std.Io,
    reader: anytype,
) (Dir.OpenError || Dir.ReadFileAllocError || Parsing.Error || Allocator.Error)!Token {
    if (vp_carry != null) {
        const t = vp_carry.?;
        vp_carry = null;
        return t;
    }
    const token: Token = try reader.next(allocator, io);
    if (token == .verse) {
        const next = try reader.next(allocator, io);
        if (next == .paragraph) {
            vp_carry = token;
            return next;
        } else {
            vp_carry = next;
            return token;
        }
    }
    return token;
}

/// A verse is a marker or bookmark into paragraphs of a module.
pub const Verse = struct {
    reference: Reference,

    /// Index to which paragraph in a module this verse points to.
    paragraph: u32,

    /// Index to which character in a paragraph this verse points to.
    index: usize,
};

/// A word is a slice of the paragraph text.
pub const Word = struct {
    /// The first character of a word with any preceeding or trailing punctuation.
    text_start: u16,
    /// The end of a word with any trailing punctuation.
    text_end: u16,

    /// The first character of the word, skipping any punctuation.
    word_start: u16,
    /// The end of the word, excluding any trailing punctuation.
    word_end: u16,

    /// User or module provided parsing
    parsing: praxis.Parsing,

    pub fn text(self: *const Word, data: []const u8) []const u8 {
        return data[self.text_start..self.text_end];
    }

    pub fn word(self: *const Word, data: []const u8) []const u8 {
        return data[self.word_start..self.word_end];
    }
};

/// A word is a slice of the paragraph text.
pub const ImportedWord = struct {
    /// Word from imported source, including any leading or trailing punctuation.
    text: []const u8,

    /// Word from imported source not including trailing or leading punctuation.
    word: []const u8,
};

pub const TokenType = enum {
    unknown,
    verse,
    word,
    strongs,
    parsing,
    paragraph,
    variant_mark,
    variant_alt,
    variant_end,
    invalid_token,
    eof,
};

pub const Token = union(TokenType) {
    unknown: void,
    verse: Reference,
    word: ImportedWord,
    strongs: [2]u16,
    parsing: praxis.Parsing,
    paragraph: void,
    variant_mark: void,
    variant_alt: void,
    variant_end: void,
    invalid_token: []const u8,
    eof: void,
};

pub fn load_file_bytes(
    allocator: Allocator,
    io: std.Io,
    dir: Dir,
    filename: []const u8,
) Dir.ReadFileAllocError![]u8 {
    return try dir.readFileAlloc(io, filename, allocator, .unlimited);
}

pub fn remove_bom(data: []u8) []u8 {
    if (data.len >= 3) {
        if (data[0] == 239 and data[1] == 187 and data[2] == 191) {
            return data[3..];
        }
    }
    return data;
}

pub fn extract_book_from_filename(filename: []const u8) praxis.Book {
    var i: usize = 0;
    while (i < filename.len and filename[i] != '_' and filename[i] != '-')
        i += 1;
    i += 1;
    if (i >= filename.len) {
        err("Unable to convert filename {s} into book name.", .{
            filename,
        });
        return praxis.Book.unknown;
    }

    var j: usize = i;
    while (j < filename.len and filename[j] != '.' and filename[j] != '-')
        j += 1;

    const book_info = praxis.Book.parse(filename[i..j]);
    if (book_info == .unknown) {
        err("Unable to convert filename {s} value {s} into book name.", .{
            filename,
            filename[i..j],
        });
    }
    return book_info;
}

test "load_save_binary" {
    const Byzantine = @import("Byzantine.zig");
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp_folder = std.testing.tmpDir(.{});
    defer tmp_folder.cleanup();
    var folder = tmp_folder.dir;

    // Create a binary module
    var reader = try Byzantine.reader().init(gpa, io, true);
    defer reader.deinit(gpa);
    var module = try Module.import(gpa, io, &reader);
    defer module.deinit(gpa);
    try module.saveBinary(gpa, io, &folder);

    {
        try expectEqual(23, module.search(.{ .book = .matthew, .chapter = 2 }).len);
        try expectEqual(0, module.search(.{ .book = .matthew, .chapter = 40 }).len);
        try expectEqual(true, module.exists(.{ .book = .matthew, .chapter = 2 }));
        try expectEqual(false, module.exists(.{ .book = .matthew, .chapter = 40 }));
        const v = module.search(.{ .book = .john, .chapter = 1, .verse = 1 });
        try expectEqual(1, v.len);
        try expectEqual(589, v[0].paragraph);
        try expectEqual(253, module.paragraphs[v[0].paragraph].words.len);
        const p = module.paragraphs[v[0].paragraph];
        const w = p.words[1];
        try expectEqualStrings("ἀρχῇ", w.word(p.text));
        try expectEqual(.noun, w.parsing.part_of_speech);

        const last_paragraph = module.paragraphs[module.paragraphs.len - 1];
        try expectEqualStrings("Ἡ", last_paragraph.words[0].word(last_paragraph.text));
    }

    // Load the binary module
    const filename = try gpa.print("{t}.bin", .{module.module});
    defer gpa.free(filename);
    var file = folder.openFile(io, filename, .{ .mode = .read_only }) catch |e| {
        err("Error {t} opening {s}", .{ e, filename });
        return e;
    };
    defer file.close(io);

    var module2 = try Module.loadBinary(gpa, io, &file);
    defer module2.deinit(gpa);

    // Check the re-loaded contents
    try expectEqual(module.paragraphs.len, module2.paragraphs.len);
    try expectEqual(module.verses.len, module2.verses.len);

    {
        try expectEqual(23, module2.search(.{ .book = .matthew, .chapter = 2 }).len);
        try expectEqual(0, module2.search(.{ .book = .matthew, .chapter = 40 }).len);
        try expectEqual(true, module2.exists(.{ .book = .matthew, .chapter = 2 }));
        try expectEqual(false, module2.exists(.{ .book = .matthew, .chapter = 40 }));
        const v = module2.search(.{ .book = .john, .chapter = 1, .verse = 1 });
        try expectEqual(1, v.len);
        try expectEqual(589, v[0].paragraph);
        try expectEqual(253, module2.paragraphs[v[0].paragraph].words.len);
        const p = module2.paragraphs[v[0].paragraph];
        const w = p.words[1];
        try expectEqualStrings("ἀρχῇ", w.word(p.text));
        try expectEqual(.noun, w.parsing.part_of_speech);
    }
}

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const File = std.Io.File;
const Dir = std.Io.Dir;
const Reader = std.Io.Reader;
const Writer = std.Io.Writer;

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const err = std.log.scoped(.modules).err;
const info = std.log.scoped(.modules).info;
const debug = std.log.scoped(.modules).debug;

const praxis = @import("praxis");
const Reference = praxis.Reference;
const Parsing = praxis.Parsing;
const Book = praxis.Book;

const Paragraph = @import("Paragraph.zig");
