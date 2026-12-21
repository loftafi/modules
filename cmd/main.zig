pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var input_dictionary: ?[]const u8 = null;
    var output_dictionary: ?[]const u8 = null;
    var mode: Dictionary.SaveMode = .all_words;
    var byzantine_out: ?[]const u8 = null;
    var nestle_out: ?[]const u8 = null;
    var bsb_out: ?[]const u8 = null;
    var query_module: ?[]const u8 = null;
    var query_string: ?[]const u8 = null;
    var word_query: ?[]const u8 = null;
    var list: bool = false;

    var args = init.minimal.args.iterate();
    _ = args.skip();

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "-i")) {
            input_dictionary = args.next() orelse {
                help();
                return;
            };
            continue;
        }
        if (std.mem.eql(u8, arg, "-o")) {
            output_dictionary = args.next() orelse {
                help();
                return;
            };
            continue;
        }
        if (std.mem.eql(u8, arg, "--all_vocab")) {
            mode = .all_words;
            continue;
        }
        if (std.mem.eql(u8, arg, "--gnt_vocab")) {
            mode = .gnt_words;
            continue;
        }
        if (std.mem.eql(u8, "-byz", arg)) {
            byzantine_out = args.next() orelse {
                help();
                return;
            };
            continue;
        }
        if (std.mem.eql(u8, "-m", arg)) {
            query_module = args.next() orelse {
                help();
                return;
            };
            continue;
        }
        if (std.mem.eql(u8, "-bsb", arg)) {
            bsb_out = args.next() orelse {
                help();
                return;
            };
            continue;
        }
        if (std.mem.eql(u8, "-nestle", arg)) {
            nestle_out = args.next() orelse {
                help();
                return;
            };
            continue;
        }
        if (std.mem.eql(u8, "search", arg)) {
            query_string = args.next() orelse {
                help();
                return;
            };
            continue;
        }
        if (std.mem.eql(u8, "lookup", arg)) {
            word_query = args.next() orelse {
                help();
                return;
            };
            continue;
        }
        if (std.mem.eql(u8, "list", arg)) {
            query_string = args.next() orelse {
                help();
                return;
            };
            list = true;
            continue;
        }

        help();
        return;
    }

    if (input_dictionary == null) {
        help();
        return;
    }

    if (query_string == null and query_module != null) {
        help();
        return;
    }

    if (query_string != null and query_module == null) {
        help();
        return;
    }

    // Load the dictionary of words before loading text modules
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var dictionary = try Dictionary.create(arena.allocator());
    defer dictionary.destroy();
    try dictionary.loadFile(gpa, io, input_dictionary.?);

    if (bsb_out) |folder| {
        var output_dir = try std.Io.Dir.cwd().openDir(io, folder, .{});
        defer output_dir.close(io);
        var reader = try BSB.reader().init(gpa, io, true);
        defer reader.deinit(gpa);
        var module = try Module.import(gpa, io, &reader);
        defer module.deinit(gpa);
        try module.saveText(gpa, io, &output_dir);
        try module.saveBinary(gpa, io, &output_dir);
    }

    if (byzantine_out) |folder| {
        var output_dir = try std.Io.Dir.cwd().openDir(io, folder, .{});
        defer output_dir.close(io);
        var reader = try Byzantine.reader().init(gpa, io, true);
        defer reader.deinit(gpa);
        var module = try Module.import(gpa, io, &reader);
        defer module.deinit(gpa);
        try module.saveText(gpa, io, &output_dir);
        try module.saveBinary(gpa, io, &output_dir);
    }

    if (nestle_out) |folder| {
        var output_dir = try std.Io.Dir.cwd().openDir(io, folder, .{});
        defer output_dir.close(io);
        var reader = try Nestle.reader().init(gpa, io, true);
        defer reader.deinit(gpa);
        var module = try Module.import(gpa, io, &reader);
        defer module.deinit(gpa);
        try module.saveText(gpa, io, &output_dir);
        try module.saveBinary(gpa, io, &output_dir);
    }

    if (query_string) |query| {
        const ref = praxis.Reference.parse(query) catch |e| {
            std.log.err("Invalid bible reference string. {t}", .{e});
            return;
        };

        var file = std.Io.Dir.cwd().openFile(io, query_module.?, .{ .mode = .read_only }) catch |e| {
            std.log.err("Error {t} opening module {s}", .{ e, query_module.? });
            return e;
        };
        defer file.close(io);

        var module = try Module.loadBinary(gpa, io, &file);
        defer module.deinit(gpa);

        var paragraph: ?u32 = null;
        print("{s}\n\n", .{query_string.?});
        for (module.search(ref)) |verse| {
            if (paragraph == null or verse.paragraph != paragraph.?) {
                paragraph = verse.paragraph;
                const p = module.paragraphs[verse.paragraph];
                var v: usize = 0;
                for (p.words) |word| {
                    if (v < p.verses.len) {
                        //print("{d}:{d} v={d} {d}//{d} {s}\n", .{
                        //    p.verses[v].reference.chapter,
                        //    p.verses[v].reference.verse,
                        //    v,
                        //    p.verses[v].index,
                        //    word.text_start,
                        //    word.text(p.text),
                        //});
                    }
                    if (v < p.verses.len and p.verses[v].index + 1 == word.text_start) {
                        print("[{d}] ", .{p.verses[v].reference.verse});
                        if (list) {
                            print("\n", .{});
                        }
                        v += 1;
                    }
                    print("{s} ", .{word.text(p.text)});
                    if (list) {
                        print("{f}\n", .{word.parsing});
                    }
                }
                //std.log.info("{s}", .{module.paragraphs[verse.paragraph].text});
            }
        }
        if (paragraph == null) {
            std.log.err("Search for '{s}' in {t} returned no data.", .{ query_string.?, module.module });
        }
    }

    if (word_query) |q| {
        const result = dictionary.by_form.lookup(q) catch |e| {
            print("Error looking up {q}. {t}\n", .{ q, e });
            return;
        };
        const items = result orelse {
            print("No match for {q}.\n", .{q});
            return;
        };

        print("Exact accented matches: {q}.\n", .{q});
        for (items.exact_accented.items, 1..) |item, i| {
            print("    {d}. {s}   {f}\n", .{ i, item.word, item.parsing });
        }
        if (items.exact_accented.items.len == 0) {
            print("    - No accented match for {q}.\n", .{q});
        }

        print("Unaccented matches: {q}.\n", .{q});
        for (items.exact_unaccented.items, 1..) |item, i| {
            print("    {d}. {s}   {f}\n", .{ i, item.word, item.parsing });
        }
        if (items.exact_unaccented.items.len == 0) {
            print("    - No unaccented match.\n", .{});
        }

        print("Partial matches: {q}.\n", .{q});
        for (items.partial_match.items, 1..) |item, i| {
            print("    {d}. {s}   {f}\n", .{ i, item.word, item.parsing });
        }
        if (items.partial_match.items.len == 0) {
            print("    - No partial match.\n", .{});
        }
    }

    if (output_dictionary) |out|
        try dictionary.saveBinaryFile(arena.allocator(), io, .cwd(), out, mode);
}

fn help() void {
    print("Specify a valid command:\n", .{});
    print("  modules -i [intput_dictionary] -o [output_dictinary] --all_vocab --gnt_vocab [-bsb outdir] [-byz outdir] [-nestle outdir]\n", .{});
    print("\n", .{});
    print("  modules -i generated/dictionary.bin -m generated/byzantine.bin search \"john 1\"\n", .{});
    print("  modules -i generated/dictionary.bin -m generated/byzantine.bin list \"john 1\"\n", .{});
    print("  modules -i generated/dictionary.bin lookup \"λόγος\"\n", .{});
    print("  modules -i resources/dictionary/dictionary.txt -o generated/dictionary.bin\n", .{});
    print("  modules -i resources/dictionary/dictionary.txt -byz generated \n", .{});
    print("\n", .{});
}

const std = @import("std");
const debug = std.log.debug;
const print = std.debug.print;

const praxis = @import("praxis");
const Dictionary = praxis.Dictionary;

const modules = @import("modules");
const Module = modules.Module;
const Byzantine = modules.Byzantine;
const Nestle = modules.Nestle;
const BSB = modules.BSB;
