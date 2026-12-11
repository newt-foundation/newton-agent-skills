# Orchestrate policy + client + demo

This skill is a conductor. It does not replace `newton-policy`,
`newton-policy-client`, or `newton-vault-shield`.

## Resume first

Before scaffolding anything, look for existing files:

| File | Default path |
|---|---|
| Policy handoff | `<policy-dir>/dist/policy-handoff.json` |
| Client handoff | Foundry project root `client-handoff.json` |
| Demo config | `demos/<slug>/demo-config.json` |

If both handoffs exist with addresses filled, skip to
[frontend.md](frontend.md). If a policy handoff is partial (`policy` still
`null`), you may still copy the Next.js template and fill placeholders, but
do not call `/api/evaluate` or send application txs. A published policy
address from `policy packs show` is not a client `setPolicies` by itself.

Do not reconstruct chain ID, Policy addresses, `functionSignature`, or
PolicyClient address from chat when a handoff file exists. A set is the
ordered `policies` array on the client handoff (1–8).

If the brief names published packs, load `newton-policy` and follow
[published-packs.md](../../newton-policy/references/published-packs.md).
Do not start a fresh-oracle scaffold.

If the brief attaches to an existing Morpho / Euler / Superform /
DemoVault, load `newton-vault-demo` (and `newton-vault-shield`) instead of
`newton-policy-client`. Consume `shield-handoff.json`. Do not inherit
`NewtonPolicyClient` on those vaults. Do not copy this skill's evaluate
page onto a Shield demo.

## Full path

1. Extract requirements ([brief.md](brief.md)).
2. Load `newton-policy` and run its workflow (local simulate before any
   deploy). Write `policy-handoff.json`.
3. Load `newton-policy-client` and run its workflow (Foundry tests before
   live `setPolicies`). Write `client-handoff.json`, including the frontend
   fields in that skill's [handoff.md](../../newton-policy-client/references/handoff.md).
4. Copy [templates/app/](../templates/app/) and fill `demo-config.json`.
5. Run locally. Live evaluate and the attested write need explicit
   confirmation.

Secrets upload (`newton-cli secrets upload`) stays in `newton-policy`. The
demo UI must not collect production secrets. If `secretsRequired` is true,
the policy skill must finish upload (signed by `getOwner()`) before a live
gateway evaluate will succeed.

## Checkpoints

Stop and get confirmation before:

| Checkpoint | Why |
|---|---|
| Missing product decisions | Do not invent policy rules or addresses |
| Live policy deploy | Uploads artifacts and spends gas |
| Live client deploy / `setPolicies` / owner transfer | Binds the ordered policy set on the client |
| First gateway evaluate | Signed by `NEWTON_SIGNER_KEY`; the gateway checks it is `getOwner()` or an approved delegator |
| First attested application tx | Moves user funds / state |
| Vercel / production deploy | Out of scope unless the user asked |

Foundry tests (`forge test`) must pass before the first live application tx.

## What not to do

- Re-author Rego because the UI needs a field — change the policy skill
  artifacts, then refresh the handoff
- Call `newton-cli policy-client` or `newton-cli task`
- Put `NEWTON_SIGNER_KEY` in the Next.js client bundle
- Vendor `newton-contracts` source into the demo app
- Commit `policies/`, `policy-clients/`, or `demos/` in this skills repo
