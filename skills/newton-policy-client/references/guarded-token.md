# Guarded token: register, then call

Use this when the protected contract is itself a token (ERC-20 or similar)
whose standard ABI must not change: `transfer`, `transferFrom`, `mint` and
`burn` keep their signatures, so wallets, explorers and indexers see a normal
token. Template: [NewtonGuardedERC20.sol](../templates/NewtonGuardedERC20.sol)
with [NewtonGuardedERC20.t.sol](../templates/NewtonGuardedERC20.t.sol).

If the token already exists and cannot be changed, use the wrapper pattern in
[canonical-pattern.md](canonical-pattern.md) instead
(`DirectERC20TransferPolicyClient`).

## Flow

1. The app builds the intent for the exact call, for example
   `transfer(bob, 100)`: `to` is the token, `value` is 0, `data` is the
   standard ABI encoding, and `functionSignature` is the template's signature
   string for that method. Submit it to the gateway as usual
   ([evaluate-intent-direct.md](evaluate-intent-direct.md)). `wasm_args`
  needs one entry per policy in the set, `""` for a pure-Rego policy.
2. The caller sends `registerAttestation(task, taskResponse, signatureData)`.
   The token checks target, value, selector and function signature, then calls
   `_validateAttestationDirect`. The TaskManager verifies the BLS signature
   once, marks the task spent, and records it (approved, expiration,
   `(client, intent, policyId)` binding). The token stores only
   `pendingTask[caller][keccak256(data)] = taskId`.
3. The caller makes the plain call. The guard re-encodes the arguments,
   looks up and deletes the task ID, rebuilds the intent and requires
   `TaskManager.isAttestationDirectLive(token, taskId, intent)`.

A delegator can send step 2 for the user with the user's signed intent; the
approval is still stored for `intent.from`, and the user makes the call.

`registerAttestation` takes the same three arguments as the TaskManager's
`validateAttestationDirect`. Send `include_validate_calldata: true` with
`newt_createTask` and the response's `validate_calldata` already holds them
ABI-encoded: decode it with the `registerAttestation` input types, or swap its
4-byte selector for `registerAttestation`'s.

## Verified live (Ethereum Sepolia, 2026-12-10)

Token `0x453ab6F85156cc0a58Cdf069735BA28c493f3455`, prod TaskManager, one
pure-Rego Policy (`0xdd247f28720Df163e7Ca595be18ff1F97979416a`) capping each
call's amount at 500:

| Call | Gateway | On chain |
|---|---|---|
| `mint(deployer, 400)` | allowed | register 1.46M gas, `mint` 307k, balance 400 |
| `transfer(0x…cafe, 100)` | allowed | register 1.46M gas, `transfer` 207k, recipient 100 |
| `transfer(0x…cafe, 600)` | denied | register reverts `PolicyDenied()` |
| `transfer` with no or a spent approval | — | reverts `NoAttestation` |

Gas is Sepolia's: it currently charges about 1,550 gas per byte of deployed
code (mainnet about 210), so the token's creation used 22.9M gas there. Set
`--gas-limit` from `cast estimate --create`, not from mainnet habits.

## Rules

- **Bind the exact call, not the caller's latest attestation.** The key is
  `(caller, keccak256(abi encoding))`, so an approval for `transfer(bob, 100)`
  cannot move 101 tokens or pay anyone else.
- **Re-encode, don't hash `msg.data`.** Some wallets append bytes to calldata
  (attribution suffixes). The template hashes `abi.encodeCall(...)` of the
  decoded arguments so those calls still match.
- **Single use.** `isAttestationDirectLive` has no replay protection of its
  own; the token deletes the approval before checking it. If the call reverts
  later (insufficient balance), the delete reverts with it and the approval
  survives.
- **Do not store signatures.** Signature data is hundreds of bytes and is
  already verified in step 2. Storing it costs about 20k gas per word and
  verifying late risks expiry.
- **Expiry.** The approval is live for the policy's `expireAfter` blocks from
  registration. Register and call within that window, or batch both in one
  transaction (smart account, EIP-7702 batch, multicall from the user).
- **Policy changes invalidate pending approvals.** `setPolicies` changes the
  live policy ID, so the binding check fails for anything registered before.
- **`transferFrom`:** the intent's `from` is the spender (`msg.sender`), not
  the token owner. Write the Rego against that.
- **`mint`:** the template also requires `msg.sender == minter`
  (`setMinter` is owner-only). Do not leave mint gated by the policy alone.
- **Function signatures must match the policy.** The template's strings use
  named parameters (`function transfer(address to, uint256 amount)`). They
  must equal the policy's `decoded_function_signature`; change both together.
- **Composability.** Contracts that call `transfer` without registering (DEX
  routers, lending markets) revert. Say so in the handoff.

## Checks before deploy

- `isAttestationDirectLive` exists on the target TaskManager. It answered
  (returned `false` for a dummy task) on Ethereum Sepolia prod and stagef,
  Ethereum mainnet, Base Sepolia and Base as of 2026-12-10. On other chains,
  run:

  ```bash
  cast call "$TASK_MANAGER" \
    'isAttestationDirectLive(address,bytes32,(address,address,uint256,bytes,uint256,bytes))(bool)' \
    0x0000000000000000000000000000000000000001 \
    0x0000000000000000000000000000000000000000000000000000000000000001 \
    '(0x0000000000000000000000000000000000000001,0x0000000000000000000000000000000000000001,0,0x,1,0x)' \
    --rpc-url "$RPC_URL"
  ```

  `false` means it exists; a revert with no data means it does not.
- `forge test` passes the template suite, including expiry, challenge,
  policy-change and suffix cases.
