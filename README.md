# Nullpools ledger (Starknet)

A mailbox for signed orders. It holds no funds, has no owner, no upgrade path and no storage. Each call
validates its inputs and emits an event; relayers read the events and execute orders on the EVM vault,
which verifies the ML-DSA signature itself. Nothing crosses chains: the ledger only carries messages.
See [STARKNET_LEDGER.md](https://github.com/nullpoolscom/nullpools-docs/blob/main/STARKNET_LEDGER.md) in `nullpools-docs`.

```
scarb build
snforge test
```

Status: builds with Scarb 2.14.0 and passes its 12 Starknet Foundry tests on GitHub Actions
(`.github/workflows/ci.yml`, log published to the `ci-logs` branch). Deployed on Starknet mainnet.

## Deployed

Starknet mainnet: [`0x02e783bb4048cc218c921ad426f479ebf3b29c6091e1cc32b00e93f537d688e1`](https://voyager.online/contract/0x02e783bb4048cc218c921ad426f479ebf3b29c6091e1cc32b00e93f537d688e1#events)

Class hash: [`0x206fca493b2839c63714fc55f458715a117aebaa7714e60a3de87346cf4efd2`](https://voyager.online/class/0x206fca493b2839c63714fc55f458715a117aebaa7714e60a3de87346cf4efd2). Source verified on Voyager.
