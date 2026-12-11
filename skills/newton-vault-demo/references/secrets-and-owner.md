# Secrets vs Shield owner

The gateway takes no API keys. VaultKit 3.1 signs every gateway call with
the curator `walletClient` (or a `session` from `@newton-xyz/sdk`
`createNewtonSession`). `newt_storeEncryptedSecrets` admits the upload only
when that signer **is** Shield `getOwner()`, read fresh from chain. Otherwise
it returns `AuthorizationFailed: policy client … owned by <owner>, not by
caller <signer>`.

Do not print those addresses from logs into a place that looks like a
secret. The error body names public Ethereum addresses.

## Default: the curator stays owner

1. `createShield` (curator key; curator is owner + approved delegate)
2. `setParams`
3. Grant allocator on the vault
4. `uploadSecrets` (signed by the curator, the owner)
5. Typed allow / deny

No transfer and no second identity. The curator can later `setParams`,
replace the ordered set, and re-upload secrets on the same clone.

## Optional: transfer to another wallet

Only when the user asks for another owner (for example a dashboard wallet).
Do every owner step first:

1. Steps 1–4 above
2. `setApprovedDelegate(curator, true)` so the curator key can still send
   the on-chain `executeDirect` (the gateway signer changes; see below)
3. `setPolicyClientOwner(otherWallet)` (do not invent the address)
4. Typed allow / deny

After step 3 the curator **cannot** `setPolicies`, `setParams`, or upload
secrets on that clone. The new owner signs those, with its own key or a
session it grants (`createShield({ session })`). It replaces the ordered
policy set with `setPolicies` on the same clone (1–8, full list each time).
That bumps `policyRevision` and invalidates old attestations. Do not deploy
a new Shield version just to change the set.

After step 3 the gateway also refuses the curator's evaluate calls
(`newt_createTask`). It admits the client's `getOwner()`, or a caller for
which the client's `isDelegator(caller)` is true (`NewtonPolicyClient`
`approveDelegator`), and a delegator's request must carry the intent
signature. The Shield's `setApprovedDelegate` is a different list: it only
decides who may call `execute` / `executeDirect` on chain, and the gateway
does not read it. The `NewtonPolicyClient` that VaultKit's Shield builds on
has no `approveDelegator`, so after a transfer every gateway call (evaluate,
secrets, simulate) must be signed by the new owner or a session it grants.

## Order that failed in dogfood

Owner transfer **before** `setParams` of the envelope Policy left a clone
that could not retarget params. The next Policy needed
`createShield({ version: n+1n, allowNewVersion: true })`. With wallet auth,
a transfer before `uploadSecrets` also blocks the curator's upload.

## `setApprovedDelegate`

The initial Shield owner is an approved delegate at clone init. After an
ownership handoff, the old curator key is no longer owner; it must be an
approved delegate to send the on-chain call behind `sendCall` / typed
`reallocate`. That does not admit it at the gateway: the evaluate request
must be signed by the new owner or a session it grants.
