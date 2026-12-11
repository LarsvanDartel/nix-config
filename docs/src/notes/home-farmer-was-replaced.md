# home.farmer-was-replaced

Source: `modules/den/aspects/home/gaming/farmer-was-replaced.nix`. Included for lvdar on voyager.

The Farmer Was Replaced runs under Proton (app 2060160). Its save folder, `Saves` in the prefix's `AppData/LocalLow/TheFarmerWasReplaced/TheFarmerWasReplaced`, is a home-manager symlink to `~/dev/tfwr/saves`, a git repo outside this flake. Code is written in nvim from launchpad's `python` devShell (`.envrc`), and the game's file watcher picks up each write.

## Layout

```
~/dev/tfwr/
  .envrc             use flake "<launchpad>#python"
  .gitignore         save.json, __builtins__.py, .*.tmp, steam_autocloud.vdf
  pyproject.toml     black and basedpyright settings
  saves/             ← the game's Saves
    main/*.py        one file per in-game window
```

- `.git` and `.direnv` must stay outside `saves/`: the game lists every directory in `Saves` as a save slot, and each save backup copies the whole slot directory recursively, following `.direnv`'s symlinks into the store.
- basedpyright reads its settings only from the LSP root, and launchpad's root markers put `pyproject.toml` first, so the settings live in the repo root's `pyproject.toml`. It sets `typeCheckingMode = "standard"`; basedpyright's default floods the untyped game code. Black's 60-column limit in the same file matches the in-game window width. The game writes `__builtins__.py` into each slot when it is missing, and basedpyright resolves the game's builtins from it.
- `save.json` (progress, window layout) is ignored; Steam Cloud backs it up.

A fresh machine clones the repo to `~/dev/tfwr` before the first launch; otherwise the symlink dangles. If `Saves` is a real directory at switch time, home-manager moves it to `Saves.bak`.

## Editing rules

- The game loads only the top-level `.py` files of the active slot; subdirectories are never read.
- An external change reaches the game only for a file that already has an open window. On every save the game deletes slot `.py` files without a window. Create a new file in-game first (or reload the save from the menu), then edit it in nvim.
- With `file watcher` enabled the game turns `autosave` off. Ctrl+S in-game writes the windows back to disk.
- The game's language is a Python subset: no docstrings or triple-quoted strings. Black's output (brackets split over lines, trailing commas) parses.
