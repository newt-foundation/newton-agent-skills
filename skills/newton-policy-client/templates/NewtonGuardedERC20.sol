// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.27;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {INewtonProverTaskManager} from "newton-contracts/src/interfaces/INewtonProverTaskManager.sol";
import {NewtonMessage} from "newton-contracts/src/core/NewtonMessage.sol";
import {NewtonPolicyClient} from "newton-contracts/src/mixins/NewtonPolicyClient.sol";

/// @title NewtonGuardedERC20
/// @notice Canonical Newton-guarded ERC-20: the token is its own policy client,
///         and its ERC-20 ABI is unchanged.
///
///         1. The caller (or an approved delegator carrying the caller's signed
///            intent) calls `registerAttestation` with the Newton task, task
///            response and BLS signature data for one exact call, for example
///            `transfer(bob, 100)`. The BLS signature is verified once, here,
///            by the TaskManager, which records the verified attestation.
///         2. The token stores only the task ID, keyed by (caller, hash of the
///            call's ABI encoding).
///         3. The caller makes the plain ERC-20 call. The guard rebuilds the
///            intent from the call, spends the stored task ID and asks the
///            TaskManager whether that attestation is still live (approved,
///            not expired, not challenged, policy set unchanged).
///
///         Nothing is appended to calldata and no signature is stored, so a
///         normal wallet send works once the approval is registered.
///
/// @dev Deploy, then `policyClientOwner` calls inherited `setPolicies` (1–8
///      policies). `register` and the call must land within the policy's
///      `expireAfter` blocks. Registering the same call twice replaces the
///      first approval. Contracts that call `transfer` without registering
///      first (DEX routers, lending markets) revert: that is the point of the
///      gate. The function signatures below must match the policy's
///      `decoded_function_signature` (named parameters), see
///      references/guarded-token.md.
contract NewtonGuardedERC20 is ERC20, NewtonPolicyClient {
    error InvalidIntentTarget(address actual);
    error InvalidIntentValue(uint256 value);
    error UnguardedSelector(bytes4 selector);
    error InvalidFunctionSignature();
    error PolicyDenied();
    error NoAttestation(address caller, bytes4 selector);
    error AttestationNotLive(bytes32 taskId);
    error NotMinter(address caller);

    string internal constant TRANSFER_SIG = "function transfer(address to, uint256 amount)";
    string internal constant TRANSFER_FROM_SIG = "function transferFrom(address from, address to, uint256 amount)";
    string internal constant MINT_SIG = "function mint(address to, uint256 amount)";
    string internal constant BURN_SIG = "function burn(uint256 amount)";

    /// @notice The registered, unspent attestation for one exact call by one caller.
    mapping(address caller => mapping(bytes32 callHash => bytes32 taskId)) public pendingTask;
    address public minter;

    event AttestationRegistered(address indexed caller, bytes4 indexed selector, bytes32 callHash, bytes32 taskId);
    event AttestationSpent(address indexed caller, bytes4 indexed selector, bytes32 taskId);
    event MinterSet(address minter);

    constructor(
        string memory name_,
        string memory symbol_,
        address policyTaskManager_,
        address policyClientOwner_,
        address minter_
    ) ERC20(name_, symbol_) {
        require(policyTaskManager_ != address(0) && policyClientOwner_ != address(0));
        minter = minter_;
        _initNewtonPolicyClient(policyTaskManager_, policyClientOwner_);
    }

    // --- Registration --------------------------------------------------------

    /// @notice Verify a Newton attestation for one guarded call and store it for `intent.from`.
    /// @return callHash keccak256 of the call's ABI encoding, the key the call is matched by.
    function registerAttestation(
        INewtonProverTaskManager.Task calldata task,
        INewtonProverTaskManager.TaskResponse calldata taskResponse,
        bytes calldata signatureData
    ) external returns (bytes32 callHash) {
        NewtonMessage.Intent calldata intent = taskResponse.intent;
        require(intent.to == address(this), InvalidIntentTarget(intent.to));
        require(intent.value == 0, InvalidIntentValue(intent.value));
        bytes4 selector = intent.data.length >= 4 ? bytes4(intent.data[:4]) : bytes4(0);
        string memory sig = _signatureFor(selector);
        require(bytes(sig).length != 0, UnguardedSelector(selector));
        require(keccak256(intent.functionSignature) == keccak256(bytes(sig)), InvalidFunctionSignature());

        // Checks policy ID, chain ID and intent sender, then the BLS signature.
        // The TaskManager marks the task spent, so it cannot be registered twice.
        require(_validateAttestationDirect(task, taskResponse, signatureData), PolicyDenied());

        callHash = keccak256(intent.data);
        pendingTask[intent.from][callHash] = taskResponse.taskId;
        emit AttestationRegistered(intent.from, selector, callHash, taskResponse.taskId);
    }

    // --- Guarded ERC-20 surface (ABI unchanged) --------------------------------

    function transfer(address to, uint256 amount) public override returns (bool) {
        _spend(this.transfer.selector, abi.encodeCall(this.transfer, (to, amount)));
        return super.transfer(to, amount);
    }

    /// @dev The intent's `from` is the spender (msg.sender), not the token owner.
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        _spend(this.transferFrom.selector, abi.encodeCall(this.transferFrom, (from, to, amount)));
        return super.transferFrom(from, to, amount);
    }

    function mint(address to, uint256 amount) external {
        require(msg.sender == minter, NotMinter(msg.sender));
        _spend(this.mint.selector, abi.encodeCall(this.mint, (to, amount)));
        _mint(to, amount);
    }

    function burn(uint256 amount) external {
        _spend(this.burn.selector, abi.encodeCall(this.burn, (amount)));
        _burn(msg.sender, amount);
    }

    function setMinter(address minter_) external onlyPolicyClientOwner {
        minter = minter_;
        emit MinterSet(minter_);
    }

    // --- Internals -------------------------------------------------------------

    /// @dev Keys on the canonical ABI encoding rather than msg.data, so a wallet
    ///      that appends bytes to calldata (attribution suffixes) still matches.
    function _spend(bytes4 selector, bytes memory data) internal {
        bytes32 callHash = keccak256(data);
        bytes32 taskId = pendingTask[msg.sender][callHash];
        require(taskId != bytes32(0), NoAttestation(msg.sender, selector));
        delete pendingTask[msg.sender][callHash];

        NewtonMessage.Intent memory intent = NewtonMessage.Intent({
            from: msg.sender,
            to: address(this),
            value: 0,
            data: data,
            chainId: block.chainid,
            functionSignature: bytes(_signatureFor(selector))
        });
        require(
            INewtonProverTaskManager(_getNewtonPolicyTaskManager()).isAttestationDirectLive(address(this), taskId, intent),
            AttestationNotLive(taskId)
        );
        emit AttestationSpent(msg.sender, selector, taskId);
    }

    function _signatureFor(bytes4 selector) internal pure returns (string memory) {
        if (selector == this.transfer.selector) return TRANSFER_SIG;
        if (selector == this.transferFrom.selector) return TRANSFER_FROM_SIG;
        if (selector == this.mint.selector) return MINT_SIG;
        if (selector == this.burn.selector) return BURN_SIG;
        return "";
    }
}
