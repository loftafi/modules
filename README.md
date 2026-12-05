# Modules

The purpose of this repository is to make avaiable a public collection
of Biblical Greek resources and associated literature in a standardised
condensed binary format suitable for medium to high powered mobile
devices.

This github repository has two branches. The [master](https://github.com/loftafi/modules/tree/master/resources)
branch contains resources that have a licence that dedicates the resources
into the public domain. The [restricted](https://github.com/loftafi/modules/tree/restricted/resources)
branch contains resources with licenses that impose restrictions on reuse
and distribution such as the CC BY 4.0.

## Design

The module reader accepts a standardised set of token types (word, verse
marker, etc..) and outputs a standarised `.bin` file.

A custom tokenizer reads the data set and passes standardised tokens
into the module reader.

    Byzantine reader ---> Module --->  nestle.bin
       Nestle reader      reader       sbl.bin
          SBL reader                   byzantine.bin

## Build

With zig 0.17.1 use:

    zig build --release=safe

Then place the `./zig-out/bin/modules` binary in your executable path.


## Usage

Command line usage:

    modules -i [intput_dictionary] -o [output_dictinary] --all_vocab --gnt_vocab -m [module.bin] [-byz folder] [-nestle folder]

Fetch the contents of a chapter or verse in a module:

    modules -i path/dictionary.bin -m path/byzantine.bin search "john 1"

Generate a binary `dictionary.bin` module:

    modules -i path/dictionary.txt -o path/dictionary.bin

Generate a `byzantine.bin` and `byzantine.txt` module in an `out` folder:

    modules -i path/dictionary.txt -byz out

## License

 - The code to build the binary files is public domain, under the MIT license.
 - For the data in each module, refer to the license information in each
    individual module `resource/`folder.

