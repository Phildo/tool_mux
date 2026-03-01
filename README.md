# tool_mux

Dead-simple native Windows GUI launcher for per-folder actions. No browser runtime, no third-party packages.

## Run

```powershell
powershell -ExecutionPolicy Bypass -File .\tool_mux.ps1
```

Or double-click:

- `run.vbs` for no console window
- `run.bat` (delegates to `run.vbs`)

## Layout

`tool_mux` now loads tools from the filesystem instead of config-based directory entries:

- `tool_mux` (this repo) is always the first row and cannot be deleted.
- `tools\` contains one folder per tool; each folder name becomes the tool name in the grid.
- `tool_template\` is copied when creating a new tool.

If `tools\` or `tool_template\` is missing, the app creates them automatically on startup.

## Config file

`config.txt` format:

```txt
# tool_mux config
AGENT_CMD=claude
```

- `AGENT_CMD`: command used by the `AI` button.

## UI actions per tool

- `+` (left column, last row): prompts for a name, copies `tool_template\` into `tools\<name>\`, runs `git init`, and adds the new tool row.
- `x` (left column): prompts `delete tool?`; if `Yes`, deletes that tool folder from `tools\`.
- `AI`: opens `cmd` in that directory and runs `AGENT_CMD`.
- `Save` cell: type a commit message and press `Enter` to run `git add . && git commit -m "<message>"`.
- `Dirty` (`?` button): auto-checks on load in the background, and you can click `?` to refresh manually with `git status --porcelain`; green means clean, red means dirty.
- `Run`: runs `run.bat` in that folder (button is blank when no `run.bat` is present).
- `Cmd`: opens plain `cmd` in that directory.
- `Folder`: opens that directory in Windows Explorer.

