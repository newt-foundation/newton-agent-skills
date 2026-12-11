// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.27;

import {Test} from "forge-std/Test.sol";
import {INewtonPolicy} from "newton-contracts/src/interfaces/INewtonPolicy.sol";
import {INewtonPolicyClient} from "newton-contracts/src/interfaces/INewtonPolicyClient.sol";
import {NewtonMessage} from "newton-contracts/src/core/NewtonMessage.sol";
import {NewtonGuardedERC20} from "../src/NewtonGuardedERC20.sol";

/// @notice Adversarial suite for NewtonGuardedERC20 (regular-path attestations).
/// @dev Copy to `test/NewtonGuardedERC20.t.sol` (contract → `src/`).
///      The mock TaskManager mirrors the regular path: `post` stands in for
///      operators' `respondToTask` (records the attestation hash and
///      expiration), `isAttestationValid` reads it, `validateAttestation`
///      spends it. Do not invent BLS signatures.

contract MockPolicyFactory {
    mapping(address => bool) public registered;

    function register(address policy) external {
        registered[policy] = true;
    }

    function isPolicy(address policy) external view returns (bool) {
        return registered[policy];
    }
}

contract MockTaskManager {
    error PolicyIdMismatch();
    error InvalidPolicyClient();
    error AttestationAlreadySpent();
    error AttestationHashMismatch();
    error AttestationExpired();

    uint32 internal constant SPENT = type(uint32).max;
    MockPolicyFactory public immutable factory;
    mapping(bytes32 => bytes32) public attestations;
    mapping(bytes32 => uint32) public expirations;
    mapping(bytes32 => bool) public challenged;

    constructor(MockPolicyFactory factory_) {
        factory = factory_;
    }

    function policyFactory() external view returns (address) {
        return address(factory);
    }

    function minCompatiblePolicyVersion() external pure returns (string memory) {
        return "";
    }

    /// @dev Stands in for operators' respondToTask on an allowed task.
    function post(NewtonMessage.Attestation calldata a) external {
        attestations[a.taskId] = keccak256(abi.encode(a));
        expirations[a.taskId] = a.expiration;
    }

    function challenge(bytes32 taskId) external {
        challenged[taskId] = true;
    }

    function isAttestationValid(address client, NewtonMessage.Attestation calldata a) external view returns (bool) {
        if (challenged[a.taskId]) return false;
        if (client != a.policyClient) revert InvalidPolicyClient();
        if (a.policyId != INewtonPolicyClient(a.policyClient).getPolicyId()) revert PolicyIdMismatch();
        if (expirations[a.taskId] == SPENT) return false;
        if (attestations[a.taskId] != keccak256(abi.encode(a))) return false;
        return block.number < a.expiration;
    }

    function validateAttestation(NewtonMessage.Attestation calldata a) external returns (bool) {
        if (challenged[a.taskId]) return false;
        if (msg.sender != a.policyClient) revert InvalidPolicyClient();
        if (a.policyId != INewtonPolicyClient(a.policyClient).getPolicyId()) revert PolicyIdMismatch();
        if (expirations[a.taskId] == SPENT) revert AttestationAlreadySpent();
        if (attestations[a.taskId] != keccak256(abi.encode(a))) revert AttestationHashMismatch();
        if (block.number >= a.expiration) revert AttestationExpired();
        attestations[a.taskId] = bytes32(0);
        expirations[a.taskId] = SPENT;
        return true;
    }
}

contract NewtonGuardedERC20Test is Test {
    bytes internal constant TRANSFER_SIG = "function transfer(address to, uint256 amount)";
    bytes internal constant TRANSFER_FROM_SIG = "function transferFrom(address from, address to, uint256 amount)";
    bytes internal constant MINT_SIG = "function mint(address to, uint256 amount)";
    bytes internal constant BURN_SIG = "function burn(uint256 amount)";
    uint32 internal constant EXPIRE_AFTER = 25;

    MockPolicyFactory internal factory;
    MockTaskManager internal taskManager;
    NewtonGuardedERC20 internal token;
    address internal policy = address(0xBEEF);
    address internal policy2 = address(0xBEEF2);

    address internal owner = address(0xA11CE);
    address internal minter = address(0x111);
    address internal alice = address(0xB0B);
    address internal bob = address(0xCAFE);
    address internal spender = address(0x5BE);
    address internal relayer = address(0x7E1A);
    uint256 internal nonce;

    function setUp() public {
        vm.roll(100);
        factory = new MockPolicyFactory();
        factory.register(policy);
        factory.register(policy2);
        taskManager = new MockTaskManager(factory);
        token = new NewtonGuardedERC20("Guarded USD", "gUSD", address(taskManager), owner, minter);
        _setPolicies(policy);

        _postAndRegister(minter, abi.encodeCall(token.mint, (alice, 1_000)), MINT_SIG);
        vm.prank(minter);
        token.mint(alice, 1_000);
    }

    // --- Happy paths -----------------------------------------------------------

    function test_transfer_afterRegister() public {
        _postAndRegister(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        vm.prank(alice);
        token.transfer(bob, 100);
        assertEq(token.balanceOf(bob), 100);
    }

    function test_transferFrom_intentFromIsSpender() public {
        vm.prank(alice);
        token.approve(spender, 100);
        _postAndRegister(spender, abi.encodeCall(token.transferFrom, (alice, bob, 100)), TRANSFER_FROM_SIG);
        vm.prank(spender);
        token.transferFrom(alice, bob, 100);
        assertEq(token.balanceOf(bob), 100);
    }

    function test_burn_afterRegister() public {
        _postAndRegister(alice, abi.encodeCall(token.burn, (400)), BURN_SIG);
        vm.prank(alice);
        token.burn(400);
        assertEq(token.totalSupply(), 600);
    }

    function test_anyoneCanRegister() public {
        NewtonMessage.Attestation memory a = _post(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        vm.prank(relayer);
        token.registerAttestation(a);
        vm.prank(alice);
        token.transfer(bob, 100);
        assertEq(token.balanceOf(bob), 100);
    }

    /// @dev The same call, twice, registered by a relayer each time. The
    ///      direct-path design burned the intent digest and allowed this once.
    function test_sameTransferTwice_viaRelayer() public {
        bytes memory call = abi.encodeCall(token.transfer, (bob, 100));
        for (uint256 i; i < 2; ++i) {
            NewtonMessage.Attestation memory a = _post(alice, call, TRANSFER_SIG);
            vm.prank(relayer);
            token.registerAttestation(a);
            vm.prank(alice);
            token.transfer(bob, 100);
        }
        assertEq(token.balanceOf(bob), 200);
    }

    function test_walletSuffixOnCalldata_stillMatches() public {
        _postAndRegister(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        vm.prank(alice);
        (bool ok,) = address(token).call(abi.encodePacked(abi.encodeCall(token.transfer, (bob, 100)), hex"deadbeef"));
        assertTrue(ok);
        assertEq(token.balanceOf(bob), 100);
    }

    // --- Binding -----------------------------------------------------------------

    function test_noAttestation_reverts() public {
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(NewtonGuardedERC20.NoAttestation.selector, alice, token.transfer.selector)
        );
        token.transfer(bob, 100);
    }

    function test_differentAmountOrRecipient_reverts() public {
        _postAndRegister(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        vm.startPrank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(NewtonGuardedERC20.NoAttestation.selector, alice, token.transfer.selector)
        );
        token.transfer(bob, 101);
        vm.expectRevert(
            abi.encodeWithSelector(NewtonGuardedERC20.NoAttestation.selector, alice, token.transfer.selector)
        );
        token.transfer(address(0xBAD), 100);
        vm.stopPrank();
    }

    function test_otherCaller_cannotUseApproval() public {
        _postAndRegister(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.NoAttestation.selector, bob, token.transfer.selector));
        token.transfer(bob, 100);
    }

    function test_approvalIsSingleUse() public {
        _postAndRegister(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        vm.startPrank(alice);
        token.transfer(bob, 100);
        vm.expectRevert(
            abi.encodeWithSelector(NewtonGuardedERC20.NoAttestation.selector, alice, token.transfer.selector)
        );
        token.transfer(bob, 100);
        vm.stopPrank();
    }

    function test_mintByNonMinter_reverts() public {
        _postAndRegister(alice, abi.encodeCall(token.mint, (alice, 1)), MINT_SIG);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.NotMinter.selector, alice));
        token.mint(alice, 1);
    }

    // --- Registration checks -------------------------------------------------------

    function test_register_notPosted_reverts() public {
        // A denied task is never posted as an attestation, so this also covers a deny.
        NewtonMessage.Attestation memory a = _attestation(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.AttestationNotValid.selector, a.taskId));
        token.registerAttestation(a);
    }

    function test_register_spent_reverts() public {
        NewtonMessage.Attestation memory a = _postAndRegister(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        vm.prank(alice);
        token.transfer(bob, 100);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.AttestationNotValid.selector, a.taskId));
        token.registerAttestation(a);
    }

    function test_register_tamperedIntent_reverts() public {
        NewtonMessage.Attestation memory a = _post(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        a.intent.data = abi.encodeCall(token.transfer, (bob, 999));
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.AttestationNotValid.selector, a.taskId));
        token.registerAttestation(a);
    }

    function test_register_olderDoesNotReplaceNewer() public {
        bytes memory call = abi.encodeCall(token.transfer, (bob, 100));
        NewtonMessage.Attestation memory older = _post(alice, call, TRANSFER_SIG);
        vm.roll(block.number + 5);
        NewtonMessage.Attestation memory newer = _post(alice, call, TRANSFER_SIG);
        token.registerAttestation(newer);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.NotLaterAttestation.selector, older.taskId));
        token.registerAttestation(older);
        assertEq(token.pendingTask(alice, call), newer.taskId);
    }

    function test_register_wrongTarget_reverts() public {
        NewtonMessage.Attestation memory a = _attestation(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        a.intent.to = address(0xDEAD);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.InvalidIntentTarget.selector, address(0xDEAD)));
        token.registerAttestation(a);
    }

    function test_register_wrongClient_reverts() public {
        NewtonMessage.Attestation memory a = _attestation(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        a.policyClient = address(0xDEAD);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.InvalidPolicyClient.selector, address(0xDEAD)));
        token.registerAttestation(a);
    }

    function test_register_unguardedSelector_reverts() public {
        NewtonMessage.Attestation memory a = _attestation(alice, abi.encodeCall(token.approve, (bob, 100)), TRANSFER_SIG);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.UnguardedSelector.selector, token.approve.selector));
        token.registerAttestation(a);
    }

    function test_register_wrongFunctionSignature_reverts() public {
        NewtonMessage.Attestation memory a =
            _attestation(alice, abi.encodeCall(token.transfer, (bob, 100)), "function transfer(address,uint256)");
        vm.expectRevert(NewtonGuardedERC20.InvalidFunctionSignature.selector);
        token.registerAttestation(a);
    }

    function test_register_nonzeroValue_reverts() public {
        NewtonMessage.Attestation memory a = _attestation(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        a.intent.value = 1;
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.InvalidIntentValue.selector, 1));
        token.registerAttestation(a);
    }

    // --- Liveness at spend time ------------------------------------------------------

    function test_expiredBeforeSpend_reverts() public {
        _postAndRegister(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        vm.roll(block.number + EXPIRE_AFTER);
        vm.prank(alice);
        vm.expectRevert(MockTaskManager.AttestationExpired.selector);
        token.transfer(bob, 100);
        assertEq(token.balanceOf(bob), 0);
    }

    function test_challengedBeforeSpend_reverts() public {
        NewtonMessage.Attestation memory a = _postAndRegister(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        taskManager.challenge(a.taskId);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.AttestationNotValid.selector, a.taskId));
        token.transfer(bob, 100);
    }

    function test_policySetChangedBeforeSpend_reverts() public {
        _postAndRegister(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG);
        _setPolicies(policy2);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NewtonMessage.Unauthorized.selector, "Policy ID does not match"));
        token.transfer(bob, 100);
    }

    function test_failedTransfer_keepsApproval() public {
        bytes memory call = abi.encodeCall(token.transfer, (bob, 5_000));
        _postAndRegister(alice, call, TRANSFER_SIG);
        vm.prank(alice);
        vm.expectRevert(); // insufficient balance: the whole call reverts, approval included
        token.transfer(bob, 5_000);
        assertTrue(token.pendingTask(alice, call) != bytes32(0));
    }

    // --- Helpers ---------------------------------------------------------------------

    function _setPolicies(address p) internal {
        INewtonPolicyClient.PolicySpec[] memory specs = new INewtonPolicyClient.PolicySpec[](1);
        specs[0] = INewtonPolicyClient.PolicySpec({
            policy: p,
            config: INewtonPolicy.PolicyConfig({policyParams: bytes("{}"), expireAfter: EXPIRE_AFTER})
        });
        vm.prank(owner);
        token.setPolicies(specs);
    }

    function _attestation(address from, bytes memory data, bytes memory sig)
        internal
        returns (NewtonMessage.Attestation memory)
    {
        return NewtonMessage.Attestation({
            taskId: keccak256(abi.encode("task", ++nonce)),
            policyId: token.getPolicyId(),
            policyClient: address(token),
            expiration: uint32(block.number) + EXPIRE_AFTER,
            intent: NewtonMessage.Intent({
                from: from, to: address(token), value: 0, data: data, chainId: block.chainid, functionSignature: sig
            }),
            intentSignature: hex"1111"
        });
    }

    function _post(address from, bytes memory data, bytes memory sig)
        internal
        returns (NewtonMessage.Attestation memory a)
    {
        a = _attestation(from, data, sig);
        taskManager.post(a);
    }

    function _postAndRegister(address from, bytes memory data, bytes memory sig)
        internal
        returns (NewtonMessage.Attestation memory a)
    {
        a = _post(from, data, sig);
        token.registerAttestation(a);
    }
}
