# PolicyClient handoff manifests

## Consume `newton-policy` output

Read the policy handoff file before writing Solidity or sending txs. Default
path: `<policy-dir>/dist/policy-handoff.json`. Schema:
[newton-policy/references/handoff.md](../../newton-policy/references/handoff.md).

Do **not** reconstruct chain ID, Policy addresses, entrypoint, params path,
or `functionSignature` from chat when this file exists. One policy handoff
is one Policy. A client set is 1–8 of those files, in evaluation order. If
`policy` is `null`, implement and test locally; stop before live
`setPolicies` until `newton-policy` fills it.

Leave `policyData` empty. Protocol 0.7 does not bind a PolicyData array.
WASM lives on the Policy (`wasmCid`, empty for pure Rego). Do not reorder
the set when you copy addresses into `setPolicies`.

Match `intent.functionSignature` byte-for-byte in the client. Named vs unnamed
parameter lists are different strings.

## Produce client output

After tests (and after live wiring when requested), write
[templates/client-handoff.json](../templates/client-handoff.json) to the
Foundry project root as `client-handoff.json`.

Never put private keys, RPC URLs, JWTs, or secrets JSON in this file.

| Field | Required | Notes |
|---|---|---|
| `schemaVersion` | yes | `1` |
| `kind` | yes | `"newton-policy-client-handoff"` |
| `chainId` / `environment` | yes / no | Copy from the policy handoff |
| `policyHandoff` | yes | Path of the file that was consumed |
| `policyClient` | after deploy | Client address, else `null` |
| `protectedFunction` | yes | Solidity entrypoint that validates then executes |
| `userArgs` | yes for UI | Application args before `Task` / `TaskResponse` / `signatureData` |
| `target` | when known | Concrete `intent.to` address (token or other); else `null` |
| `needsTokenApproval` | yes for UI | `true` when the connected wallet must `approve` the client |
| `intent` | yes | Same encoding as the policy handoff |
| `policy` | after wiring | First policy address, else `null`. A set uses `policies` |
| `policies` | after wiring | Ordered `{ policy, handoff, expireAfterBlocks }`, length 1–8 |
| `policyId` / `policyRevision` | after wiring | From `getPolicySetSnapshot()`, else `null` |
| `taskManager` / `owner` | after wiring | From getters |
| `ownerIsLoginWallet` | after wiring | `true` only after a verified `setPolicyClientOwner` to the user's wallet; `false` while the local key owns the client |
| `registered` | after wiring | Whether `registerClient` ran |
| `policyClientRegistry` | if registered | Registry address, else `null` |

`newton-policy` secrets upload needs `policyClient`, each Policy address
whose WASM calls `getSecrets()`, and a signer that is `getOwner()` (the
gateway admits only the owner, or a session it granted). While the local key
owns the client, it signs the upload. After a transfer, the user's wallet
must sign it.

Vault attach (`newton-vault-shield`) does not consume this file; it
consumes the policy handoff and writes `shield-handoff.json`. Do not write
a fake client-handoff to satisfy a Morpho brief.

`newton-demo` copies `chainId`, `policyClient`, `userArgs`, `target`,
`needsTokenApproval`, and `intent` into `demo-config.json`. Keep
`functionSignature` in the named UTF-8 form. Never put keys or RPC URLs in
this file.
