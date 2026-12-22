---
name: rex-preview
description: Show and update interactive HTML previews in a Rex terminal split on macOS. Use when the user asks for a visual preview, UI mockup, design variations, or a clickable component demo while working in Rex, or explicitly requests Rex Preview. Skip unrelated code changes and requests for a different preview destination.
---

# Rex Preview

Use the installed `rex-preview` CLI (fallback `$HOME/.local/bin/rex-preview`). It opens a right-hand WebKit pane and reuses it within the same Rex tab. Run from the agent's shell so the CLI inherits the Rex block. Outside Rex, use this workflow only if the user requested Rex. A missing or stale block can target the focused tab.

## Choose the source

- For an existing self-contained HTML file, pass its path directly. Preserve the file unless edits were requested.
- For a design concept, create a UTF-8 HTML document with inline CSS, JavaScript, and embedded assets. Use a fresh directory from `mktemp -d` and save `preview.html` there unless a project file was requested. Keep the path available for revisions. Give multiple variants a visible switcher within one document.
- For an existing React component, inspect its source and styles. Use a self-contained build if available. Identify a standalone approximation as a mockup. If the user needs the live app, follow the project's development workflow and explain that Rex Preview currently accepts HTML files only.
- Keep interaction local. Use sample data. Remote assets, sibling files, external scripts, and form submissions are restricted. Avoid real credentials and sensitive data.

## Show and iterate

Run `rex-preview open "$file"` with the actual file path, then check `rex-preview status`. Confirm the path and block ID match, and look for errors. Visibility can settle after loading. Recheck briefly before reporting a hidden pane. If the tab changed, avoid changing another preview. A successful load alone cannot verify the design or interactions.

On follow-ups edit the same generated file. Saves trigger a full reload. Check that the load count increases. If the pane closed, reopen the file. If the source changed, call open with the new path. Use `rex-preview reload` for a manual refresh and `rex-preview close` when the user asks to dismiss the current preview.

Keep the result brief. Say what is available to try. If Rex is inaccessible, preserve the HTML and report the exact path and failure. Do not install RexWeb or start a server for a standalone preview.
