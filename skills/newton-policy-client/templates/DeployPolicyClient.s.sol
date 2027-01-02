// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.27;

import {Script, console} from "forge-std/Script.sol";
import {DirectERC20TransferPolicyClient} from "../src/DirectERC20TransferPolicyClient.sol";

/// @notice Deploy the golden ERC-20 wrapper. Does not call `setPolicies`.
/// @dev Copy to `script/DeployPolicyClient.s.sol`. Constructor owner MUST be the
///      local Foundry key (`cast wallet address --account deployer
///      --password-file "$KEY_PASSWORD_FILE"`),
///      not the `newton-cli login` wallet. Bind the policy set and transfer
///      owner afterward with `cast` as in references/deployment-and-wiring.md.
///
/// Required env (addresses, never private keys in this file):
///   TOKEN, TASK_MANAGER, POLICY_CLIENT_OWNER
///
///   forge script script/DeployPolicyClient.s.sol:DeployPolicyClient \
///     --rpc-url "$RPC_URL" --account deployer \
///     --password-file "$KEY_PASSWORD_FILE" --broadcast
///
///      Gas: forge's simulation can underestimate contract creation badly on
///      Sepolia, and the broadcast then runs out of gas while forge still prints
///      the address. Take `cast estimate --create` and use `forge create
///      --gas-limit`, then check `cast receipt <tx> status` and `cast code`
///      (references/deployment-and-wiring.md).
contract DeployPolicyClient is Script {
    function run() external {
        address token = vm.envAddress("TOKEN");
        address taskManager = vm.envAddress("TASK_MANAGER");
        address owner = vm.envAddress("POLICY_CLIENT_OWNER");

        vm.startBroadcast();
        DirectERC20TransferPolicyClient client = new DirectERC20TransferPolicyClient(token, taskManager, owner);
        vm.stopBroadcast();

        console.log("policyClient", address(client));
    }
}
