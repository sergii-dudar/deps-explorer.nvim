# deps-explorer.nvim

Search and browse the source code of your project dependencies, and add imports from it.

## Features

- **Find files and grep** in the sources of the dependencies, together with the sources of your project.
- **Tree explorer** for the sources of one dependency.
- **Import search**: one key finds a member by the word under the cursor and adds its import line. A picker
  opens when the fast search finds nothing.
- **A source list for each project module**: each Maven or Gradle module of a repository has its own
  dependencies.
- **Language modules**. Java is built in: it reads the Maven and Gradle dependencies from the classpath of
  [jdtls](https://github.com/eclipse-jdtls/eclipse.jdt.ls), opens the classes through jdtls, and adds
  `import static` lines.

## Requirements

- Neovim 0.13 (the version I use and test with).
- [snacks.nvim](https://github.com/folke/snacks.nvim) and [reef.nvim](https://github.com/sergii-dudar/reef.nvim).
- [ripgrep](https://github.com/BurntSushi/ripgrep), and `unzip` to extract the source archives.
- Java: jdtls, attached to the project, the Java Tree-sitter parser, and the `*-sources.jar` files of the
  dependencies (`mvn dependency:resolve -Dclassifier=sources`).

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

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
[docs/DEPENDENCY_SOURCES.md](docs/DEPENDENCY_SOURCES.md) and [docs/STATIC_IMPORT.md](docs/STATIC_IMPORT.md).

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
   [lua/deps-explorer/lang.lua](lua/deps-explorer/lang.lua): find the project module of a buffer, collect the
   source directories and archives of its dependencies, and optionally open a file and search imports.
2. Add one line with the id and the filetypes to the `languages` table in `lua/deps-explorer/lang.lua`.

## Tests

Run `busted` in the repo root. The specs use the shared test helper of reef.nvim. If reef.nvim is not in
`~/tools/nvim.projects/reef.nvim` or in the lazy.nvim folder, set `REEF_PATH` to its folder.

## Limitations

- Java: a dependency without a `*-sources.jar` is not in the search.
- Java: the first command in a module must start from a Java file, because jdtls gives the classpath only for
  a buffer that it is attached to.
- If an extraction stops before its end, the source directory stays incomplete. Delete that `*-sources`
  directory and run `:DepsExplorerReset`. The plugin then extracts it again.

## More

[Dependency sources](docs/DEPENDENCY_SOURCES.md), [static import search](docs/STATIC_IMPORT.md), and
[how the options change the two searches](docs/DEP_SEARCH_RELATION.md).

**Status: beta.** I use the plugin every day, and it has automated tests. The API can still change.
