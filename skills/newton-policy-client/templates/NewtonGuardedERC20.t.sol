// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.27;

import {Test} from "forge-std/Test.sol";
import {INewtonPolicy} from "newton-contracts/src/interfaces/INewtonPolicy.sol";
import {INewtonPolicyClient} from "newton-contracts/src/interfaces/INewtonPolicyClient.sol";
import {INewtonProverTaskManager} from "newton-contracts/src/interfaces/INewtonProverTaskManager.sol";
import {NewtonMessage} from "newton-contracts/src/core/NewtonMessage.sol";
import {NewtonGuardedERC20} from "../src/NewtonGuardedERC20.sol";

/// @notice Adversarial suite for the canonical guarded ERC-20.
/// @dev Copy to `test/NewtonGuardedERC20.t.sol` (contract → `src/`).
///      The mock TaskManager mirrors the direct path's recorded state
///      (verified, approved, expiration, (client, intent, policyId) binding).
///      Do not invent BLS signatures.

contract MockPolicyFactory {
    mapping(address => bool) public registered;

    function register(address policy) external {
        registered[policy] = true;
    }

    function isPolicy(address policy) external view returns (bool) {
        return registered[policy];
    }
}

/// @dev Records what `validateAttestationDirect` records on chain and answers
///      `isAttestationDirectLive` from it, including policy-set rotation.
contract MockTaskManager {
    error AttestationAlreadySpent();

    uint32 public constant EXPIRE_AFTER = 25;
    MockPolicyFactory public immutable factory;
    mapping(bytes32 => bool) public verified;
    mapping(bytes32 => bool) public approved;
    mapping(bytes32 => uint256) public expiration;
    mapping(bytes32 => bytes32) public binding;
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

    function validateAttestationDirect(
        INewtonProverTaskManager.Task calldata task,
        INewtonProverTaskManager.TaskResponse calldata taskResponse,
        bytes calldata
    ) external returns (bool) {
        bytes32 id = taskResponse.taskId;
        if (verified[id]) revert AttestationAlreadySpent();
        verified[id] = true;
        approved[id] = taskResponse.allowed;
        expiration[id] = block.number + EXPIRE_AFTER;
        binding[id] = keccak256(abi.encode(task.policyClient, task.intent, taskResponse.policyId));
        return taskResponse.allowed;
    }

    function isAttestationDirectLive(address client, bytes32 taskId, NewtonMessage.Intent calldata intent)
        external
        view
        returns (bool)
    {
        if (challenged[taskId] || !verified[taskId] || !approved[taskId]) return false;
        if (block.number >= expiration[taskId]) return false;
        bytes32 livePolicyId = INewtonPolicyClient(client).getPolicyId();
        return binding[taskId] == keccak256(abi.encode(client, intent, livePolicyId));
    }

    function challenge(bytes32 taskId) external {
        challenged[taskId] = true;
    }
}

contract NewtonGuardedERC20Test is Test {
    bytes internal constant TRANSFER_SIG = "function transfer(address to, uint256 amount)";
    bytes internal constant TRANSFER_FROM_SIG = "function transferFrom(address from, address to, uint256 amount)";
    bytes internal constant MINT_SIG = "function mint(address to, uint256 amount)";
    bytes internal constant BURN_SIG = "function burn(uint256 amount)";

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
    uint256 internal nonce;

    function setUp() public {
        vm.roll(100);
        factory = new MockPolicyFactory();
        factory.register(policy);
        factory.register(policy2);
        taskManager = new MockTaskManager(factory);
        token = new NewtonGuardedERC20("Guarded USD", "gUSD", address(taskManager), owner, minter);
        _setPolicies(policy);

        _register(minter, abi.encodeCall(token.mint, (alice, 1_000)), MINT_SIG, true);
        vm.prank(minter);
        token.mint(alice, 1_000);
    }

    // --- Happy paths -----------------------------------------------------------

    function test_transfer_afterRegister() public {
        _register(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        vm.prank(alice);
        token.transfer(bob, 100);
        assertEq(token.balanceOf(bob), 100);
    }

    function test_transferFrom_intentFromIsSpender() public {
        vm.prank(alice);
        token.approve(spender, 100);
        _register(spender, abi.encodeCall(token.transferFrom, (alice, bob, 100)), TRANSFER_FROM_SIG, true);
        vm.prank(spender);
        token.transferFrom(alice, bob, 100);
        assertEq(token.balanceOf(bob), 100);
    }

    function test_burn_afterRegister() public {
        _register(alice, abi.encodeCall(token.burn, (400)), BURN_SIG, true);
        vm.prank(alice);
        token.burn(400);
        assertEq(token.balanceOf(alice), 600);
        assertEq(token.totalSupply(), 600);
    }

    function test_walletSuffixOnCalldata_stillMatches() public {
        _register(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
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

    function test_differentAmount_reverts() public {
        _register(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(NewtonGuardedERC20.NoAttestation.selector, alice, token.transfer.selector)
        );
        token.transfer(bob, 101);
    }

    function test_differentRecipient_reverts() public {
        _register(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(NewtonGuardedERC20.NoAttestation.selector, alice, token.transfer.selector)
        );
        token.transfer(address(0xBAD), 100);
    }

    function test_otherCaller_cannotUseApproval() public {
        _register(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.NoAttestation.selector, bob, token.transfer.selector));
        token.transfer(bob, 100);
    }

    function test_approvalIsSingleUse() public {
        _register(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        vm.startPrank(alice);
        token.transfer(bob, 100);
        vm.expectRevert(
            abi.encodeWithSelector(NewtonGuardedERC20.NoAttestation.selector, alice, token.transfer.selector)
        );
        token.transfer(bob, 100);
        vm.stopPrank();
    }

    function test_mintByNonMinter_reverts() public {
        _register(alice, abi.encodeCall(token.mint, (alice, 1)), MINT_SIG, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.NotMinter.selector, alice));
        token.mint(alice, 1);
    }

    // --- Registration checks -------------------------------------------------------

    function test_register_denied_reverts() public {
        (INewtonProverTaskManager.Task memory t, INewtonProverTaskManager.TaskResponse memory r) =
            _attestation(alice, address(token), abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, false);
        vm.prank(alice);
        vm.expectRevert(NewtonGuardedERC20.PolicyDenied.selector);
        token.registerAttestation(t, r, hex"");
    }

    function test_register_replay_reverts() public {
        (INewtonProverTaskManager.Task memory t, INewtonProverTaskManager.TaskResponse memory r) =
            _attestation(alice, address(token), abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        vm.startPrank(alice);
        token.registerAttestation(t, r, hex"");
        token.transfer(bob, 100);
        vm.expectRevert(MockTaskManager.AttestationAlreadySpent.selector);
        token.registerAttestation(t, r, hex"");
        vm.stopPrank();
    }

    function test_register_wrongTarget_reverts() public {
        (INewtonProverTaskManager.Task memory t, INewtonProverTaskManager.TaskResponse memory r) =
            _attestation(alice, address(0xDEAD), abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.InvalidIntentTarget.selector, address(0xDEAD)));
        token.registerAttestation(t, r, hex"");
    }

    function test_register_unguardedSelector_reverts() public {
        bytes memory data = abi.encodeCall(token.approve, (bob, 100));
        (INewtonProverTaskManager.Task memory t, INewtonProverTaskManager.TaskResponse memory r) =
            _attestation(alice, address(token), data, TRANSFER_SIG, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.UnguardedSelector.selector, token.approve.selector));
        token.registerAttestation(t, r, hex"");
    }

    function test_register_wrongFunctionSignature_reverts() public {
        (INewtonProverTaskManager.Task memory t, INewtonProverTaskManager.TaskResponse memory r) = _attestation(
            alice, address(token), abi.encodeCall(token.transfer, (bob, 100)), "function transfer(address,uint256)", true
        );
        vm.prank(alice);
        vm.expectRevert(NewtonGuardedERC20.InvalidFunctionSignature.selector);
        token.registerAttestation(t, r, hex"");
    }

    function test_register_nonzeroValue_reverts() public {
        (INewtonProverTaskManager.Task memory t, INewtonProverTaskManager.TaskResponse memory r) =
            _attestation(alice, address(token), abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        t.intent.value = 1;
        r.intent.value = 1;
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.InvalidIntentValue.selector, 1));
        token.registerAttestation(t, r, hex"");
    }

    function test_register_byStranger_reverts() public {
        (INewtonProverTaskManager.Task memory t, INewtonProverTaskManager.TaskResponse memory r) =
            _attestation(alice, address(token), abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        vm.prank(address(0xBAD));
        vm.expectRevert(abi.encodeWithSelector(NewtonMessage.Unauthorized.selector, "Not authorized intent sender"));
        token.registerAttestation(t, r, hex"");
    }

    // --- Liveness at spend time ------------------------------------------------------

    function test_expiredBeforeSpend_reverts() public {
        bytes32 taskId = _register(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        vm.roll(block.number + taskManager.EXPIRE_AFTER());
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.AttestationNotLive.selector, taskId));
        token.transfer(bob, 100);
        assertEq(token.balanceOf(bob), 0);
    }

    function test_challengedBeforeSpend_reverts() public {
        bytes32 taskId = _register(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        taskManager.challenge(taskId);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.AttestationNotLive.selector, taskId));
        token.transfer(bob, 100);
    }

    function test_policySetChangedBeforeSpend_reverts() public {
        bytes32 taskId = _register(alice, abi.encodeCall(token.transfer, (bob, 100)), TRANSFER_SIG, true);
        _setPolicies(policy2);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(NewtonGuardedERC20.AttestationNotLive.selector, taskId));
        token.transfer(bob, 100);
    }

    function test_failedTransfer_keepsApproval() public {
        _register(alice, abi.encodeCall(token.transfer, (bob, 5_000)), TRANSFER_SIG, true);
        bytes32 callHash = keccak256(abi.encodeCall(token.transfer, (bob, 5_000)));
        vm.prank(alice);
        vm.expectRevert(); // insufficient balance: the whole call reverts, approval included
        token.transfer(bob, 5_000);
        assertTrue(token.pendingTask(alice, callHash) != bytes32(0));
    }

    // --- Helpers ---------------------------------------------------------------------

    function _setPolicies(address p) internal {
        INewtonPolicyClient.PolicySpec[] memory specs = new INewtonPolicyClient.PolicySpec[](1);
        specs[0] = INewtonPolicyClient.PolicySpec({
            policy: p,
            config: INewtonPolicy.PolicyConfig({policyParams: bytes("{}"), expireAfter: 25})
        });
        vm.prank(owner);
        token.setPolicies(specs);
    }

    function _register(address from, bytes memory data, bytes memory sig, bool allowed) internal returns (bytes32) {
        (INewtonProverTaskManager.Task memory t, INewtonProverTaskManager.TaskResponse memory r) =
            _attestation(from, address(token), data, sig, allowed);
        vm.prank(from);
        token.registerAttestation(t, r, hex"");
        return t.taskId;
    }

    function _attestation(address from, address to, bytes memory data, bytes memory sig, bool allowed)
        internal
        returns (INewtonProverTaskManager.Task memory task, INewtonProverTaskManager.TaskResponse memory taskResponse)
    {
        NewtonMessage.Intent memory intent = NewtonMessage.Intent({
            from: from, to: to, value: 0, data: data, chainId: block.chainid, functionSignature: sig
        });
        bytes32 policyId = token.getPolicyId();
        INewtonPolicyClient.PolicySpec[] memory specs = token.getPolicies();
        NewtonMessage.PolicyData[] memory oracleData;
        NewtonMessage.PolicyTaskData[] memory policyTaskData = new NewtonMessage.PolicyTaskData[](1);
        policyTaskData[0] = NewtonMessage.PolicyTaskData({
            policyId: policyId, policyAddress: specs[0].policy, policy: hex"", policyData: oracleData
        });
        task = INewtonProverTaskManager.Task({
            taskId: keccak256(abi.encode("task", ++nonce)),
            policyClient: address(token),
            policyId: policyId,
            policyRevision: token.policyRevision(),
            taskCreatedBlock: uint32(block.number - 1),
            quorumThresholdPercentage: 100,
            intent: intent,
            intentSignature: hex"",
            policies: specs,
            wasmArgs: new bytes[](1),
            quorumNumbers: hex"00",
            initializationTimestamp: 1
        });
        taskResponse = INewtonProverTaskManager.TaskResponse({
            taskId: task.taskId,
            policyClient: address(token),
            policyId: policyId,
            intent: intent,
            intentSignature: hex"",
            allowed: allowed,
            policyTaskData: policyTaskData,
            initializationTimestamp: 1
        });
    }
}
