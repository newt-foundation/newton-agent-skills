# Lite Next.js demo app

Copy [templates/app/](../templates/app/) to `demos/<slug>/` in the user's
workspace (this repo gitignores `demos/`). Do not start from a USDC-specific
page. Fill `demo-config.json` from the handoffs.

## Why App Router

Wallet connect and the attested write run in the browser. The gateway
signer key must not. A Next.js Route Handler is the smallest Vercel-native way
to keep `NEWTON_SIGNER_KEY` on the server. Do not put evaluate in a client
component.

Vite is not the primary template: you would still need a serverless proxy
for `newt_createTask`.

## Fill `demo-config.json`

Map from `client-handoff.json` (and the policy handoff it points at):

| Demo field | Source |
|---|---|
| `chainId` | Client / policy handoff |
| `policyClient` | `client-handoff.policyClient` (null until deployed) |
| `target` | Concrete `intent.to` when known; else `null` and the UI asks |
| `needsTokenApproval` | `true` only for `transferFrom`-style wrappers |
| `protectedFunction.name` | Solidity entrypoint name |
| `protectedFunction.userArgs` | Application args before `Task` |
| `intent.*` | Same named `functionSignature` / `dataEncoding` as the handoffs |
| `wasmArgs` | Optional JSON object for the oracle; `null` if unused |

Never put keys, RPC URLs, or secrets JSON in this file.

`userArgs` order is the protected function's user arguments and, for the
golden wrapper, the `intent.data` arguments. If those lists differ, document
the mapping in the handoff and wire the page explicitly.

## Run locally

```bash
cd demos/<slug>
cp .env.example .env.local   # user fills NEWTON_SIGNER_KEY; never paste in chat
npm install
npm run dev
```

Open the printed localhost URL. Confirm the connected wallet is the address
that will be `intent.from` / `msg.sender`.

The Route Handler uses `@newton-xyz/sdk` `evaluateIntentDirect`. `timeout`
is **seconds** (send `30`). The published SDK page sometimes labels this
field milliseconds; the gateway struct and
[evaluate-intent-direct.md](../../newton-policy-client/references/evaluate-intent-direct.md)
are seconds.

The Route Handler builds a viem `WalletClient` from `NEWTON_SIGNER_KEY` and
extends it with `newtonWalletClientActions()` (`@newton-xyz/sdk` 1.5 or
newer). The SDK signs each gateway call with that account. The key must be
the PolicyClient's `getOwner()` or an approved delegator
([credentials.md](credentials.md)). HTTP `newt_createTask` with a hand-built
`X-Newton-Auth` header, in `evaluate-intent-direct.md`, is an allowed
fallback.

The SDK takes `wasmArgs` as an array, one hex entry per policy in set order.
The template sends one entry (`"0x"` when `wasmArgs` is `null`). For a set of
more than one policy, send one entry per policy.

## Signing and evaluate

1. Build the gateway's fixed domain with `intentDomain()` in
   `lib/eip712.ts`: `"NewtonPolicyClient"`, `"1"`, the demo `chainId`, and
   `verifyingContract` = PolicyClient. Do not read the client's
   `eip712Domain()` or make the name configurable; the gateway rejects any
   other domain.
2. Sign typed data `Intent` in the browser (`value` and `chainId` are
   `BigInt`; `functionSignature` is hex UTF-8 of the **named** ABI string).
3. POST `{ policyClient, intent, intentSignature, wasmArgs? }` to
   `/api/evaluate`. Do not send any server key.
4. Allow is `taskResponse.allowed === true` (every policy in the set
   allowed). A gateway JSON field named `evaluation_result` is the same
   verdict when it is still present: non-zero means allow. Deny is a
   completed evaluation; do not retry as if the POST failed.
5. On allow, `writeContract` the protected function with normalized
   `task`, `taskResponse`, and `signatureData` (`blsSignature` in the SDK
   return). Gateway JSON may use snake_case and byte arrays; the Route
   Handler normalizes to viem hex (uint fields as `0x…` strings, not
   `BigInt` — `JSON.stringify` cannot serialize BigInt).

`functionSignature` must match the client `keccak256` check byte-for-byte.
Do not use the unnamed form from some public SDK examples.

## Token approval

If `needsTokenApproval` is true, show an ERC-20 `approve(policyClient, …)`
against `target` before the attested write. Do not hard-code a token symbol.

## Vercel env shape (do not deploy unless asked)

| Name | Where | Notes |
|---|---|---|
| `NEWTON_SIGNER_KEY` | Server env | Required. Owner or approved delegator key. Never `NEXT_PUBLIC_` |
| `NEXT_PUBLIC_RPC_URL` | Build / client | Optional public RPC. Ethereum Sepolia default: `https://ethereum-sepolia-rpc.publicnode.com` |
| `RPC_URL` | Server env | Optional; Route Handler falls back to `NEXT_PUBLIC_RPC_URL`, then the Sepolia public URL above, then the chain default |

Do not add `NEXT_PUBLIC_NEWTON_SIGNER_KEY`. Production deploy, preview URLs,
and custom domains are out of scope until the user asks.

## Do not

- Use `NEWTON_SIGNER_KEY` in a Client Component (a scraped owner key can
  `newt_createTask`, `secrets upload`, and `setPolicies` as `getOwner()`)
- Import `injected` from `wagmi/connectors` (that barrel pulls Coinbase
  `baseAccount` / optional `@x402/*`). Use `@wagmi/core` instead.
- Use `newton-cli task` or `newton-cli policy-client` from the app
- Submit the attested tx on deny
- Change `functionSignature` to make a public SDK snippet compile
