<p align="center">
  <img src="vertical-terminal-icon.png" width="128" alt="Jat icon">
</p>

# Jat

Just Another Terminal is a macOS fork of [Ghostty](https://github.com/ghostty-org/ghostty) with vertical tabs, a Git workspace, and inline suggestions from local zsh history.

## What you can do

- **Vertical tabs.** Press **⌘B** to show or hide the sidebar, drag its divider to resize it, and select a tab in the sidebar to switch to it. Tab icons follow the tool running in the focused pane.
- **Git in the sidebar.** Use the Git button in the sidebar footer to stage changes, commit, fetch, pull, or push. Browse commit history and open unified or split diffs from the graph.
- **Commit drafts with Codex.** With Codex CLI signed in, click the sparkles button in the commit composer to draft a message from the staged changes. Review and edit it before committing.
- **Shell suggestions.** In interactive zsh, type the beginning of a command from your history. Press **Tab** to accept a visible suggestion and **Return** to run the command. When no suggestion is visible, **Tab** uses your regular completion.

See the [Jat user guide](docs/jat-guide.md) for tab icons, Git controls, and Codex setup.

## Build on macOS

You’ll need Zig 0.17.0, Xcode with its Metal Toolchain, and gettext. With Xcode installed at its default path and Homebrew gettext on Apple silicon, run:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export PATH="$DEVELOPER_DIR/usr/bin:/opt/homebrew/opt/gettext/bin:$PATH"
zig build -Doptimize=ReleaseFast -Dxcframework-target=native
open "zig-out/Jat.app"
```

If gettext is installed somewhere else, add its `bin` directory to `PATH` instead.

## Configuration

Open the config from **Jat → Preferences**. Jat uses a separate configuration so it can run alongside Ghostty. Its config lives at `~/.config/vertical-terminal/config.ghostty` or `~/Library/Application Support/dev.royy.vertical-terminal/config.ghostty`.

Set `shell-integration-features = no-suggestions` to turn off history suggestions in new shells. See the [Ghostty documentation](https://ghostty.org/docs) for inherited terminal settings.

## Credits and license

Jat is an independent fork based on [Ghostty’s 1.4.0 development tree](https://github.com/ghostty-org/ghostty/commit/83fb95624b0439ee660c2679b43b38c8b63769cd). It retains Ghostty’s terminal engine, upstream history, and [MIT license](LICENSE). Thanks to Mitchell Hashimoto and the Ghostty contributors.
