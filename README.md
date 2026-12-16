# Nullpools Starknet ledger

A mailbox for signed orders. It holds no funds, has no owner, no upgrade path and no storage. Each call
validates its inputs and emits an event; relayers read the events and execute orders on the EVM vault,
which verifies the ML-DSA signature itself. Design notes are in the docs repo (`nullpools-docs`).

```
scarb build
snforge test
```

Status: builds with Scarb 2.14.0 and passes its 12 Starknet Foundry tests on GitHub Actions
(`.github/workflows/ci.yml`, log published to the `ci-logs` branch). Unaudited and not deployed.
