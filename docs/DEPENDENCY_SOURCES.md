# Dependency sources

The files, grep and explorer pickers of deps-explorer.nvim search the source code of the project dependencies.
The core does not know a language. A language module finds the dependencies and their sources.

The Java module reads the jar list from the classpath of jdtls, so it follows the build tool of the project:

- Maven: `~/.m2/repository/`, with the `*-sources.jar` beside the binary jar.
- Gradle: `~/.gradle/caches/modules-<N>/files-<X.Y>/`, with the `*-sources.jar` in a sibling hash directory.

## Commands

The keys are those of the install example in the [README](../README.md).

| Function | Example key | Description |
|----------|-------------|-------------|
| `find_files()` | `<leader>j,` | Find a file in the dependency sources |
| `grep()` | `<leader>j/` | Grep in the dependency sources |
| `grep_word()` | `<leader>jw` | Grep, with the word under the cursor as the first search text |
| `explore()` | `<leader>je` | Tree explorer for the sources of one dependency |

There is no command to load the sources. They load at the first command.

## Picker keys (files and grep)

| Key | Action |
|-----|--------|
| `<C-a>` | Search all dependencies, or only the filtered ones. The search runs again. |
| `<C-s>` | Search one dependency. A cancel in the selection goes back to the full search. |
| `<C-o>` | Open files through the language server (Java: jdtls), or as plain files |

## Explorer keys

| Key | Action |
|-----|--------|
| `<C-s>` | Select another dependency |
| `<C-o>` | Open files through the language server, or as plain files |

The choices of `<C-a>` and `<C-o>` stay for the Neovim session. The explorer remembers its dependency for each
project module.

## How the sources load

1. The language module collects the dependencies for the buffer of the command. Java asks jdtls for the
   `runtime` classpath (the main scope) and the `test` classpath (the test scope).
2. For each jar, it looks for the extracted `*-sources/` directory, then for the `*-sources.jar`.
3. The core extracts the missing directories with `unzip`, in the background.
4. The core keeps two lists for each scope: all source directories, and the filtered ones (see below).
5. The `src` directory of the project module is always in the search of the files and grep pickers.

The message at the end shows the numbers: `Loaded 12 main + 30 test sources (2 extracted, 3 not available)`.
"Not available" means a dependency without a `*-sources.jar`. For Maven, this command downloads them:
`mvn dependency:resolve -Dclassifier=sources`.

If a step fails, for example because `unzip` is not installed, you get a message, and the next command tries
again.

## One list for each project module

The modules of one repository have different dependencies. Each module has its own lists, and they load at the
first command from a buffer of that module. For Java, a module is the nearest Maven or Gradle directory that has
a `src` directory.

Which module a command uses:

| Buffer | Module |
|--------|--------|
| A source file (Java: a `.java` file of the project) | Its own module |
| A build file or a resource, for example `pom.xml` or `application.yaml` | Its own module when the sources of that module are loaded, else the module of the last command |
| A `jdt://` class, a file of a dependency, a file outside of all modules, a buffer without a file | The module of the last command |

The reason for the second row: jdtls gives the classpath only for a buffer that it is attached to. So the first
command in a module must start from a Java file.

`reset()` and `:DepsExplorerReset` forget the lists of all modules. Do a reset after the dependencies of the
project change.

## Filter the default search

The files and grep pickers have two modes:

1. **Filtered** (default): the `src` directory of the module and the dependencies that the `include` and
   `ignore` options allow. This search is faster and gives fewer results from libraries that you do not read.
2. **All** (`<C-a>` in the picker): the `src` directory of the module and all dependencies.

The options, for each language:

```lua
require("deps-explorer").setup({
    java = {
        -- When this list has entries, the default search uses ONLY these dependencies.
        include = { "com.acme", "org.assertj:assertj-core" },
        -- When `include` is empty, the default search uses all dependencies except these.
        ignore = { "org.springframework", "com.google" },
    },
})
```

- A Java entry is a `groupId` (all artifacts of the group) or a `groupId:artifactId` (one artifact). The same
  entry works for Maven and for Gradle.
- With two empty lists, the default search uses all dependencies. This is slower and gives more results.
- After a change of the options in a Neovim session, call `setup()` again and run `:DepsExplorerReset`.

The Java module also hides files that are not source code, for example `LICENSE`, `*.html` and
`module-info.java`. These lists are constants at the top of `lua/deps-explorer/lang/java/init.lua`.

## How files open

- **Language server mode** (default). Java: a `.java` file opens as a class through jdtls. Other files of a Maven
  dependency open through a `jdt://jarentry/` URI. If jdtls cannot open a file, or jdtls is not active, the
  extracted file opens as a plain file.
- **Plain file mode** (`<C-o>`): the extracted file opens.
- **Project files** (from `src`): they always open as normal files.

A picker keeps its list of dependencies from the moment it opens. So a picker that you resume after a reset
still opens its files in the same way.

## Public API

`require("deps-explorer")`:

| Function | Description |
|----------|-------------|
| `setup(opts?)` | Sets the options, one table for each language id. |
| `find_files()`, `grep()`, `grep_word()`, `explore()` | The pickers. |
| `load_sources(opts?)` | Loads the sources of the module of a buffer now. `opts`: `{ on_done?, on_fail?, bufnr? }`. |
| `reset()` | Forgets the loaded sources of all modules, the selected explorer dependencies and the preferred dependencies of the import search. |
| `is_loaded(bufnr?)` | Returns true when the sources of the module of the buffer are loaded. |
| `get_source_dirs(scope?, bufnr?)` | Returns the filtered source directories of the `main` or `test` scope. The default is `test`, which includes `main`. |
| `get_source_dirs_all(scope?, bufnr?)` | Returns all source directories of a scope. |
| `get_exclude(bufnr?)` | Returns the Snacks exclude globs of the language. |

The command `:DepsExplorerReset` calls `reset()`.

## Files

| File in `lua/deps-explorer/` | Role |
|------------------------------|------|
| `init.lua` | Public API and the user command |
| `config.lua` | Options and their defaults |
| `lang.lua` | The contract of a language module, and the choice of the language and the project module of a buffer |
| `sources.lua` | Load, extraction, filter and the lists for each module |
| `picker.lua` | The files, grep and explorer pickers |
| `lang/java/init.lua` | Java: dependencies from the jdtls classpath, labels, file excludes, open |
| `lang/java/jarentry.lua` | Java: `jdt://jarentry/` URIs for files that are not `.java` |

The import search has its own files, see [STATIC_IMPORT.md](STATIC_IMPORT.md).

## Dependencies

- `Snacks.picker` (snacks.nvim): the files, grep and explorer pickers.
- reef.nvim: `reef.ui.spinner`, and for Java `reef.java.classpath`, `reef.java.common`, `reef.java.jdtls`,
  `reef.java.pom` and `reef.lsp`.
- `unzip`: the extraction of the source archives.
