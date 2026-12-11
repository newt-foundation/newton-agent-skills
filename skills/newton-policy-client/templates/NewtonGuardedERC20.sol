// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.27;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {INewtonProverTaskManager} from "newton-contracts/src/interfaces/INewtonProverTaskManager.sol";
import {NewtonMessage} from "newton-contracts/src/core/NewtonMessage.sol";
import {NewtonPolicyClient} from "newton-contracts/src/mixins/NewtonPolicyClient.sol";

/// @title NewtonGuardedERC20
/// @notice One way to guard an ERC-20 that must keep its standard interface:
///         the token is its own policy client, and `transfer`, `transferFrom`,
///         `mint` and `burn` keep their signatures. Not the only Newton token
///         design; see references/guarded-token.md before choosing it.
///
///         1. Newton operators post their response for the holder's intent
///            (`respondToTask`), which records an `Attestation` in the
///            TaskManager.
///         2. Anyone calls `registerAttestation(attestation)`. The token checks
///            it with `isAttestationValid` (no BLS work here) and stores it
///            under (intent.from, hash of the call's ABI encoding).
///         3. The holder makes the plain call. The token rebuilds the
///            attestation and spends it with `_validateAttestation`.
///
/// @dev Deploy, then `policyClientOwner` calls inherited `setPolicies` (1–8
///      policies). Leave `delegatorRequired` off: the holder calls the token
///      directly. The function signatures below must match the policy's
///      `decoded_function_signature` (named parameters).
contract NewtonGuardedERC20 is ERC20, NewtonPolicyClient {
    error InvalidPolicyClient(address actual);
    error InvalidIntentTarget(address actual);
    error InvalidIntentValue(uint256 value);
    error UnguardedSelector(bytes4 selector);
    error InvalidFunctionSignature();
    error AttestationNotValid(bytes32 taskId);
    error NotLaterAttestation(bytes32 taskId);
    error NoAttestation(address caller, bytes4 selector);
    error NotMinter(address caller);

    string internal constant TRANSFER_SIG = "function transfer(address to, uint256 amount)";
    string internal constant TRANSFER_FROM_SIG = "function transferFrom(address from, address to, uint256 amount)";
    string internal constant MINT_SIG = "function mint(address to, uint256 amount)";
    string internal constant BURN_SIG = "function burn(uint256 amount)";

    /// @notice What is needed to rebuild a registered attestation. The intent
    ///         itself is rebuilt from the call.
    struct Pending {
        bytes32 taskId;
        bytes32 policyId;
        uint32 expiration;
        bytes intentSignature;
    }

    mapping(address caller => mapping(bytes32 callHash => Pending)) internal _pending;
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

    // --- Registration (anyone) -------------------------------------------------

    /// @notice Store a posted, unspent attestation for one guarded call by `intent.from`.
    /// @dev Permissionless: validity comes from the TaskManager's record. A
    ///      second attestation for the same call replaces the first only if
    ///      it expires later.
    /// @return callHash keccak256 of the call's ABI encoding.
    function registerAttestation(NewtonMessage.Attestation calldata attestation) external returns (bytes32 callHash) {
        NewtonMessage.Intent calldata intent = attestation.intent;
        require(attestation.policyClient == address(this), InvalidPolicyClient(attestation.policyClient));
        require(intent.to == address(this), InvalidIntentTarget(intent.to));
        require(intent.value == 0, InvalidIntentValue(intent.value));
        require(intent.chainId == block.chainid, NewtonMessage.Unauthorized("Chain ID does not match"));
        bytes4 selector = intent.data.length >= 4 ? bytes4(intent.data[:4]) : bytes4(0);
        string memory sig = _signatureFor(selector);
        require(bytes(sig).length != 0, UnguardedSelector(selector));
        require(keccak256(intent.functionSignature) == keccak256(bytes(sig)), InvalidFunctionSignature());
        require(
            INewtonProverTaskManager(_getNewtonPolicyTaskManager()).isAttestationValid(address(this), attestation),
            AttestationNotValid(attestation.taskId)
        );

        callHash = keccak256(intent.data);
        Pending storage p = _pending[intent.from][callHash];
        require(attestation.expiration > p.expiration, NotLaterAttestation(attestation.taskId));
        p.taskId = attestation.taskId;
        p.policyId = attestation.policyId;
        p.expiration = attestation.expiration;
        p.intentSignature = attestation.intentSignature;
        emit AttestationRegistered(intent.from, selector, callHash, attestation.taskId);
    }

    /// @notice The registered attestation's task for `caller` making exactly `data`, or 0.
    function pendingTask(address caller, bytes calldata data) external view returns (bytes32) {
        return _pending[caller][keccak256(data)].taskId;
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

    /// @dev Keys on the ABI encoding of the arguments rather than msg.data, so a
    ///      wallet that appends bytes to calldata still matches.
    function _spend(bytes4 selector, bytes memory data) internal {
        bytes32 callHash = keccak256(data);
        Pending memory p = _pending[msg.sender][callHash];
        require(p.taskId != bytes32(0), NoAttestation(msg.sender, selector));
        delete _pending[msg.sender][callHash];

        NewtonMessage.Attestation memory attestation = NewtonMessage.Attestation({
            taskId: p.taskId,
            policyId: p.policyId,
            policyClient: address(this),
            expiration: p.expiration,
            intent: NewtonMessage.Intent({
                from: msg.sender,
                to: address(this),
                value: 0,
                data: data,
                chainId: block.chainid,
                functionSignature: bytes(_signatureFor(selector))
            }),
            intentSignature: p.intentSignature
        });
        // Reverts if expired, already spent, or the policy set changed; false if challenged.
        require(_validateAttestation(attestation), AttestationNotValid(p.taskId));
        emit AttestationSpent(msg.sender, selector, p.taskId);
    }

    function _signatureFor(bytes4 selector) internal pure returns (string memory) {
        if (selector == this.transfer.selector) return TRANSFER_SIG;
        if (selector == this.transferFrom.selector) return TRANSFER_FROM_SIG;
        if (selector == this.mint.selector) return MINT_SIG;
        if (selector == this.burn.selector) return BURN_SIG;
        return "";
    }
}
