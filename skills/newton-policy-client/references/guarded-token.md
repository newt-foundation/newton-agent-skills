# Guarded ERC-20 that keeps the standard interface

[NewtonGuardedERC20.sol](../templates/NewtonGuardedERC20.sol) (tests:
[NewtonGuardedERC20.t.sol](../templates/NewtonGuardedERC20.t.sol)) is one way
to put Newton policies in front of a token whose ERC-20 interface must keep
working: `transfer`, `transferFrom`, `mint` and `burn` keep their signatures,
and a normal wallet send works once an approval is registered.

It is not the only Newton token design, and Newton has not picked a default
yet. Ask the user which they need before deploying one:

| Design | Holder transfer | Use when |
|---|---|---|
| This template | Register an attestation, then plain `transfer` | The token must stay usable by wallets that only know ERC-20 |
| `RestrictedToken` (`newton-prover-avs/contracts/examples/restricted/`) | `cosignedTransfer(task, response, sig)`; `transfer` always reverts | Every move must go through policy (restricted or regulated assets) |
| Appended calldata (Prism `TransferVerifier`, open PR) | Plain `transfer` with the attestation appended to calldata | One transaction, and only your app prepares transfers |
| Wrapper ([canonical-pattern.md](canonical-pattern.md)) | Wrapper's `transferWithAttestation` | The token already exists and cannot change |

## Flow

1. The app builds the intent for the exact call, for example
   `transfer(bob, 100)`: `to` is the token, `value` is 0, `data` is the
   standard ABI encoding, and `functionSignature` is the template's string for
   that method. The holder signs it and the app submits it to the gateway
   ([evaluate-intent-direct.md](evaluate-intent-direct.md)). `wasm_args` needs
   one entry per policy in the set, `""` for a pure-Rego policy.
2. Operators post their response on chain (`respondToTask`). For an allowed
   task this records an `Attestation` in the TaskManager. A denied task records
   none, so it can never be registered.
3. Anyone calls `registerAttestation(attestation)`. The token checks target,
   value, selector and function signature, then
   `TaskManager.isAttestationValid(token, attestation)`. No BLS signature is
   verified here. It stores the task ID, policy ID, expiration and intent
   signature under `(intent.from, keccak256(data))`.
4. The holder makes the plain call. The token re-encodes the arguments, looks
   up and deletes the entry, rebuilds the `Attestation` (the intent comes from
   the call) and spends it with `_validateAttestation`.

### Building the `Attestation`

| Field | Source |
|---|---|
| `taskId`, `policyId`, `intent`, `intentSignature` | The gateway response's `task` (with `include_validate_calldata: true`, the first argument of `validate_calldata`) |
| `policyClient` | The token |
| `expiration` | `AttestationValidator.attestationExpirations(taskId)`, set once operators post; `TaskManager.attestationValidator()` gives the address. The gateway response does not carry it |

Poll `isAttestationValid(token, attestation)` until it returns `true` before
sending `registerAttestation`. Load-balanced RPCs can briefly serve a node that
has not seen the post yet.

## Rules

- **Bind the exact call.** The key is `(caller, keccak256(abi encoding))`, so
  an approval for `transfer(bob, 100)` cannot move 101 tokens or pay anyone
  else.
- **Re-encode, don't hash `msg.data`.** Some wallets append bytes to calldata
  (attribution suffixes); the template hashes `abi.encodeCall(...)` of the
  decoded arguments so those calls still match.
- **Single use.** The TaskManager marks the attestation spent. If the call
  reverts later (insufficient balance), the whole call reverts and the
  approval survives.
- **Repeated identical calls need one attestation each.** Register the next
  one after the previous is spent. A newer attestation for the same pending
  call replaces an older one only if it expires later.
- **Expiry.** The expiration is set when operators post the response and
  counts from the task's reference block (about reference block plus the
  policy's `expireAfter` blocks). It does not restart at registration, so
  register and call soon after the post.
- **Policy changes invalidate pending approvals.** `setPolicies` changes the
  policy ID, and spending an attestation for the old ID reverts.
- **Leave `delegatorRequired` off.** The holder calls the token directly; with
  it on, `_validateAttestation` rejects the holder.
- **`transferFrom`:** the intent's `from` is the spender (`msg.sender`), not
  the token owner. Write the Rego against that.
- **`mint`:** the template also requires `msg.sender == minter` (`setMinter`
  is owner-only). Do not leave mint gated by the policy alone.
- **Function signatures must match the policy.** The template's strings use
  named parameters (`function transfer(address to, uint256 amount)`). They
  must equal the policy's `decoded_function_signature`; change both together.
- **Composability.** Contracts that call `transfer` without a registered
  approval (DEX routers, lending markets) revert. Say so in the handoff.

## Before deploy

- `forge test` passes the template suite.
- Contract creation on Ethereum Sepolia currently costs several times what it
  costs on mainnet per byte of code. Set `--gas-limit` from
  `cast estimate --create`, then confirm `cast receipt <tx> status` and
  `cast code` ([deployment-and-wiring.md](deployment-and-wiring.md)).
