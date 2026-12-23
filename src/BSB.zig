const filename = "bsb_tables.tsv";
const folder = "resources/bsb";

pub fn reader() type {
    return struct {
        const Self = @This();
        data: []u8,
        parser: BereanParser,
        verbose: bool,

        pub fn init(
            allocator: Allocator,
            io: std.Io,
            verbose: bool,
        ) (std.mem.PrintError || Dir.OpenError || Dir.ReadFileAllocError)!Self {
            const dir = try Dir.cwd().openDir(io, folder, .{});
            const data = try load_file_bytes(allocator, io, dir, filename);
            defer allocator.free(data);
            const data_nfc = try Normalize.nfc(allocator, data);
            defer data_nfc.deinit(allocator);
            const buffer = try allocator.dupe(u8, data_nfc.slice);
            return .{
                .data = buffer,
                .parser = try BereanParser.init(allocator, modules.remove_bom(buffer)),
                .verbose = verbose,
            };
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            self.parser.deinit(allocator);
            allocator.free(self.data);
            self.* = undefined;
        }

        pub fn next(self: *Self, _: Allocator, _: std.Io) Parsing.Error!Token {
            return self.parser.next();
        }

        pub fn module(_: *Self) praxis.Module {
            return praxis.Module.bsb;
        }

        pub fn debug_slice(self: *Self) []const u8 {
            return self.parser.debug_slice();
        }
    };
}

const BereanParser = struct {
    /// This is a pointer to the data buffer that is advanced as we read.
    data: []u8 = "",

    /// A pointer to the original buffer.
    original: []const u8 = "",

    // The Berean data file is 23 tab separated fields per line.
    field: usize = 0,
    line: usize = 0,

    current_verse: Reference = .unknown,

    queue: std.Deque(Token) = .empty,

    /// Reads token from the input data byte array. The array may
    /// be destructively modified in the process of reading it.
    pub fn init(gpa: Allocator, data: []u8) Allocator.Error!BereanParser {
        return .{
            .data = data[0..data.len],
            .original = data,
            .line = 0,
            .field = 0,
            .queue = try .initCapacity(gpa, 50),
            .current_verse = .{
                .module = .bsb,
                .book = .unknown,
                .chapter = 0,
                .verse = 0,
                .word = 0,
            },
        };
    }

    pub fn deinit(self: *BereanParser, gpa: Allocator) void {
        self.queue.deinit(gpa);
    }

    pub fn next(self: *BereanParser) Parsing.Error!Token {
        if (self.queue.popFront()) |token| {
            return token;
        }

        if (self.data.len == 0) return .eof;

        // If first column is "BCV" this is a header row, skip it.
        var first = self.readField();
        if (std.mem.eql(u8, "Heb Sort", first)) {
            self.skipFields(22);
            first = self.readField();
        }

        // Read a row
        self.skipFields(7);
        const parsingString = self.readField();
        self.skipFields(1);
        const strongsHeb = self.readField();
        const strongsGreek = self.readField();
        const verse = self.readField();
        self.skipFields(2);
        const paragraph = self.readField();
        self.skipFields(1);
        const begin_quote = self.readField();
        var text = self.readField();
        const punctuation = self.readField();
        const end_quote = self.readField();
        self.skipFields(2);

        if (paragraph.len > 0)
            self.queue.pushBackAssumeCapacity(.{ .paragraph = {} });

        // Empty line has no data, skip it
        if (text.len == 0) return self.next();

        // If line has no English data, skip it
        if (text.len == 1 and (text[0] == '-' or text[0] == '.'))
            return self.next();

        // If line has no English data, skip it
        if (std.mem.eql(u8, text, ". . ."))
            return self.next();
        if (std.mem.eql(u8, text, "vvv"))
            return self.next();

        if (verse.len > 0) {
            if (praxis.parse_reference(verse)) |reference| {
                if (self.current_verse.verse != reference.verse or self.current_verse.chapter != reference.chapter) {
                    self.current_verse = reference;
                    self.current_verse.module = .bsb;
                    self.queue.pushBackAssumeCapacity(.{ .verse = reference });
                }
            } else |f| {
                std.log.err("Failed parsing verse {q} on line {d}. {any}", .{ verse, self.line, f });
                self.queue.pushBackAssumeCapacity(.{ .invalid_token = verse });
            }
        }

        if (text.len > 0) {
            const word = text;
            // Move any punctuation in the backing tsv data
            // up against the actual text field.
            for (punctuation) |i| {
                text.len += 1;
                text[text.len - 1] = i;
            }
            if (end_quote.len > 0) {
                @branchHint(.unlikely);
                for (end_quote) |i| {
                    text.len += 1;
                    text[text.len - 1] = i;
                }
            }
            if (begin_quote.len > 0) {
                @branchHint(.unlikely);
                for (0..begin_quote.len) |i| {
                    text.ptr -= 1;
                    text.len += 1;
                    text[0] = begin_quote[begin_quote.len - 1 - i];
                }
            }
            std.log.info("append {q}+{q}+{q}+{q} = {q}", .{ begin_quote, word, punctuation, end_quote, text });
            self.queue.pushBackAssumeCapacity(.{ .word = .{
                .text = text,
                .word = word,
            } });
        }

        if (strongsHeb.len > 0) {
            if (std.fmt.parseInt(u16, strongsHeb, 10)) |value| {
                self.queue.pushBackAssumeCapacity(.{ .strongs = .{ value, 0 } });
            } else |e| {
                std.log.err("invalid strongs Hebrew number: {s} {t} line={d}", .{
                    strongsGreek,
                    e,
                    self.line,
                });
                self.queue.pushBackAssumeCapacity(.{ .invalid_token = strongsHeb });
            }
        }
        if (strongsGreek.len > 0) {
            if (std.fmt.parseInt(u16, strongsGreek, 10)) |value| {
                self.queue.pushBackAssumeCapacity(.{ .strongs = .{ value, 0 } });
            } else |e| {
                std.log.err("invalid strongs Greek number: {s} {t} line={d}", .{
                    strongsGreek,
                    e,
                    self.line,
                });
                self.queue.pushBackAssumeCapacity(.{ .invalid_token = strongsGreek });
            }
        }

        //if (parsingString.len > 0) {
        //    if (Byzantine.parse(parsingString)) |parsing| {
        //        self.queue.pushBackAssumeCapacity(.{ .parsing = parsing });
        //    } else |f| {
        //        std.log.err("Faild parsing {s}. {any}", .{ parsingString, f });
        //        self.queue.pushBackAssumeCapacity(.{ .invalid_token = parsingString });
        //    }
        //}
        _ = parsingString;

        return self.queue.popFront() orelse .eof;
    }

    pub fn skipFields(self: *BereanParser, count: u8) void {
        for (0..count) |_| {
            _ = self.readField();
        }
    }

    pub fn skipField(self: *BereanParser) void {
        _ = self.readField();
    }

    pub fn readField(self: *BereanParser) []u8 {
        while (self.data.len > 0 and self.data[0] == ' ') {
            self.data = self.data[1..];
        }

        var value: []u8 = self.data;
        value.len = 0;
        var end: usize = 0;

        // Read characters until we hit end of field or end of line.
        while (self.data.len > 0) {
            if (is_eol(self.data[0])) break;
            if (self.data[0] == '\t') break;
            if (self.data[0] != ' ') end = value.len + 1;
            value.len += 1;
            self.data = self.data[1..];
        }
        value.len = end;

        // Special handling for greek end of quote character
        //if (std.mem.endsWith(u8, value, "’")) {
        //    const a = "᾽";
        //    value[value.len - 3] = a[0];
        //    value[value.len - 2] = a[1];
        //    value[value.len - 1] = a[2];
        //}

        if (self.data.len > 0) {
            if (self.data[0] == '\t') {
                self.field += 1;
                self.data = self.data[1..];
            } else if (self.data[0] == '\n') {
                self.line += 1;
                self.field = 0;
                self.data = self.data[1..];
                if (self.data.len > 0 and self.data[0] == '\r')
                    self.data = self.data[1..];
            } else if (self.data[0] == '\r') {
                self.line += 1;
                self.field = 0;
                self.data = self.data[1..];
                if (self.data.len > 0 and self.data[0] == '\n')
                    self.data = self.data[1..];
            }
        }
        return value;
    }

    pub fn debug_slice(self: *BereanParser) []const u8 {
        if (self.data.len == 0) return "";
        const show = @min(20, self.data.len);
        return self.data[0..show];
    }
};

inline fn remove_punctuation(text: []const u8) []const u8 {
    var word = text;
    while (word.len > 0 and is_punctuation(word[word.len - 1])) {
        word.len -= 1;
    }
    return text[0..word.len];
}

fn is_eol(c: u8) bool {
    return c == '\n' or c == '\r' or c == 0;
}

// Conservatively only accept punctuation we have seen in data sources.
fn is_punctuation(c: u8) bool {
    return c == ':' or c == '.' or c == ',' or c == ';' or c == '-';
}

test "basic" {
    var data = ("999999\t78168\t615114\t26046\tGreek\tἘν\tἘν\tEn\tPrep\tPreposition\t\t1722\tJohn 1:1\t<p class=|hdg|>The Beginning\t<br /><span class=|cross|>(<a href =|../genesis/1.htm|>Genesis 1:1–2</a>; <a href =|../hebrews/11.htm|>Hebrews 11:1–3</a>)</span>\t<p class=|reg|>\t\t\t In \t\t\t\t\n" ++
        "999999\t78169\t615115\t26046\tGreek\tἀρχῇ\tἀρχῇ\tarchē\tN-DFS\tNoun - Dative Feminine Singular\t\t746\t\t\t\t\t\t\t [the] beginning \t\t\t\t\n" ++
        "999999\t78170\t615116\t26046\tGreek\tἦν\tἦν\tēn\tV-IIA-3S\tVerb - Imperfect Indicative Active - 3rd Person Singular\t\t1510\t\t\t\t\t\t\t was \t\t\t\t\n" ++
        "999999\t78171\t615117\t26046\tGreek\tὁ\tὁ\tho\tArt-NMS\tArticle - Nominative Masculine Singular\t\t3588\t\t\t\t\t\t\t the \t\t\t\t\n" ++
        "999999\t78172\t615118\t26046\tGreek\tΛόγος\tΛόγος\tLogos\tN-NMS\tNoun - Nominative Masculine Singular\t\t3056\t\t\t\t\t\t\"\t Word \t,\t\"\t\t\n" ++
        "999999\t78181\t615130\t26046\tGreek\tΘεὸς\tΘεὸς\tTheos\tN-NMS\tNoun - Nominative Masculine Singular\t\t2316\t\t\t\t\t\t\t God \t.\t\t\t\n" ++
        "999999\t78185\t615131\t26046\tGreek\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\n" ++
        "999999\t78186\t615132\t26046\tGreek\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\n" ++
        "999999\t78187\t615133\t26046\tGreek\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\n" ++
        "18\t0\t18\t2\tHebrew\tוְהָאָ֗רֶץ\tוְהָאָ֗רֶץ\twə·hā·’ā·reṣ\tConj-w, Art | N-fs\tConjunctive waw, Article | Noun - feminine singular\t776\t\tGenesis 1:2\t\t\t<p class=|reg|>\t\t\t Now the earth \t\t\t\t\n" ++
        "19\t0\t19\t2\tHebrew\tהָיְתָ֥ה\tהָיְתָ֥ה\thā·yə·ṯāh\tV-Qal-Perf-3fs\tVerb - Qal - Perfect - third person feminine singular\t1961\t\t\t\t\t\t\t\t was \t\t\t\t\n" ++
        "20\t0\t20\t2\tHebrew\tתֹ֙הוּ֙\tתֹ֙הוּ֙\tṯō·hū\tN-ms\tNoun - masculine singular\t8414\t\t\t\t\t\t\t\t formless \t\t\t\t\n" ++
        "21\t0\t21\t2\tHebrew\tוָבֹ֔הוּ\tוָבֹ֔הוּ\twā·ḇō·hū\tConj-w | N-ms\tConjunctive waw | Noun - masculine singular\t922\t\t\t\t\t\t\t\t and void \t,\t\t\t\n").*;

    var p = try BereanParser.init(std.testing.allocator, &data);
    defer p.deinit(std.testing.allocator);

    var v = try ev(.paragraph, try p.next());
    v = try ev(.verse, try p.next());
    try ee(.john, v.verse.book);
    try ee(1, v.verse.chapter);
    try ee(1, v.verse.verse);
    v = try ev(.word, try p.next());
    try expectEqualStrings("In", v.word.word);
    v = try ev(.strongs, try p.next());
    try ee(1722, v.strongs[0]);
    try ee(0, v.strongs[1]);
    //v = try ev(.parsing, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("[the] beginning", v.word.word);
    v = try ev(.strongs, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("was", v.word.word);
    try expectEqualStrings("was", v.word.text);
    v = try ev(.strongs, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("the", v.word.word);
    v = try ev(.strongs, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("Word", v.word.word);
    try expectEqualStrings("\"Word,\"", v.word.text);
    v = try ev(.strongs, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("God", v.word.word);
    v = try ev(.strongs, try p.next());
    v = try ev(.paragraph, try p.next());
    v = try ev(.verse, try p.next());
    try ee(.genesis, v.verse.book);
    try ee(1, v.verse.chapter);
    try ee(2, v.verse.verse);
    v = try ev(.word, try p.next());
    try expectEqualStrings("Now the earth", v.word.word);
    v = try ev(.strongs, try p.next());
    try ee(776, v.strongs[0]);
    try ee(0, v.strongs[1]);
    v = try ev(.word, try p.next());
    try expectEqualStrings("was", v.word.word);
    v = try ev(.strongs, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("formless", v.word.word);
    v = try ev(.strongs, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("and void", v.word.word);
    v = try ev(.strongs, try p.next());
}

const std = @import("std");
const Allocator = std.mem.Allocator;
const Dir = std.Io.Dir;

const praxis = @import("praxis");
const Reference = praxis.Reference;
const Byzantine = praxis.Byzantine;
const Parsing = praxis.Parsing;

const modules = @import("Module.zig");
const Token = modules.Token;
const load_file_bytes = modules.load_file_bytes;

const Normalize = @import("Normalize");

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const ee = std.testing.expectEqual;
const ev = @import("test.zig").ev;
