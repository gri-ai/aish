# aish

Type what you want in plain English at your shell prompt, press **Ctrl-G**, and the line is replaced
by a real command for your OS. The command is **never executed for you**; review it, then press Enter.

Works in zsh, bash, and PowerShell (Windows PowerShell 5.1 and PowerShell 7+). cmd.exe is not supported.
The commands come from the status402 `search_command` MCP tool.

> Each query is a paid tool call (about **$0.01**).

## Install

macOS / Linux / Git Bash (zsh or bash):

```sh
curl -fsSL https://raw.githubusercontent.com/gri-ai/aish-dist/main/install.sh | bash
```

From a clone: `./install.sh`

This copies `src/` to `~/.aish` and adds `source ~/.aish/aish.plugin.sh` to `~/.zshrc` / `~/.bashrc`
(`~/.bash_profile` on macOS if you have no `~/.bashrc`). Requirements: `curl`, `jq`, `openssl`;
`python3` is optional (see Login).

PowerShell:

```powershell
irm https://raw.githubusercontent.com/gri-ai/aish-dist/main/install.ps1 | iex
```

From a clone: `.\install.ps1`

This copies `aish.ps1` to `~\.aish` and dot-sources it from `$PROFILE`. No extra dependencies.

## Login

```sh
aish login
```

Opens your browser for an OAuth (PKCE) sign-in and stores a token. With `python3` (or PowerShell) a
local listener on `127.0.0.1:53682` catches the redirect automatically; otherwise paste the URL your
browser is redirected to. The token has no refresh; when it expires, run `aish login` again.
`aish logout` deletes the token.

Files live in `${XDG_CONFIG_HOME:-~/.config}/aish` (`%APPDATA%\aish` on Windows PowerShell):
`client.json`, `token.json`, `tool_name`. Directory mode 700, files 600. bash/zsh and PowerShell 7 on
macOS/Linux share the same login.

## Usage

- At the prompt: type `find files larger than 100MB`, press **Ctrl-G**. The line becomes the command.
  On errors the line is kept and a message is shown.
- `aish "list listening ports"`: zsh puts the command on your next prompt; bash and PowerShell print
  it and add it to history (press Up).
- `aish.sh` can be called directly; it prints only the command on stdout.
  Exit codes: 1 error, 2 not logged in / token expired, 3 payment required.

## Update

```sh
aish update
```

Downloads the latest `main` and reinstalls in place; open a new shell afterwards. It refuses to run
from a git checkout (use `git pull` there).

## Uninstall

```sh
aish uninstall        # asks for confirmation; add -y to skip it
```

This removes the aish files from the install directory (and the directory itself if it is then
empty), your login data, and the lines the installer added to `~/.zshrc` / `~/.bashrc` /
`~/.bash_profile` (bash/zsh) or `$PROFILE` (PowerShell). Each edited rc file is backed up as
`<file>.aish.bak`. Open a new shell afterwards (PowerShell also unloads aish from the current session).

<details>
<summary>Manual uninstall</summary>

macOS / Linux / Git Bash:

```sh
rm -rf ~/.aish "${XDG_CONFIG_HOME:-$HOME/.config}/aish"
for f in ~/.zshrc ~/.bashrc ~/.bash_profile; do
  [ -f "$f" ] && sed -i.bak '/aish\.plugin\.sh/d; /^# aish: natural language/d' "$f"
done
```

PowerShell:

```powershell
Remove-Item -Recurse -Force "$HOME\.aish", "$env:APPDATA\aish" -ErrorAction SilentlyContinue
(Get-Content $PROFILE) | Where-Object { $_ -notmatch 'aish\.ps1|^# aish: natural language' } | Set-Content $PROFILE
```

On PowerShell 7 for macOS/Linux the config directory is `~/.config/aish`. With a custom
`AISH_INSTALL_DIR`, remove that directory instead of `~/.aish`.

</details>

## Environment variables

| Variable | Meaning |
| --- | --- |
| `AISH_TARGET_OS` | `macos`, `linux` or `windows`; default is detected from the host |
| `AISH_KEY` | Key to bind, in the shell's notation: zsh `^G` (default), bash `\C-g` (default), PowerShell `Ctrl+g` |
| `AISH_MCP_URL` | Override the MCP endpoint |
| `AISH_REF` | Branch or tag to install or update from (default `main`) |
| `AISH_PROGRESS` | Set to `0` to hide the progress bar shown while a query runs |
| `AISH_SH` | Path to `aish.sh` (zsh/bash plugin; defaults to the file next to the plugin) |
| `XDG_CONFIG_HOME` | Config location on macOS/Linux |

Note: Ctrl-G is bound to a bell/abort key in some setups; set `AISH_KEY` if it clashes.
