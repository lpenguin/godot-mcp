# Setup Guide

## 1. Install the plugin

Copy `godot_plugin/addons/lpenguin-mcp-server/` into your Godot project's `addons/` directory:

```
your_project/
└── addons/
    └── lpenguin-mcp-server/
        ├── plugin.cfg
        └── mcp_server.gd
```

## 2. Enable the plugin

Open your project in Godot 4, go to **Project → Project Settings → Plugins**, and enable **MCP Server**.

You should see in the Output panel:
```
[godot-mcp] Listening on http://localhost:9080/mcp
```

## 3. Configure Claude Desktop

Edit your Claude Desktop config file:
- **macOS**: `~/Library/Application Support/Claude/claude_desktop_config.json`
- **Windows**: `%APPDATA%\Claude\claude_desktop_config.json`

```json
{
  "mcpServers": {
    "godot": {
      "url": "http://localhost:9080/mcp"
    }
  }
}
```

Restart Claude Desktop.

## 4. Verify

Test the connection with `curl` while Godot is running:

```bash
curl -s -X POST http://localhost:9080/mcp \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}' | python3 -m json.tool
```

You should see a list of 6 tools (`get_uid`, `rescan_filesystem`, `move_resource`, `list_project_files`, `read_file`, `write_file`).

## Troubleshooting

**Plugin not starting** — Check the Godot Output panel for errors. Try disabling and re-enabling the plugin.

**Port already in use** — Another process is on port 9080. Change `MCP_PORT` at the top of `mcp_server.gd` and update the URL in your Claude config.

**Claude Desktop can't connect** — Ensure you're using Claude Desktop 0.10+ which supports the `url` (HTTP) transport. Older versions only support `command` (stdio) transport.
