# Configuration

TokenMaxx reads one JSON config file:

```text
~/.config/tokenmaxx/config.json
```

The file is written with `0600` permissions.

## Shape

```json
{
  "version": 5,
  "providers": [
    {
      "id": "codex",
      "enabled": false,
      "visible": true,
      "showInOverview": true,
      "allowAutoSelect": true,
      "source": "auto"
    },
    {
      "id": "claude",
      "enabled": false,
      "visible": true,
      "showInOverview": true,
      "allowAutoSelect": true,
      "source": "auto"
    },
    {
      "id": "gemini",
      "enabled": false,
      "visible": true,
      "showInOverview": true,
      "allowAutoSelect": true,
      "source": "auto"
    },
    {
      "id": "opencode",
      "enabled": false,
      "visible": true,
      "showInOverview": true,
      "allowAutoSelect": true,
      "source": "auto"
    },
    {
      "id": "zai",
      "enabled": false,
      "visible": true,
      "showInOverview": true,
      "allowAutoSelect": true,
      "source": "auto"
    },
    {
      "id": "ollama",
      "enabled": false,
      "visible": true,
      "showInOverview": true,
      "allowAutoSelect": true,
      "source": "auto"
    },
    {
      "id": "xai",
      "enabled": false,
      "visible": true,
      "showInOverview": true,
      "allowAutoSelect": true,
      "source": "auto"
    }
  ],
  "display": {
    "showHighestUsage": true,
    "selectedProvider": "codex",
    "showUsed": false,
    "displayMode": "both"
  },
  "runtime": {
    "refreshSeconds": 120,
    "refreshMode": "interval",
    "notificationCommand": "notify-send",
    "stateDir": "/home/user/.local/state/tokenmaxx",
    "waybarSignal": 9,
    "quickShellCommand": "quickshell",
    "quickShellShell": "/home/user/.local/share/tokenmaxx/frontend/quickshell/shell.qml"
  },
  "status": {
    "enabled": true,
    "refreshSeconds": 300
  },
  "notifications": {
    "enabled": false,
    "quotaWarnings": true,
    "incidentWarnings": true,
    "warningThreshold": 25,
    "criticalThreshold": 10,
    "restoredThreshold": 30
  },
  "history": {
    "enabled": true,
    "retentionDays": 30
  },
  "localUsage": {
    "enabled": true,
    "refreshSeconds": 900,
    "scanDays": 30,
    "hermesSkipProviders": []
  },
  "storage": {
    "enabled": false,
    "refreshSeconds": 3600
  },
  "privacy": {
    "hidePersonalInfo": false
  },
  "server": {
    "host": "127.0.0.1",
    "port": 8765
  }
}
```

## Semantics

- `enabled`: provider is refreshed by the daemon.
- `visible`: provider appears in the main UI.
- `showInOverview`: provider can appear in the overview row when it is also enabled and visible.
- `allowAutoSelect`: provider can win automatic highest-usage display.
- `showHighestUsage`: automatic display mode vs pinned provider.
- `selectedProvider`: pinned provider.
- `showUsed`: used vs remaining percent phrasing.
- `displayMode`: `both`, `percent`, or `pace`.
- `refreshMode`: `interval` refreshes on `refreshSeconds`; `manual` keeps the daemon resident without periodic provider refreshes.
- `status`: polls external service-status feeds for the supported providers.
- `notifications`: controls quota and incident desktop notifications through `runtime.notificationCommand`.
- `history`: retains daily cached quota/local-usage summaries.
- `localUsage`: scans local Codex, Claude, Gemini, and OpenCode logs for exact token records and Claude/OpenCode cost records. Z.ai and Ollama Cloud read their routed assistant messages from the OpenCode usage database; the coding plan reports no per-token cost. Every provider summary is cumulative across the clients that can drive it: the Hermes usage database is merged into each provider its rows name, and each summary carries a `sources` list naming the stores it covers. `localUsage.hermesSkipProviders` excludes specific providers from the Hermes merge, which is the documented remedy when a CLI already logs the same turns (for example Hermes driving the Codex app-server) or when an API key and a subscription share one Hermes provider id. The Hermes database path comes from `TOKENMAXX_HERMES_DB`, else `HERMES_HOME/state.db`, else `~/.hermes/state.db`.
- `storage`: optionally scans local provider state directories for footprint summaries.
- `privacy.hidePersonalInfo`: redacts account identity text in the UI.
- `server`: controls the read-only cached JSON server.

`make configure-user` preserves provider and display settings and updates only `runtime.quickShellShell`.

Supported provider IDs remain exactly `codex`, `claude`, `gemini`, `opencode`, `zai`, `ollama`, and `xai`.
Default provider entries are present but disabled; activate only the providers this machine should fetch.

Validate with:

```bash
tokenmaxx config validate
```
