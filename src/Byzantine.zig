pub const folder = "resources/byzantine";

const files = [_][]const u8{
    "01_MAT", "02_MAR", "03_LUK", "04_JOH", "05_ACT", "06_ROM", "07_1CO",
    "08_2CO", "09_GAL", "10_EPH", "11_PHP", "12_COL", "13_1TH", "14_2TH",
    "15_1TI", "16_2TI", "17_TIT", "18_PHM", "19_HEB", "20_JAM", "21_1PE",
    "22_2PE", "23_1JO", "24_2JO", "25_3JO", "26_JUD", "27_REV",
};

pub fn reader() type {
    return struct {
        const Self = @This();
        parser_parsed: ByzParser,
        data: []u8,
        parser_text: ByzParser,
        data2: []u8,
        files_index: usize = 0,
        carryover_token: Token = .unknown,
        verbose: bool = false,

        pub fn init(
            allocator: Allocator,
            io: std.Io,
            verbose: bool,
        ) (std.mem.PrintError || Dir.OpenError || Dir.ReadFileAllocError)!Self {
            var buf: [50]u8 = undefined;
            const dir = try Dir.cwd().openDir(io, folder, .{});

            const book = extract_book_from_filename(files[0]);

            var filename = try bufPrint(&buf, "{s}.BP5", .{files[0]});
            const data = try load_file_bytes(allocator, io, dir, filename);
            errdefer allocator.free(data);
            const parser_parsed = ByzParser.init(data, book);

            filename = try bufPrint(&buf, "{s}.TXT", .{files[0]});
            const data2 = try load_file_bytes(allocator, io, dir, filename);
            errdefer allocator.free(data2);
            const parser_text = ByzParser.init(data2, book);

            if (verbose)
                debug("reading book {s}", .{@tagName(book)});

            return .{
                .data = data,
                .parser_parsed = parser_parsed,
                .data2 = data2,
                .parser_text = parser_text,
                .files_index = 0,
                .carryover_token = .unknown,
                .verbose = verbose,
            };
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            allocator.free(self.data);
            allocator.free(self.data2);
            self.* = undefined;
        }

        // Read `parser_text` tokens for paragraph and accentation,
        // supplimented by `parser_parsed` tokens for parsing data.
        pub fn next(
            self: *Self,
            allocator: Allocator,
            io: std.Io,
        ) (Parsing.Error || Dir.ReadFileAllocError)!Token {
            var token: Token = .{ .unknown = {} };

            if (self.carryover_token == .unknown) {
                token = try self.parser_parsed.next();
            } else {
                token = self.carryover_token;
                self.carryover_token = .unknown;
                if (self.verbose)
                    debug("using the holdback BP5({s} {any})", .{
                        @tagName(token), token,
                    });
            }

            // Are there more files to continue into?
            if (token == .eof) {
                if (self.files_index >= files.len) return token;

                var buf: [50]u8 = undefined;
                const dir = try Dir.cwd().openDir(io, folder, .{});

                const book = extract_book_from_filename(files[self.files_index]);
                var filename = try bufPrint(&buf, "{s}.BP5", .{
                    files[self.files_index],
                });
                allocator.free(self.data);
                self.data = try load_file_bytes(allocator, io, dir, filename);
                errdefer allocator.free(self.data);
                self.parser_parsed = ByzParser.init(self.data, book);

                filename = try bufPrint(&buf, "{s}.TXT", .{
                    files[self.files_index],
                });
                allocator.free(self.data2);
                self.data2 = try load_file_bytes(allocator, io, dir, filename);
                errdefer allocator.free(self.data2);
                self.parser_text = ByzParser.init(self.data2, book);

                debug("reading book {s}", .{@tagName(book)});

                self.files_index += 1;
                token = try self.parser_parsed.next();
            }

            // Read our secondary file for paragraph markers and word accentation
            switch (token) {
                .verse => {
                    // Secondary parser should have the same verse marker for us
                    const paired_token = try self.parser_text.next();
                    switch (paired_token) {
                        .paragraph => {
                            // Text version of this file has paragraph before verse,
                            // so return the paragraph and carry over the token.
                            self.carryover_token = token;
                            if (self.verbose)
                                debug("send TXT({s}) before BP5({s})", .{
                                    @tagName(paired_token),
                                    @tagName(token),
                                });
                            return paired_token;
                        },
                        .verse => {
                            // Text version of this file has matching verse so just
                            // return it.
                            if (self.verbose)
                                debug("verse BP5({s} {any}) aligns TXT({any})", .{
                                    @tagName(token),
                                    token,
                                    paired_token,
                                });
                            return paired_token;
                        },
                        else => {
                            err("Verse marker misalignment. {s} BP5({any}) TXT({any})", .{
                                @tagName(token.verse.book),
                                token.verse,
                                paired_token,
                            });
                            @panic("Verse misalignment.");
                        },
                    }
                },
                .word => {
                    // Secondary parser should have the same word for us, but
                    // it might be a paragraph.
                    const paired_token = try self.parser_text.next();
                    switch (paired_token) {
                        .paragraph => {
                            if (self.verbose)
                                debug("holdback BP5({s} {s}) send TXT({s})", .{
                                    @tagName(token),
                                    token.word.word,
                                    @tagName(paired_token),
                                });
                            self.carryover_token = token;
                            return paired_token;
                        },
                        .word => {
                            if (self.verbose)
                                debug("BP5({s} {s}) aligns to TXT({s} {s})", .{
                                    @tagName(token),
                                    token.word.word,
                                    @tagName(paired_token),
                                    paired_token.word.word,
                                });
                            return paired_token;
                        },
                        else => {
                            @panic("Expected word in TXT file");
                        },
                    }
                },
                .variant_alt, .variant_end, .variant_mark => {
                    // Should not be sent
                    unreachable;
                },
                .eof => {
                    // Already handled above
                    unreachable;
                },
                .strongs, .parsing, .paragraph, .invalid_token, .unknown => return token,
            }

            return token;
        }

        pub fn module(_: *Self) praxis.Module {
            return praxis.Module.byzantine;
        }

        pub fn debug_slice(self: *Self) []const u8 {
            return self.parser_parsed.debug_slice();
        }
    };
}

const ByzParser = struct {
    /// This is a pointer to the data buffer that is advanced as we read.
    data: []const u8 = "",

    /// A pointer to the original buffer.
    original: []const u8 = "",

    /// Cache a greek betacode decoding
    greek_buffer: [praxis.max_word_size]u8,

    /// Internal state tracking of variant markers.
    variant: u8 = 0,

    current_reference: Reference = .unknown,

    /// Reads token from the input data byte array. The array may
    /// be destructively modified in the process of reading it.
    pub fn init(data: []const u8, book: praxis.Book) ByzParser {
        return .{
            .data = data,
            .original = data,
            .variant = 0,
            .greek_buffer = undefined,
            .current_reference = .{
                .module = .byzantine,
                .book = book,
                .chapter = 0,
                .verse = 0,
                .word = 0,
            },
        };
    }

    pub fn next(self: *ByzParser) Parsing.Error!Token {
        const lines = self.skip_space();
        if (lines > 1) {
            return .{ .paragraph = {} };
        }
        if (self.data.len == 0) return .{ .eof = {} };
        var value = self.data;

        // If we see a digit, it is the start of a strongs number
        // or the start of a verse reference.
        if (is_ascii_digit(self.data[0])) {
            var x: u16 = 0;
            while (self.data.len > 0 and is_ascii_digit(self.data[0])) {
                x = (x * 10) + (self.data[0] - '0');
                self.advance();
            }
            if (self.data.len == 0 or !is_verse_divider(self.data[0])) {
                // It's a strongs number
                value.len = self.data.ptr - value.ptr;
                if (self.data.len == 0 or is_ascii_whitespace(self.data[0])) {
                    return .{ .strongs = [2]u16{ x, 0 } };
                }
                return .{ .invalid_token = value };
            } else {
                // More characters exist and its a verse divider.
                // It's a verse reference.
                var reference = self.current_reference;
                reference.chapter = x;
                x = 0;
                self.advance();
                if (!is_ascii_digit(self.data[0])) {
                    value.len = self.data.ptr - value.ptr;
                    return .{ .invalid_token = value };
                }
                while (self.data.len > 0 and is_ascii_digit(self.data[0])) {
                    x = (x * 10) + (self.data[0] - '0');
                    self.advance();
                }
                reference.verse = x;
                value.len = self.data.ptr - value.ptr;
                if (self.variant != 0) {
                    warn("Verse marker '{s}' encountered in variant.", .{value});
                }
                if (self.data.len == 0 or is_ascii_whitespace(self.data[0])) {
                    return .{ .verse = reference };
                }
                return .{ .invalid_token = value };
            }
        }

        // Is this a word?
        if (is_ascii_betacode_start(self.data[0])) {
            self.data = self.data[1..];
            while (self.data.len > 0 and is_ascii_betacode(self.data[0])) {
                self.advance();
            }

            // Grab ' at end of word to signify ellision
            if (self.data.len > 0 and self.data[0] == '\'') {
                self.data = self.data[1..];
            }
            value.len = self.data.ptr - value.ptr;

            if (value.len > std.math.maxInt(u8)) {
                err("word exceeds {d} bytes", .{std.math.maxInt(u8)});
                return .{ .invalid_token = value };
            }

            var greek = Betacode.toGreek(value, .tlg, &self.greek_buffer) catch |e| {
                err("invalid betacode {s}. {any}", .{ value, e });
                return .{ .invalid_token = value };
            };

            // Add any leftover punctuation to the `value` but not the word.
            const word_length = greek.len;
            while (self.data.len > 0 and is_punctuation(self.data[0])) {
                if (greek.len < self.greek_buffer.len) {
                    self.greek_buffer[greek.len] = self.data[0];
                    greek.len += 1;
                    value.len += 1;
                    self.data = self.data[1..];
                } else {
                    err("invalid betacode {s}. Word+punctuation too long", .{greek});
                    return .{ .invalid_token = value };
                }
            }

            if (self.data.len == 0 or is_eol(self.data[0]) or is_ascii_whitespace(self.data[0])) {
                return .{ .word = .{ .text = greek, .word = greek[0..word_length] } };
            }

            return .{ .invalid_token = value[0 .. value.len + 1] };
        }

        // Is it a paragraph mark?
        if (self.data[0] == '?') {
            self.advance();
            return .{ .paragraph = {} };
        }

        // Is this a parsing tag
        if (self.data[0] == '{') {
            self.advance();
            if (self.data.len > 1 and (self.data[0] == 'N' or
                self.data[0] == 'B' or self.data[0] == 'C' or
                self.data[0] == 'M' or self.data[0] == 'S' or
                self.data[0] == 'E') and is_ascii_whitespace(self.data[1]))
            {
                // B and N annotations can be skipped
                while (self.data.len > 0 and self.data[0] != '}') {
                    self.advance();
                }
                if (self.data.len > 0 and self.data[0] == '}') {
                    self.advance();
                }
                return self.next();
            }
            _ = self.skip_space();
            value = self.data;
            while (self.data.len > 0 and is_parsing_letter(self.data[0])) {
                self.advance();
            }
            value.len = self.data.ptr - value.ptr;
            if (value.len == 0) {
                return .{ .invalid_token = "ERR" };
            }
            _ = self.skip_space();
            if (self.data.len > 0 and self.data[0] == '}') {
                self.advance();
                if (value.len == 1 and is_paragraph_tag(value[0])) {
                    return .paragraph;
                }
                const parsing = praxis.Byzantine.parse(value) catch |e| {
                    err("invalid parsing {s}. {any}", .{ value, e });
                    return .{ .invalid_token = value };
                };
                return .{ .parsing = parsing };
            }
            return .{ .invalid_token = value };
        }

        // Is this a variant marker?
        if (self.data[0] == '|') {
            const c = self.data[0..1];
            self.advance();
            const tag: Token = switch (self.variant) {
                0 => .{ .variant_mark = {} },
                1 => .{ .variant_alt = {} },
                2 => .{ .variant_end = {} },
                else => .{ .invalid_token = c },
            };
            self.variant += 1;
            if (self.variant == 3) self.variant = 0;
            return tag;
        }

        return .{ .invalid_token = self.data[0..1] };
    }

    /// Pass over whitespace and comments. Return the number of lines skipped.
    /// two consecutive line endings might be considered a paragraph in some
    /// data files.
    fn skip_space(self: *ByzParser) usize {
        var cr: usize = 0;
        var lf: usize = 0;
        while (self.data.len > 0) {
            if (is_ascii_whitespace(self.data[0])) {
                if (self.data[0] == '\n') cr += 1;
                if (self.data[0] == '\r') lf += 1;
                self.advance();
                continue;
            }
            if (self.data[0] == '#') {
                while (self.data.len > 0 and !is_eol(self.data[0])) {
                    self.advance();
                }
                if (self.data[0] == '\n' and (self.data.len > 1 and self.data[1] == '\r')) {
                    self.advance();
                    self.advance();
                } else if (self.data[0] == '\r' and (self.data.len > 1 and self.data[1] == '\n')) {
                    self.advance();
                    self.advance();
                } else if (self.data.len > 0 and is_eol(self.data[0])) {
                    self.advance();
                }
                continue;
            }
            break;
        }
        return @max(cr, lf);
    }

    inline fn advance(self: *ByzParser) void {
        self.data.len -= 1;
        self.data.ptr += 1;
    }

    pub fn debug_slice(self: *ByzParser) []const u8 {
        if (self.data.len == 0) return "";
        const show = @min(20, self.data.len);
        return self.data[0..show];
    }
};

pub fn punctuation(word: ImportedWord) ?[]const u8 {
    if (word.word.len < word.text.len)
        return word.text[word.word.len..];
    return null;
}

fn is_ascii_whitespace(c: u8) bool {
    return (c <= 32);
}

fn is_eol(c: u8) bool {
    return c == '\n' or c == '\r';
}

fn is_ascii_digit(c: u8) bool {
    return (c >= '0' and c <= '9');
}

inline fn is_ascii_letter(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z');
}

inline fn is_ascii_betacode_start(c: u8) bool {
    return is_ascii_letter(c) or
        (c == '*' or c == '\\' or c == '/' or c == ')' or c == '(');
}

inline fn is_ascii_betacode(c: u8) bool {
    return is_ascii_betacode_start(c) or (c == '=' or c == '|' or c == '+');
}

fn is_parsing_letter(c: u8) bool {
    return is_ascii_letter(c) or is_ascii_digit(c) or c == '-';
}

fn is_verse_divider(c: u8) bool {
    return c == ':' or c == '.';
}

// Conservatively only accept punctuation we have seen in data sources.
fn is_punctuation(c: u8) bool {
    return c == ':' or c == '.' or c == ',' or c == ';' or c == '-';
}

fn is_paragraph_tag(c: u8) bool {
    return c == 'p' or c == 'P' or c == 'π' or c == 'Π';
}

test "basic" {
    var p = ByzParser.init(&"   22".*, .mark);
    _ = try ev(.strongs, try p.next());
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&"2  3".*, .mark);
    var v = try ev(.strongs, try p.next());
    try expectEqual(2, v.strongs[0]);
    v = try ev(.strongs, try p.next());
    try expectEqual(3, v.strongs[0]);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&"22 2:3 0".*, .mark);
    v = try ev(.strongs, try p.next());
    try expectEqual(22, v.strongs[0]);
    v = try ev(.verse, try p.next());
    try expectEqual(2, v.verse.chapter);
    try expectEqual(3, v.verse.verse);
    v = try ev(.strongs, try p.next());
    try expectEqual(0, v.strongs[0]);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&" 2:2 \t \r\n 2:3 0 \n ".*, .mark);
    _ = try ev(.verse, try p.next());
    _ = try ev(.verse, try p.next());
    v = try ev(.strongs, try p.next());
    try expectEqual(0, v.strongs[0]);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&" 2:2 \t \r\n  \n 2:3 0 \n ".*, .mark);
    _ = try ev(.verse, try p.next());
    _ = try ev(.paragraph, try p.next());
    _ = try ev(.verse, try p.next());
    v = try ev(.strongs, try p.next());
    try expectEqual(0, v.strongs[0]);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&" 2:2,   ".*, .mark);
    _ = try ev(.invalid_token, try p.next());

    p = ByzParser.init(&" 22,   ".*, .mark);
    _ = try ev(.invalid_token, try p.next());

    p = ByzParser.init(&" 2: ".*, .mark);
    _ = try ev(.invalid_token, try p.next());

    p = ByzParser.init(&"99 2: ".*, .mark);
    _ = try ev(.strongs, try p.next());
    _ = try ev(.invalid_token, try p.next());

    p = ByzParser.init(&"3:8 o logos 9 ".*, .mark);
    _ = try ev(.verse, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("ο", v.word.word);
    v = try ev(.word, try p.next());
    try expectEqualStrings("λογος", v.word.word);
    v = try ev(.strongs, try p.next());
    try expectEqual(9, v.strongs[0]);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&"3:8 o {N-NSM}".*, .mark);
    _ = try ev(.verse, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("ο", v.word.word);
    v = try ev(.parsing, try p.next());
    try expectEqual(try parse_tag("N-NSM"), v.parsing);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&"3:8 o {N-NSM} a".*, .mark);
    _ = try ev(.verse, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("ο", v.word.text);
    v = try ev(.parsing, try p.next());
    try expectEqual(try parse_tag("N-NSM"), v.parsing);
    v = try ev(.word, try p.next());
    try expectEqualStrings("α", v.word.word);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&"3:8 o {N-NSM".*, .mark);
    _ = try ev(.verse, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("ο", v.word.word);
    _ = try ev(.invalid_token, try p.next());

    p = ByzParser.init(&"3:8 o | logos | logon | hn.".*, .mark);
    _ = try ev(.verse, try p.next());
    _ = try ev(.word, try p.next());
    _ = try ev(.variant_mark, try p.next());
    _ = try ev(.word, try p.next());
    _ = try ev(.variant_alt, try p.next());
    _ = try ev(.word, try p.next());
    _ = try ev(.variant_end, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("ην", v.word.word);
    try expectEqualStrings("ην.", v.word.text);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&
        \\1:1 {p} o 3739 {R-NSN} hn 1510 5707 {V-IAI-3S} ap 575 {PREP} archv 746
        \\{N-GSF} o 3739 {R-ASN} akhkoamen 191 5754 {V-2RAI-1P-ATT}
    .*, .mark);
    _ = try ev(.verse, try p.next());
    _ = try ev(.paragraph, try p.next());
    _ = try ev(.word, try p.next());
    _ = try ev(.strongs, try p.next());

    // Skip N and B annotations
    p = ByzParser.init(&"BASILEU/EI E)PI\\ {N E)PI\\ > - } TH=S".*, .mark);
    v = try ev(.word, try p.next());
    try expectEqualStrings("βασιλεύει", v.word.word);
    //try expectEqualStrings("BASILEU/EI", v.word.word);
    v = try ev(.word, try p.next());
    try expectEqualStrings("ἐπὶ", v.word.text);
    try expectEqualStrings("ἐπὶ", v.word.word);
    v = try ev(.word, try p.next());
    try expectEqualStrings("τῆς", v.word.text);
    try expectEqualStrings("τῆς", v.word.word);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&"12:23 *OU(=TOS HN E)N A)RXH=| O\\S O\\N QEO/N. ? ".*, .mark);
    v = try ev(.verse, try p.next());
    _ = try expectEqual(12, v.verse.chapter);
    _ = try expectEqual(23, v.verse.verse);
    _ = try ev(.word, try p.next());
    _ = try ev(.word, try p.next());
    _ = try ev(.word, try p.next());
    _ = try ev(.word, try p.next());
    _ = try ev(.word, try p.next());
    _ = try ev(.word, try p.next());
    _ = try ev(.word, try p.next());
    _ = try ev(.paragraph, try p.next());
    _ = try ev(.eof, try p.next());

    // Skip N and B annotations
    p = ByzParser.init(&
        \\02.01 teknia 5040 {N-VPN} mou 1473 {P-1GS} tauta 3778 {D-APN} 
        \\grafw 1125 {V-PAI-1S} umin 4771 {P-2DP} ina 2443 {CONJ}
    .*, .mark);
    v = try ev(.verse, try p.next());
    try expectEqual(2, v.verse.chapter);
    try expectEqual(1, v.verse.verse);
    v = try ev(.word, try p.next());
    try expectEqualStrings("τεκνια", v.word.word);
    _ = try ev(.strongs, try p.next());
    const p1 = try p.next();
    _ = try ev(.parsing, p1);
    try expectEqual(.noun, p1.parsing.part_of_speech);
    try expectEqual(.neuter, p1.parsing.gender);
    v = try ev(.word, try p.next());
    try expectEqualStrings("μου", v.word.word);
    _ = try ev(.strongs, try p.next());
    _ = try ev(.parsing, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("ταυτα", v.word.word);
    _ = try ev(.strongs, try p.next());
    _ = try ev(.parsing, try p.next());
    v = try ev(.word, try p.next());
    try expectEqualStrings("γραφω", v.word.word);
    _ = try ev(.strongs, try p.next());
    v = try ev(.parsing, try p.next());
    try expectEqual(try parse_tag("V-PAI-1S"), v.parsing);
    v = try ev(.word, try p.next());
    try expectEqualStrings("υμιν", v.word.word);
    _ = try ev(.strongs, try p.next());
    v = try ev(.parsing, try p.next());
    try expectEqual(try parse_tag("P-2DP"), v.parsing);

    p = ByzParser.init(&"A)NQRW/PWN,".*, .mark);
    v = try ev(.word, try p.next());
    try expectEqualStrings("ἀνθρώπων", v.word.word);
    try expectEqualStrings("ἀνθρώπων,", v.word.text);
    try expectEqualStrings(",", punctuation(v.word).?);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&"O A)NQRW/PWN, ".*, .mark);
    v = try ev(.word, try p.next());
    try expectEqual(null, punctuation(v.word));
    v = try ev(.word, try p.next());
    try expectEqualStrings("ἀνθρώπων", v.word.word);
    try expectEqualStrings("ἀνθρώπων,", v.word.text);
    try expectEqualStrings(",", punctuation(v.word).?);
    _ = try ev(.eof, try p.next());

    p = ByzParser.init(&"KAT' O)/NAR E)FA/NH AU)TW=|,".*, .mark);
    v = try ev(.word, try p.next());
    try expectEqualStrings("κατ᾽", v.word.word);
    v = try ev(.word, try p.next());
    try expectEqualStrings("ὄναρ", v.word.word);
}

test "paragraph handling" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var parsing_data = "02.01 teknia, 5040 {N-VPN} mou 1473 {P-1GS}".*;
    var text_data = "02:01 ? TE)/KNIA, MOU".*;

    // The base parsing parser returns the paragraph in raw underlying order.
    var p = ByzParser.init(&parsing_data, .mark);
    var v = try ev(.verse, try p.next());
    try expectEqual(2, v.verse.chapter);
    try expectEqual(1, v.verse.verse);
    v = try ev(.word, try p.next());
    try expectEqualStrings("τεκνια", v.word.word);
    _ = try ev(.strongs, try p.next());
    const p1 = try p.next();
    _ = try ev(.parsing, p1);
    try expectEqual(.noun, p1.parsing.part_of_speech);
    try expectEqual(.neuter, p1.parsing.gender);
    v = try ev(.word, try p.next());
    try expectEqualStrings("μου", v.word.word);
    _ = try ev(.strongs, try p.next());
    _ = try ev(.parsing, try p.next());
    v = try ev(.eof, try p.next());

    // Base text parser has no paragraph mark.
    var p2 = ByzParser.init(&text_data, .mark);
    v = try ev(.verse, try p2.next());
    try expectEqual(2, v.verse.chapter);
    try expectEqual(1, v.verse.verse);
    v = try ev(.paragraph, try p2.next());
    v = try ev(.word, try p2.next());
    try expectEqualStrings("τἔκνια", v.word.word);
    v = try ev(.word, try p2.next());
    try expectEqualStrings("μου", v.word.word);

    var i: reader() = undefined;
    i = .{
        .data = &parsing_data,
        .parser_parsed = ByzParser.init(&parsing_data, .mark),
        .data2 = &text_data,
        .parser_text = ByzParser.init(&text_data, .mark),
        .files_index = 0,
        .carryover_token = .unknown,
        .verbose = true,
    };

    // Verse first
    var token = try i.next(gpa, io);
    try expectEqual(.verse, std.meta.activeTag(token));
    try expectEqual(2, token.verse.chapter);
    try expectEqual(1, token.verse.verse);

    // Paragraph only appeared in one of the files
    token = try i.next(gpa, io);
    try expectEqual(.paragraph, std.meta.activeTag(token));

    // Expecting the first word now
    token = try i.next(gpa, io);
    try expectEqual(.word, std.meta.activeTag(token));
    try expectEqualStrings("τἔκνια", token.word.word);
    try expectEqualStrings("τἔκνια,", token.word.text);

    // Expecting the strongs for this first word
    token = try i.next(gpa, io);
    try expectEqual(.strongs, std.meta.activeTag(token));

    // Expecting the parsing for this first word
    token = try i.next(gpa, io);
    try expectEqual(.parsing, std.meta.activeTag(token));
    try expectEqual(.noun, token.parsing.part_of_speech);
    try expectEqual(.neuter, token.parsing.gender);

}

test "test_parse_byzantine_files" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var token_count: usize = 0;

    var p = try reader().init(allocator, io, true);
    defer p.deinit(allocator);

    var ref: Reference = .unknown;
    while (true) {
        const token = p.next(allocator, io) catch |e| {
            err("Failed parsing {any}. Error {any}", .{
                @tagName(p.module()),
                e,
            });
            try std.testing.expect(false);
            break;
        };
        if (token == .verse) {
            if (token_count < 100) {
                try std.testing.expectEqual(.matthew, token.verse.book);
            }
            if (.unknown != token.verse.book) {
                try std.testing.expect(.unknown != token.verse.book);
            }
            ref = token.verse;
        }
        token_count += 1;
        if (.eof == token) {
            break;
        }
        if (.invalid_token == token) {
            err("invalid token = '{s}' in book {s} char={d}", .{
                token.invalid_token,
                @tagName(ref.book),
                p.parser_parsed.data.ptr - p.parser_parsed.original.ptr,
            });
            try std.testing.expect(false);
            break;
        }
    }
    try std.testing.expectEqual(486791, token_count);
}

const std = @import("std");
const bufPrint = std.mem.print;
const BoundedArray = std.BoundedArray;
const ArrayListUnmanaged = std.ArrayListUnmanaged;
const warn = std.log.scoped(.modules).warn;
const err = std.log.scoped(.modules).err;
const debug = std.log.scoped(.modules).debug;
const Allocator = std.mem.Allocator;

const Dir = std.Io.Dir;

const praxis = @import("praxis");
const Parsing = praxis.Parsing;
const Reference = praxis.Reference;
const BetacodeType = praxis.BetacodeType;
const parse_tag = praxis.Byzantine.parse;
const Betacode = praxis.Betacode;

const modules = @import("Module.zig");
const load_file_bytes = modules.load_file_bytes;
const Token = modules.Token;
const TokenType = modules.TokenType;
const Module = modules.Module;
const Paragraph = Module.Paragraph;
const Verse = Module.Verse;
const ImportedWord = modules.ImportedWord;
const extract_book_from_filename = modules.extract_book_from_filename;

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const ev = @import("test.zig").ev;
