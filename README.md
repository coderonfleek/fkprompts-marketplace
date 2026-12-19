# FK Prompts marketplace

Claude Code plugins from FK Prompts. Each one is an automation I built and use myself, packaged so you can install it in one command.

## Add the marketplace

In Claude Code:

```
/plugin marketplace add coderonfleek/fkprompts-marketplace
```

Then install any plugin below with `/plugin install <plugin>@fkprompts`. To get new plugins and updates later:

```
/plugin marketplace update fkprompts
```

## Plugins

| Plugin | What it does | Platform | Install |
|---|---|---|---|
| [capscreen](plugins/capscreen/README.md) | Your own Loom: record a window with mic, system audio and a camera bubble, then play, trim and share Google Drive links from a private library. | macOS 15+ | `/plugin install capscreen@fkprompts` |

Each plugin's README covers setup, usage, requirements and how to uninstall.

## Repo layout

```
.claude-plugin/marketplace.json   the list of plugins Claude Code reads
plugins/<name>/                   one folder per plugin
  .claude-plugin/plugin.json      name, version, description
  README.md                       setup and usage
  skills/ commands/ hooks/ …      what the plugin adds to Claude Code
```

## More from FK Prompts

- X: [@fkprompts](https://x.com/fkprompts)
- LinkedIn: [Fikayo Adepoju](https://www.linkedin.com/in/fikayoadepoju/)
