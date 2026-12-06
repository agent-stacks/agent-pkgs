# Reference

Precise contracts for agent-pkgs' interfaces.

| Doc | What it covers |
| -------------------------------------------- | -------------- |
| [import-contract.md](import-contract.md) | The import→builder contract: the generated file shape, skill selection, output layout, passthru schema |
| [build-agent-plugin.md](build-agent-plugin.md) | Every `buildAgentPlugin` argument, the runtime substitution pass, the extension point |
| [mk-agent-stack.md](mk-agent-stack.md) | The `mkAgentStack` public API: harness forms, outputs, what fails to evaluate |
| [plugin-audit.md](plugin-audit.md) | `audit.json`: the recorded plugin audit, when CI refreshes it, the dashboard, what it is not |
| [pi.md](pi.md) | The patched `pi`: where it is built, its version suffix, its patches |

The `agent-stacks` commands these contracts meet — `import`,
`check-plugin`, `launch` — are documented in the agent-stacks repo
under `docs/reference/`. These pages link there instead of describing
them a second time.
