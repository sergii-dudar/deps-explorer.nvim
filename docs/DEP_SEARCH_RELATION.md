# How the options change the two searches

deps-explorer.nvim has two searches:

- the **dependency search**: the files, grep and explorer pickers ([DEPENDENCY_SOURCES.md](DEPENDENCY_SOURCES.md)),
- the **import search**: quick import and the import picker ([STATIC_IMPORT.md](STATIC_IMPORT.md)).

They use the same loaded sources, but not the same options.

## What they share

`lua/deps-explorer/sources.lua` loads the dependency sources one time for each project module. The two searches
read from it:

| Function of `sources.lua` | Used for |
|---------------------------|----------|
| `ensure_loaded(ctx, on_done, on_fail)` | Load the sources of the module before a search needs them |
| `get_dirs(ctx, scope)` | The filtered dependencies: the default of the files and grep pickers, and `<C-d>` in the import picker |
| `get_dirs_all(ctx, scope)` | All dependencies: `<C-a>` in the pickers, and the base for the preferred dependencies |
| `matches_any(lang, path, entries)` | Compare a source directory with the entries of an option list |

`ctx` has the buffer, the language and the project module of a command.

## Which option changes which search

| Option | Files and grep pickers | Quick import | Import picker |
|--------|------------------------|--------------|---------------|
| `include`, `ignore` | The default search | No effect | Only with `<C-d>` |
| `import.preferred_main`, `import.preferred_test` | No effect | Its dependencies | Its default dependencies |

And the keys:

| Key | Files and grep pickers | Import picker |
|-----|------------------------|---------------|
| `<C-a>` | All dependencies, or the filtered ones | All dependencies of the scope |
| `<C-d>` | (no key) | The filtered dependencies |

So the `include` and `ignore` lists do not change:

- quick import,
- the default search of the import picker,
- a search with all dependencies (`<C-a>`),
- the picker that opens after quick import finds nothing. It starts with all dependencies.

The preferred dependencies come from all dependencies. So a preferred entry also works for a library that the
`ignore` list hides from the files and grep pickers.

## Entries of the lists

The lists use the coordinates of the language. Java:

- `groupId`
- `groupId:artifactId`
- only in the preferred lists: `!entry` (not this dependency) and `entry#sub/path;other/path` (only these
  directories)

The language module compares an entry with a source directory (`dep_matches` in the contract). The Java module
does this for Maven repository paths and for Gradle cache paths, so one entry works for both.

## Cache and reset

- The source lists are kept for each project module.
- The directories of the preferred dependencies are also kept for each project module and scope, in
  `lua/deps-explorer/import/util.lua`.
- `reset()` and `:DepsExplorerReset` clear both, for all modules.

## Practical rules

- Change what quick import searches with `import.preferred_main` and `import.preferred_test`.
- Change the default of the files and grep pickers, and `<C-d>` of the import picker, with `include` and `ignore`.
- Press `<C-a>` in a picker when the filters hide a result.
- After a change of the options in a Neovim session, call `setup()` again and run `:DepsExplorerReset`.
- After a change of the project dependencies, run `:DepsExplorerReset`.
