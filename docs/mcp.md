# Local MCP server

Tagwell can serve the [Model Context Protocol](https://modelcontextprotocol.io) on your own Mac, so AI tools such as Claude Code can read the MP3 files open in Tagwell and, when you allow it, edit their tags and save them. It is off by default.

## Turn it on

Open **Tagwell → Settings… (⌘,)** and switch on **Serve MCP on this computer**. Tagwell then listens on `http://127.0.0.1:7466/mcp` (pick another port on the same page) for as long as the app runs. The page shows the exact commands below with the path of your installation, ready to copy.

Tools that read the tags and cover art of the files you opened, search YouTube, and select files or take them off the list work straight away. To let a client open other files and folders, change tags, cover art, artists and file names and save files, also switch on **Allow changes**. You can turn it off again at any moment; it applies to the next call.

## Add it to Claude Code

Two ways, both need Tagwell to be running with the server on.

**stdio (recommended).** Claude Code starts Tagwell's bridge, which reads the token by itself:

```bash
claude mcp add --scope user tagwell -- /Applications/Tagwell.app/Contents/MacOS/Tagwell mcp
```

Use `~/Applications/Tagwell.app/...` when the install script put Tagwell there.

**Streamable HTTP.** Claude Code connects to the server and sends the token as a bearer token:

```bash
claude mcp add --scope user --transport http tagwell http://127.0.0.1:7466/mcp \
  --header "Authorization: Bearer $(cat ~/Library/Application\ Support/Tagwell/mcp-token)"
```

The token file is in Tagwell's data folder, `~/Library/Application Support/Tagwell` (or `TAGWELL_DATA_DIR`). With HTTP, Claude Code stores the token in its own settings, so after **New Token…** you add the server again. The stdio bridge reads the new token by itself.

Check it with `claude mcp list`, or ask Claude for "the files open in Tagwell".

Other MCP clients work the same way: start `Tagwell mcp` as a stdio server, or connect to the URL with the `Authorization` header.

## Tools

| Tool | What it does |
| --- | --- |
| `get_library` | The open files with their tags, the artist folders and what is unsaved; filter by search, artist or unsaved |
| `get_file` | One file: its edited and saved tags, which fields differ, and the name it gets on save |
| `get_artwork` | A file's cover art, as an image the client can look at |
| `search_youtube` | YouTube videos for a search, to use a thumbnail as cover art (needs yt-dlp) |
| `open` | Adds MP3 files and folders to the list and selects them, as ⌘O does; at most 500 files a call, and it needs **Allow changes** |
| `select_files` | Shows files in the window: All Files, no search, and these selected |
| `remove_from_list` | Takes files off the list; files with unsaved changes stay |
| `update_tags` | Sets or clears tag fields on one or more files |
| `number_tracks`, `titles_from_file_names` | The bulk tools of the Tags menu |
| `set_artwork`, `remove_artwork` | Cover art from an image file, a YouTube video, or each file's own video |
| `set_rename` | The name a file gets on save: keep, Artist - Title, or a name you choose |
| `revert` | Throws away unsaved changes, as File → Revert does |
| `save` | Writes the unsaved changes, as ⌘S does, and says per file what happened |
| `remember_artist`, `forget_artist` | The remembered artist folders of the sidebar |

Every tool calls the same code as the window's buttons and menus. `update_tags` takes `changes`, merged into the files' current tags: a field set to a string is changed on every file, `null` or an empty string clears it, and fields left out stay as they are. An unknown field or argument is refused with the list of known ones. Files are named by their id or absolute path; ids last until Tagwell quits, and a rename changes the path, so every answer gives the current one.

## Safety

- **Edits wait in the window.** A tool's change shows at once as an unsaved edit (the orange dot), exactly like one you type, and you can revert it. Only `save` writes files, through the same save as ⌘S: one file at a time with the progress window, only the changed fields rewritten, the audio and the rest of the tag untouched.
- **Changes need your permission.** With **Allow changes** off, the tools can read the tags and cover art of the files you opened yourself, search YouTube, and select files or take them off the list (never from disk, and never files with unsaved changes). Every tool that opens other files or changes tags, cover art, artists or files is refused with a message that says to ask you. So with it off, a client reads nothing on your disk that you did not open in Tagwell.
- **Files are never deleted or overwritten.** No tool deletes a file from disk. A rename never overwrites an existing file. `remove_from_list` only takes files off the list, and refuses files with unsaved changes rather than throwing those away.
- **Destructive tools say so.** `save` and `revert` carry the MCP `destructiveHint`, and the server asks clients to confirm with you before saving many files or throwing away your edits.
- **Only programs that can read the token file get in.** Every request to `/mcp` needs `Authorization: Bearer <token>`. The token is 32 random bytes in `mcp-token`, readable only by you (mode 0600). **New Token…** replaces it at once.
- **The bridge checks who answers before it sends the token.** When Tagwell was killed, its endpoint file can stay behind, and another program may listen on the port by now. So `Tagwell mcp` first asks the server to prove it holds the token (an HMAC of a random value and the server's own address, at `/mcp/identity`) and sends the token only to a server that can. The address in the proof stops a relay on another port, such as a local debugging proxy, from passing Tagwell's proof on. The bridge also ignores proxies and follows no redirects.
- **Web pages are refused.** The server listens on `127.0.0.1` only and, on every path, refuses any `Host` other than `localhost` or `127.0.0.1` (DNS rebinding) and every request with an `Origin` header, which browsers send and MCP clients do not.
- **A broken call is not repeated.** When the connection to Tagwell breaks during a tool call, the bridge reports it instead of sending the call again, since the change may already have been made. A call the server refused before running it (an old token after **New Token…**) is sent once more with the new token.
- **One server per data folder.** A second Tagwell on a port that is taken says so on its settings page and leaves the first one's endpoint file alone.
- **Idle connections are closed.** A connection that does not send its request within 30 seconds is closed, and the server serves at most 64 connections at once.

## Why the server is inside the app

An edit in Tagwell is more than bytes in a file: it waits as an unsaved change you can see and revert, a save reads the file again and replaces only the changed frames, renames never overwrite, and saved artists are remembered. A separate program writing MP3 files would skip all of that, and the window would not know. So the server runs in the app process and calls the same code as the window, and `Tagwell mcp` only forwards stdio to it. The code is in `Sources/Tagwell/MCP`; the tests are in `Tests/TagwellTests/MCPTests.swift`.
