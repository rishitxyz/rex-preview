# Rex Preview

Preview interactive HTML beside your terminal in [Rex](https://www.superlogical.com/rex) on macOS. Each tab reuses one WebKit pane. Save the file to reload it.

![Claude Code in a Rex pane, asked for an interactive pricing card preview, with the live card open in the pane on its right](docs/screenshot.png)

## Try it

You'll need the Rex CLI, Python 3.9 or later, and Xcode Command Line Tools. Run these commands in Rex.

```sh
git clone https://github.com/rishitxyz/rex-preview.git
cd rex-preview
make
./rex-preview open examples/login.html
```

Edit the example or open your own file with `./rex-preview open design.html`. Run `./rex-preview close` to dismiss the pane.

Use trusted, self-contained HTML with inline CSS, JavaScript, and embedded images. Dev server URLs and external assets aren't supported.

Rex window screenshots show a still of the preview. The helper sends this image to the terminal after loads, resizes, and interactions. To capture the exact animation frame, use Shift-Command-4 and drag over the window.

## Use with Codex or Claude Code

From the repo, link the launcher and the [shared skill](skills/rex-preview/SKILL.md) for your agent. Keep the checkout in place.

```sh
mkdir -p ~/.local/bin
ln -s "$PWD/rex-preview" ~/.local/bin/rex-preview

# Codex
mkdir -p ~/.codex/skills
ln -s "$PWD/skills/rex-preview" ~/.codex/skills/

# Claude Code
mkdir -p ~/.claude/skills
ln -s "$PWD/skills/rex-preview" ~/.claude/skills/
```

Start a new session in Rex and ask "Show me an interactive preview of three pricing card designs."

Pane tracking adapts code from [RexWeb](https://github.com/acoyfellow/rexweb) under its [MIT license](LICENSE-RexWeb).
