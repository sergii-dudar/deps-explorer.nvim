# Import search (Java: static imports)

The import search finds a member by the word under the cursor and adds its import line to the buffer. The core
does the search and the pickers. A language module makes the search pattern and the import line.

The Java module adds `import static` lines. jdtls cannot find a static member by its name when you do not know
the class that has it.

## Commands

The keys are those of the install example in the [README](../README.md).

| Function | Example key | Description |
|----------|-------------|-------------|
| `quick_import()` | `<leader>ji` | Fast search with ripgrep. Adds the import when there is one candidate. |
| `find_import()` | `<leader>jI` | Picker with a live search, with keys for more dependencies. |

The two commands work only in a source file of the language. In a build file or a resource you get the warning
"This buffer is not a Java file", because an import line has no meaning there.

## Quick import

1. It takes the word under the cursor. Java: a word in capital letters is a constant or an enum constant, other
   words are methods.
2. It loads the dependency sources of the project module, if they are not loaded. If they cannot load, it
   searches only the project sources.
3. It runs `rg` in the project sources and the preferred dependencies. The word is a prefix: `assertTh` finds
   `assertThat`.
4. One candidate: it adds the import line (option `auto_apply_single`).
5. Two or more candidates: a menu shows them as `Class.member  (package)`, with the exact names first.
6. No candidate, or a cancel in the menu: the picker opens with all dependencies (option `fallback_to_find`).

When the word is a prefix, the plugin also completes the word in the buffer to the name of the member.

## Picker

A Snacks grep picker with the search pattern for the word under the cursor. Each result shows as
`Class.member  package`. The search starts in the project sources and the preferred dependencies.

| Key | Action |
|-----|--------|
| `<C-d>` | Add or remove the filtered dependencies |
| `<C-a>` | Add or remove all dependencies |
| `<C-w>` | Search the full word, or the word as a prefix. The picker opens again. |
| `<C-g>` | Search only files with a text in their name: `Util` gives `*Util*.java` |
| `<C-x>` | Remove the file name filter |

## Main files and test files

- A file in `src/main/`: the search uses `src/main/java` and the dependencies of the main scope.
- A file in `src/test/`: the search uses `src/main/java`, `src/test/java` and the dependencies of the test scope.

With the option `include_generated_sources`, the search also uses the generated sources of the module
(`target/generated-sources`, `build/generated/sources`).

## Three sets of dependencies

1. **Preferred** (default): the options `preferred_main` and `preferred_test`. Quick import uses only this set,
   so it stays fast.
2. **Filtered** (`<C-d>` in the picker): the dependencies of the `include` and `ignore` options, as in the files
   and grep pickers.
3. **All** (`<C-a>` in the picker): all dependencies of the scope. This search is slower and gives more results.

[DEP_SEARCH_RELATION.md](DEP_SEARCH_RELATION.md) shows which option changes which search.

## Options

```lua
require("deps-explorer").setup({
    java = {
        import = {
            mode = "explicit", -- "explicit": import static pkg.Class.member;
            --                    "wildcard": import static pkg.Class.*;
            auto_apply_single = true, -- no menu when there is one candidate
            fallback_to_find = true, -- open the picker when quick import finds nothing
            include_generated_sources = false,
            preferred_main = {
                "org.apache.commons", -- all artifacts of the group
                "!org.apache.commons:commons-compress", -- but not this one
                "com.google.guava:guava", -- one artifact
            },
            -- A test file uses these and `preferred_main`.
            preferred_test = {
                "org.assertj:assertj-core#org/assertj/core/api;org/assertj/core/util",
                "org.mockito:mockito-core",
            },
        },
    },
})
```

`mode` and `include_generated_sources` are options of the Java module. The others are the same for all languages.

### Entries of the preferred lists

| Format | Example | Meaning |
|--------|---------|---------|
| `groupId` | `org.apache.commons` | All artifacts of the group |
| `groupId:artifactId` | `com.google.guava:guava` | One artifact |
| `!entry` | `!org.apache.commons:commons-compress` | Not this dependency |
| `entry#dir;dir` | `org.assertj:assertj-core#org/assertj/core/api` | Only these directories of the dependency |

The same entries work for Maven and for Gradle. The plugin keeps the directories of the preferred dependencies for
each project module until a reset. After a change of the lists in a Neovim session, call `setup()` again and run
`:DepsExplorerReset`.

## Java search patterns

- **Constants** (a word in capital letters): a field such as `Type NAME =`, or an enum constant.
- **Methods** (other words): `static … name(`. The word `static` is necessary, `public` is not, so static methods
  of an interface are also found.

Lines with `return`, `private` or `protected` are not candidates.

The import line goes after the last import, or after the package line.

## Files

| File in `lua/deps-explorer/` | Role |
|------------------------------|------|
| `import/init.lua` | `quick_import` and `find`: the ripgrep search, the candidates, the menu |
| `import/picker.lua` | The Snacks picker: keys, result lines, confirm |
| `import/util.lua` | Search directories, preferred dependencies, the word under the cursor, apply of a candidate |
| `lang/java/import.lua` | Java: search pattern, member name, import line, insert into the buffer |

## Dependencies

- `rg` (ripgrep): the quick import search.
- `Snacks.picker` (snacks.nvim): the picker.
- reef.nvim: `reef.java.common` (project module, test file check, class name of a file).
