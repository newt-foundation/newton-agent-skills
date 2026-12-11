# Credentials for VaultKit attach

Same rules as `newton-policy`. VaultKit reads secrets from the process
environment (and this skill also accepts `~/.newton/.env` for the curator
key and RPC).

## Never

- Ask the user to paste a dashboard JWT, private key, session, or RPC
  credential into chat
- Commit `.env`, secrets JSON, or private keys
- Source a project-local `.env`, a `.env` beside a user-specified CLI
  binary, another repo checkout, or shell rc files
- Print pack API keys, `PRIVATE_KEY`, or credential-bearing RPC URLs
- Invent private keys, vault addresses, Policy addresses, chain IDs, or
  market params. Ethereum Sepolia may use
  `https://ethereum-sepolia-rpc.publicnode.com` when `RPC_URL` is unset.
  Base Sepolia may use `https://base-sepolia-rpc.publicnode.com`

## Where values live

| Secret | Where |
|---|---|
| `PRIVATE_KEY` (curator / VaultKit `walletClient`) | Process env or `~/.newton/.env`. VaultKit docs sometimes call this `CURATOR_PRIVATE_KEY`; use `PRIVATE_KEY` |
| `RPC_URL` | Process env or `~/.newton/.env`. Ethereum Sepolia default: `https://ethereum-sepolia-rpc.publicnode.com`. Base Sepolia default: `https://base-sepolia-rpc.publicnode.com`. If `RPC_URL` is Ethereum Sepolia while `chainId` is `84532`, use the Base Sepolia default instead |
| Pack oracle secrets (`VAULTSFYI_API_KEY`, …) | Process env. Pass into `shield.uploadSecrets({ <pack_id>: { ... } })`. Never chat, never handoff JSON |

[templates/.env.example](../templates/.env.example) is a **name checklist**
only. Do not populate it and do not commit filled values.

## Two identities (do not conflate them)

| Role | Who | What it signs |
|---|---|---|
| Curator key | `PRIVATE_KEY` | `createShield`, `setParams`, typed actions, `setApprovedDelegate`, and every VaultKit gateway call (`X-Newton-Auth`) |
| Other owner (optional) | A wallet the user names | After a transfer: `setParams` / `setPolicies` and `uploadSecrets` |

There is no gateway API key. The gateway admits `uploadSecrets` only when
the signer is Shield `getOwner()`. A fresh clone's owner is the curator, so
the curator key uploads. Do **not** skip that check.

Order: `setParams`, `uploadSecrets`, and `setApprovedDelegate(curator)`
**before** any `setPolicyClientOwner(otherWallet)`. After the transfer the
curator cannot `setParams` / `setPolicies` or upload secrets on that clone;
the new owner signs those (its key, or a `createNewtonSession` session
passed to `createShield({ session })`). The owner can replace the ordered
set (1–8) on that same clone.
Details: [`newton-vault-demo` secrets-and-owner.md](../../newton-vault-demo/references/secrets-and-owner.md).

The initial Shield owner is an approved delegate at clone init. After an
ownership handoff, confirm `isApprovedDelegate(curator)` before typed
actions.

## Newton `env` vs chain

VaultKit `definePolicy({ env: 'prod' })` is the Newton **gateway stack**.
On Base Sepolia / Ethereum Sepolia that is testnet production. Always
`prod`. Do not pass `stagef`. Chain selection is `chainId` (`84532`,
`11155111`, `8453`, `1`).

A `401` from the gateway means the request signature was missing or
refused: VaultKit before 3.1 (sends an API key), or a clock that is off.
A `403` `AuthorizationFailed` means the signer is not `getOwner()`.

## Verify without printing

At the live-attach checkpoint, confirm presence of `PRIVATE_KEY` and
`RPC_URL` (or the Sepolia default). Confirm pack secret **names** required by
the policy. Never print values, never echo `X-Newton-Auth` headers, and
never dump `wasmArgs` that embed secrets.
