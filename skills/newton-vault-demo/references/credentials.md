# Credentials for vault demos

Same never-print rules as `newton-policy`. Plus gateway signing and Base
Sepolia public RPCs.

## Never

- Ask the user to paste a dashboard JWT, private key, session, or RPC
  credential into chat
- Print pack keys, `PRIVATE_KEY`, or credential-bearing RPC URLs
- Put the curator key in client components, `demo-config.json`, or
  `NEXT_PUBLIC_*`
- Invent private keys, vault addresses, or chain IDs
- Source a project-local `.env` for `newton-cli` / VaultKit (those stay
  in the process environment or `~/.newton/.env`). The generated Next
  app may use gitignored `demos/<slug>/.env.local` only

## Gateway signing: no API key

The gateway issues no API keys. Every call carries an `X-Newton-Auth` wallet
signature.

| Consumer | Signs with |
|---|---|
| `newton-cli policy deploy` (CID upload) | `PRIVATE_KEY` (CLI 0.7.7+), or `--session` / `NEWTON_SESSION` |
| VaultKit `createShield` / evaluate / `uploadSecrets` | The curator `walletClient` (VaultKit 3.1), or a `session` |
| Next curator Route Handler | `PRIVATE_KEY` in `.env.local` (server) |

`uploadSecrets` is admitted only when the signer is Shield `getOwner()`. See
[secrets-and-owner.md](secrets-and-owner.md).

A `401` from the gateway means a missing or refused signature: CLI before
0.7.7, VaultKit before 3.1, or a clock that is off.

## RPC

| Chain | Default if `RPC_URL` unset |
|---|---|
| Ethereum Sepolia `11155111` | `https://ethereum-sepolia-rpc.publicnode.com` |
| Base Sepolia `84532` | `https://base-sepolia-rpc.publicnode.com` |

Also valid on Base Sepolia: `https://sepolia.base.org` (viem default).
Its `eth_getLogs` cap is ~10k blocks; PublicNode is ~50k. Neither can
scan ShieldFactory from deploy block to latest — always pass
`allowNewVersion: true` on `createShield` ([attach-traps.md](attach-traps.md)).

If `RPC_URL` is set to an Ethereum Sepolia URL while `chainId` is
`84532`, ignore it for this demo and use the Base Sepolia default. Do
not send Base Sepolia txs to Ethereum Sepolia.

## Pack secrets

Upload uses the pack's expected name `VAULTS_FYI_API_KEY`. If the machine
only has `VAULTSFYI_API_KEY`, map the alias at `uploadSecrets` time.
Never rename live dashboard secrets in chat.

If the brief names `chainalysis` / two allocators, also require
`CHAINALYSIS_SANCTIONS_KEY` at `uploadSecrets`. Do not print it.
`CHAINALYSIS_SCREENING_KEY` is only needed when `deny_on_high_risk_category`
is true.

## Next.js

| Secret | Where |
|---|---|
| `PRIVATE_KEY` | `demos/<slug>/.env.local` (server), curator Route Handler / typed script only |
| `NEXT_PUBLIC_RPC_URL` | optional public RPC; Base Sepolia default if unset |

`.env.local` is gitignored. Do not copy filled values into this skills
repo.
