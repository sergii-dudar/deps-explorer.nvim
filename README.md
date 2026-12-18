# deps-explorer.nvim

Fast search in the source code of your project dependencies: find a file by its name, and grep the text.

![Find a library file by its name, then grep the text of an error message in all libraries][0]

IntelliJ IDEA can search in the libraries of a project ("Go to File" and "Find in Files" with libraries). The LSP
has no good alternative for this. The plugin brings the two searches to Neovim.

The focus is speed. The plugin extracts the sources of the dependencies one time. After that, each search is an
[fd][1] or [ripgrep][2] run on files on the
disk, without the language server, and the results show in a picker while you type.

## Features

- **Find files** by name in the sources of the dependencies and of your project (fd).
- **Grep** the text of the same sources (ripgrep).
- **A small search by default**: the search uses only the dependencies that you select in the options. `<C-a>`
  changes to all dependencies, and `<C-s>` to one dependency.
- **A source list for each project module**: each Maven or Gradle module of a repository has its own
  dependencies.
- **Language modules**. Java is built in: it reads the Maven and Gradle dependencies from the classpath of
  [jdtls][3] and opens the classes through jdtls.
- **Extras**: a tree explorer for the sources of one dependency, and an import search. The import search finds
  a member by the word under the cursor and adds its import line (Java: `import static`).

## Why not LSP Workspace Symbols?

Workspace Symbols find a declaration by its name, through the index of the language server. This is good when
you know the name of a class. The plugin does a different job:

- **Text, not only names**: it finds a string, an annotation value, a comment, a call of a method.
- **All files, not only code**: it also finds the XML, properties, YAML and SQL files of a dependency.
- **Your scope**: a set of dependencies that you select, all dependencies, or one dependency.
- **No language server in the search**: the language server gives the list of the dependencies one time. The
  searches run with fd and ripgrep.

## Import a static member by its name

![A static method, an enum constant and a constant get their import static lines][4]

Write the name (or name prefix while typing) of a static method, a constant or an enum constant, and press one key. The plugin adds the
`import static` line.

for example some lsp servers (like jdtls) does not have this function: it cannot find a static member by its name (or name match) when you do not know the class that has it.

It works in a simple way. ripgrep searches the declaration of the word in the sources of your project and of
your preferred dependencies. With one candidate, the plugin adds the import. With more candidates, you select
one in a menu. The search itself does not use the language server.

All details are in [docs/STATIC_IMPORT.md][5].

## Requirements

- Neovim 0.13 (the version I use and test with).
- [snacks.nvim][6] and [reef.nvim][7].
- [ripgrep][2] and [fd][1] for the searches, and `unzip` to extract the source archives. Without fd, the file search uses ripgrep.
- Java: jdtls, attached to the project, the Java Tree-sitter parser, and the `*-sources.jar` files of the
  dependencies (`mvn dependency:resolve -Dclassifier=sources`).

## Install

With [lazy.nvim][8]:

```lua
{
    "sergii-dudar/deps-explorer.nvim",
    dependencies = { "sergii-dudar/reef.nvim", "folke/snacks.nvim" },
    keys = {
        { "<leader>j,", function() require("deps-explorer").find_files() end, desc = "Find File in Dependencies" },
        { "<leader>j/", function() require("deps-explorer").grep() end, desc = "Grep in Dependencies" },
        { "<leader>jw", function() require("deps-explorer").grep_word() end, desc = "Grep Word in Dependencies" },
        { "<leader>je", function() require("deps-explorer").explore() end, desc = "Explore Dependency" },
        { "<leader>ji", function() require("deps-explorer").quick_import() end, desc = "Quick Import" },
        { "<leader>jI", function() require("deps-explorer").find_import() end, desc = "Import Search" },
    },
    -- Optional. Without options, the default search uses all dependencies.
    opts = {
        java = {
            include = { "com.acme" }, -- the default search uses only these dependencies
            import = {
                preferred_main = { "org.apache.commons", "com.google.guava:guava" },
                preferred_test = { "org.assertj:assertj-core" },
            },
        },
    },
},
```

The sources load at the first command in a project module. All options are in
[docs/DEPENDENCY_SOURCES.md][9] and [docs/STATIC_IMPORT.md][5].

## Keys in the pickers

- Files and grep: `<C-a>` all or filtered dependencies, `<C-s>` one dependency, `<C-o>` open through the language
  server or as a plain file.
- Explorer: `<C-s>` another dependency, `<C-o>` as above.
- Import picker: `<C-d>` filtered dependencies, `<C-a>` all dependencies, `<C-w>` full word or prefix, `<C-g>`
  and `<C-x>` set and clear a file name filter.

## API

`require("deps-explorer")`:

- `setup(opts)`: set the options, one table for each language.
- `find_files()`, `grep()`, `grep_word()`, `explore()`: the pickers.
- `quick_import()`, `find_import()`: the import search.
- `load_sources(opts)`, `reset()` (also `:DepsExplorerReset`): load the sources now, or forget them. Do a reset
  after the dependencies of the project change.
- `is_loaded(bufnr)`, `get_source_dirs(scope, bufnr)`, `get_source_dirs_all(scope, bufnr)`, `get_exclude(bufnr)`:
  the state, for other tools.

## Add a language

1. Add `lua/deps-explorer/lang/<id>/init.lua`. It returns a table with the functions of the contract in
   [lua/deps-explorer/lang.lua][10]: find the project module of a buffer, collect the
   source directories and archives of its dependencies, and optionally open a file and search imports.
2. Add one line with the id and the filetypes to the `languages` table in `lua/deps-explorer/lang.lua`.

## Tests

Run `busted` in the repo root. The specs use the shared test helper of reef.nvim. If reef.nvim is not in
`~/tools/nvim.projects/reef.nvim` or in the lazy.nvim folder, set `REEF_PATH` to its folder.

## Demo

`demo/render.sh` renders the GIFs again with [VHS][11]. The tapes
`demo/demo.tape` and `demo/import.tape` drive a real Neovim with jdtls, with the keys of my config. The demo
project uses commons-lang3, commons-collections4, guava and AssertJ: they and their sources must be in the
local Maven repository.

## Limitations

- Java: a dependency without a `*-sources.jar` is not in the search.
- Java: the first command in a module must start from a Java file, because jdtls gives the classpath only for
  a buffer that it is attached to.
- If an extraction stops before its end, the source directory stays incomplete. Delete that `*-sources`
  directory and run `:DepsExplorerReset`. The plugin then extracts it again.

## More

[Dependency sources][9], [static import search][5], and
[how the options change the two searches][12].

**Status: beta.** I use the plugin every day, and it has automated tests. The API can still change.

## Links

[0]: demo/demo.gif
[1]: https://github.com/sharkdp/fd
[2]: https://github.com/BurntSushi/ripgrep
[3]: https://github.com/eclipse-jdtls/eclipse.jdt.ls
[4]: demo/import.gif
[5]: docs/STATIC_IMPORT.md
[6]: https://github.com/folke/snacks.nvim
[7]: https://github.com/sergii-dudar/reef.nvim
[8]: https://github.com/folke/lazy.nvim
[9]: docs/DEPENDENCY_SOURCES.md
[10]: lua/deps-explorer/lang.lua
[11]: https://github.com/charmbracelet/vhs
[12]: docs/DEP_SEARCH_RELATION.md
