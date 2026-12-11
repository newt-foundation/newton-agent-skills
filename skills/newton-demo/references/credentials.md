# Credentials for the demo app

Same rules as `newton-policy` and `newton-policy-client`, plus Next.js
specifics.

## Never

- Ask the user to paste a dashboard JWT, private key, session file, or RPC
  credential into chat
- Put `NEWTON_SIGNER_KEY` in client components, `demo-config.json`, or any
  `NEXT_PUBLIC_*` variable
- Commit `.env`, `.env.local`, secrets JSON, or private keys
- Source a project-local `.env` for `newton-cli` / Foundry (those stay in
  the process environment or `~/.newton/.env`)
- Sign gateway calls in the browser with a server key
- Invent private keys, credential-bearing RPC URLs, contract addresses, or
  chain IDs. Ethereum Sepolia may use
  `https://ethereum-sepolia-rpc.publicnode.com` when `RPC_URL` /
  `NEXT_PUBLIC_RPC_URL` is unset.

## Where values live

| Secret | Where |
|---|---|
| `PRIVATE_KEY` (Foundry deploy) | Process env or `~/.newton/.env` |
| `RPC_URL` (Foundry / CLI) | Process env or `~/.newton/.env`. Ethereum Sepolia default: `https://ethereum-sepolia-rpc.publicnode.com` |
| `NEWTON_SIGNER_KEY` (gateway signer) | Key of the PolicyClient owner or an approved delegator. The user injects it into `demos/<slug>/.env.local` for Next, or the host's env (Vercel). Not `~/.newton/.env`. |
| `NEXT_PUBLIC_RPC_URL` | Optional public RPC for wagmi; not a secret if it is a public endpoint. Sepolia default is the same PublicNode URL if unset. |
| Policy WASM secrets | `newton-cli secrets upload`, signed by `getOwner()`; never in the demo form |

`.env.local` is allowed **only** for the generated Next.js app because Next
loads it automatically. Keep it gitignored. Do not copy it into the skills
repo.

## Server vs browser

EIP-712 intent signing happens in the **browser** with the user's wallet.
`evaluateIntentDirect` happens in the **Route Handler**, and
`@newton-xyz/sdk` 1.5 signs that gateway request (`X-Newton-Auth`) with
`NEWTON_SIGNER_KEY`. The gateway takes no API keys.

The gateway admits `newt_createTask` only when the request signer is the
PolicyClient's `getOwner()` or an approved delegator. Pick the signer:

| Signer | When | Risk if leaked |
|---|---|---|
| Approved delegator key (preferred) | A fresh key with no funds; the owner adds it with `approveDelegator` (SDK `signDelegatorApproval` + `approveDelegator`) | Can create tasks for this client; cannot upload secrets or `setPolicies` |
| Owner key | Local dogfood while the deploy key is still `getOwner()` | Can also replace client-scoped secrets and the policy set |

Approve the delegator **before** any `setPolicyClientOwner` to a wallet this
skill cannot sign for. Keep the key on the server either way.

The signer key is not the user's identity. It never holds user funds and is
never shown as the connected wallet. `intent.from` is the connected wallet.

## Verify without printing

At the evaluate checkpoint, confirm `NEWTON_SIGNER_KEY` is set in the demo
app environment, and that its address is `getOwner()` or `isDelegator` on the
PolicyClient. Confirm only presence and the address. Never print the key,
never echo `X-Newton-Auth` headers, and never dump signed intents that embed
secret `wasm_args`.
