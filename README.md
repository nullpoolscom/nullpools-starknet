# Nullpools Starknet

Cairo contracts for the Starknet side of Nullpools cross-chain asset representation and settlement.

## Components

- `NullpoolsOApp` — LayerZero V2 receiver boundary, asset/recipient checks, and settlement state.
- `NullToken` and `NullTokenFactory` — backed token representations and asset mapping.
- Starknet configuration and deployment scripts.

The STRK20 privacy pool is an external protocol. Nullpools code does not create private-note proofs or inspect private-note contents. Shielded credit must use the supported wallet flow and be confirmed by the configured privacy pool.

## Build and test

Requirements: Scarb, Starknet Foundry, Node.js 20 or newer, and pnpm 10.

```sh
pnpm install
pnpm build
pnpm test
```

The LayerZero Cairo libraries are installed by the package manifest. Build output and deployment manifests are generated locally and must not be committed.

## Network connectivity

Starknet Shadow Accounts and STRK20 provide the shielded-account layer. The protocol connects this account model with EVM networks including Robinhood Chain, Ethereum, Base, and BNB Chain, alongside Solana connectivity.
