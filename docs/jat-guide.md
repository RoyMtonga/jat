# Jat user guide

## Restarting and updating

Choose **Jat → Restart Jat** to reopen your workspace in one step. Jat restores tab order, working directories, split and floating panes, and the selected tab. Shells restart in their saved folders. If terminal programs are still running, Jat asks before stopping them.

For a local update, build into the staging directory while Jat is open:

```sh
macos/build.nu --configuration ReleaseLocal --stage-update
```

Then choose **Jat → Restart to Update…**. Local ReleaseLocal installations look for a new bundle in `macos/build/Updates/ReleaseLocal`. If none is available, choose **Choose Build…** to install a separate signed Jat bundle. Jat keeps the previous signed app inside a hidden `.Jat-previous-….backup` folder next to the installed app. To recover it, copy `Jat.app` out of that folder. For backups created by older builds, copy the backup folder, rename `ArchivedContents` inside the copy to `Contents`, then give the copy an `.app` extension.

Release builds can enable **Check for Updates** by setting the Xcode build settings `JAT_UPDATE_FEED_URL` to a Jat HTTPS appcast and `JAT_UPDATE_PUBLIC_ED_KEY` to the corresponding Sparkle public key. Keep the private signing key in the release signing environment.

## Sidebar and tool icons

Press **⌘B** to show or hide the sidebar. Press **⌘⇧B** to switch between Tabs and Git. If the sidebar is hidden, the shortcut opens it in the other view. Drag the divider to change its width. The **+** button opens a new tab. Select a tab in the sidebar to switch to it. You can also switch views using the Terminal and Git buttons at the bottom left.

The left icon follows the tool running in the tab’s focused pane. Next.js, Vite, Bun, pnpm, Node.js, .NET, and Codex have bundled artwork. npm shows a small text label and Claude Code shows a sparkle. A foreground Node.js server or .NET backend can show its own icon when launched through npm or pnpm. The tab shows the detected framework ahead of the runtime or package manager. The tooltip names the framework and includes its runtime when Jat can verify the executable. An idle shell shows a muted terminal icon. Icons work offline. The bundled artwork comes from [SVGL](https://github.com/pheralb/svgl/tree/69f2cee92685f6e933ac7b1d9c9ba81c56568ca2/static/library). The Codex logo belongs to OpenAI. Node.js® is a trademark of the OpenJS Foundation.

A green dot at the far right of a tab means Jat found a local TCP listener associated with one of that tab’s terminals. Hover over the tab to reveal the close button in the dot’s place and see listening addresses such as `localhost:3000` in the tab tooltip. The dot clears after the listener stops. Jat detects listeners from local processes it can associate with the tab, so remote servers over SSH and detached services may be absent.

## Git workspace

Open a terminal in a Git repository and choose **Git** in the sidebar footer. The repository picker searches by name or path and shows repositories from open Jat terminals and up to 20 recently viewed repositories. Selecting a repository pins it for Git actions. Use **Follow Terminal** to follow the active terminal’s working directory again, or **Choose Repository…** to pin a different folder. Use the branch menu to switch local branches.

### Review and commit changes

1. Open **Changes** to see staged and unstaged files. Click a file to inspect its diff.
2. Use the row controls to stage or unstage individual files, or use **Stage All** and **Unstage All**.
3. Type a message in the composer and click **Commit Staged**. The green additions and red deletions in the footer summarize the available staged and unstaged line counts.

### Fetch, pull, and push

The button above the commit composer adapts to the current branch. It shows **Push** with the number of commits ahead or **Pull** with the number behind when the branch has changes in only one direction. A branch without an upstream can show **Publish…**. For an up-to-date or diverged branch, the button shows **Fetch**. The dropdown keeps the other actions available, including **Fetch From** and **Push To**.

- **Pull** updates the current branch only when Git can fast-forward it. If the local and remote branches have diverged, choose **Pull (Rebase)** to replay local commits on top of the upstream branch when that’s what you intend.
- **Push** uses your Git configuration. **Push To** sends the current branch to a selected remote under the same branch name.
- **Publish Branch…** lets you choose a remote and set an upstream for the current branch.
- **Force Push** shows the upstream branch and asks for confirmation. Git checks that the remote still matches the last fetched commit before rewriting it.

### Git messages and conflicts

The sidebar shows what each Git action is doing and explains common failures. Open **Show Git Output** from the Fetch dropdown or use **Git Output** next to a message to see the command, status, and captured output. Jat keeps up to 30 recent results per repository in memory.

If Git needs a username, password, or token for an HTTP remote, Jat opens a sign-in sheet. Your configured Git credential helper can still sign you in automatically. **Cancel** stops the Git operation. Jat masks password and token entry and excludes replies from Git Output. Use **Open in Terminal** for sign-in flows or other prompts that need a terminal.

If a merge, rebase, or cherry-pick stops, **Conflicts** lists the affected files. Open each file in your editor, resolve it, then stage it in Jat. Use **Continue** once all conflicts are staged. If you choose **Abort…**, Jat asks for confirmation because aborting discards resolution work for that operation.

### Browse commits

**History** shows commits reachable from the checked-out branch, including commits merged into it. Choose **Open Graph** to explore commits across branches and tags. Select a graph row to see the author, message, and changed files. Expand folders to browse the file tree. Click **View Commit** to open the full diff, or select a file to jump to it. The diff toolbar switches between unified and split views.

## Draft a commit message with Codex

Install the Codex CLI and sign in with `codex login` if needed. Jat uses the installed CLI and its saved authentication.

1. In **Git → Changes**, stage the files you want to commit.
2. Click the **sparkles** button next to **Commit Staged**. If the composer already contains a message, Jat asks before replacing it.
3. Review and edit the draft, then use **Commit Staged** when you’re ready.

Generation sends the staged diff to Codex for processing and uses the allowance or billing associated with your CLI sign-in. The result fills the composer. You control the commit. If the staged diff exceeds 96 KiB, stage a smaller set of changes or write the message manually.
