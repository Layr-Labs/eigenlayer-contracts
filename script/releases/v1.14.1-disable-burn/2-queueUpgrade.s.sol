// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.12;

import {MultisigBuilder} from "zeus-templates/templates/MultisigBuilder.sol";
import {Encode, MultisigCall} from "zeus-templates/utils/Encode.sol";
import {DeployImplementations} from "./1-deployImplementations.s.sol";
import {CoreUpgradeQueueBuilder} from "../CoreUpgradeQueueBuilder.sol";
import "../Env.sol";
import "../TestUtils.sol";

import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {IProtocolRegistry, IProtocolRegistryTypes} from "src/contracts/interfaces/IProtocolRegistry.sol";
import {IBackingEigen} from "src/contracts/interfaces/IBackingEigen.sol";
import {IAllocationManagerActions} from "src/contracts/interfaces/IAllocationManager.sol";
import {IStrategy} from "src/contracts/interfaces/IStrategy.sol";

/// Purpose: Queue the v1.14.1 core upgrade.
/// This script queues upgrades to:
/// - AllocationManager (per-strategy pausing of allocations and slashing)
/// - DelegationManager (disabled-pod queued withdrawal cleanup)
/// - EigenPodManager and EigenPod (permanent pod disable)
/// - EmissionsController (burn distributions)
/// In the same batch, right after the AllocationManager upgrade, the executor multisig pauses
/// allocations and slashing for the beacon chain ETH strategy, so `disablePod` never goes live
/// while beacon chain ETH can still be slashed.
/// It also grants EmissionsController permission to burn bEIGEN and ships v1.14.1.
contract QueueUpgrade is DeployImplementations, MultisigBuilder {
    using Env for *;
    using Encode for *;
    using CoreUpgradeQueueBuilder for *;

    /// @dev The beacon chain ETH strategy that this release pauses.
    IStrategy internal constant BEACON_CHAIN_ETH_STRATEGY = IStrategy(0xbeaC0eeEeeeeEEeEeEEEEeeEEeEeeeEeeEEBEaC0);

    /// @dev Pause flag with both `PauseAction.ALLOCATION` (bit 0) and `PauseAction.SLASHING` (bit 1) set.
    uint8 internal constant PAUSE_ALL_STRATEGY_ACTIONS = 3;

    function _runAsMultisig() internal virtual override prank(Env.opsMultisig()) {
        bytes memory calldata_to_executor = _getCalldataToExecutor();

        TimelockController timelock = Env.timelockController();
        timelock.schedule({
            target: Env.executorMultisig(),
            value: 0,
            data: calldata_to_executor,
            predecessor: 0,
            salt: 0,
            delay: timelock.getMinDelay()
        });
    }

    function _getCalldataToExecutor() internal returns (bytes memory) {
        MultisigCall[] storage executorCalls = Encode.newMultisigCalls();

        executorCalls.upgradeAllocationManager();
        // Must follow the AllocationManager upgrade: `pause(IStrategy,uint8)` only exists on the new implementation.
        executorCalls.append({
            to: address(Env.proxy.allocationManager()),
            data: abi.encodeCall(
                IAllocationManagerActions.pause, (BEACON_CHAIN_ETH_STRATEGY, PAUSE_ALL_STRATEGY_ACTIONS)
            )
        });
        executorCalls.upgradeDelegationManager();
        executorCalls.upgradeEigenPodManager();
        executorCalls.upgradeEigenPod();
        executorCalls.upgradeEmissionsController();
        executorCalls.append({
            to: address(Env.proxy.beigen()),
            data: abi.encodeCall(IBackingEigen.setAllowedFrom, (address(Env.proxy.emissionsController()), true))
        });

        executorCalls.append({
            to: address(Env.proxy.protocolRegistry()),
            data: abi.encodeCall(
                IProtocolRegistry.ship,
                (
                    new address[](0),
                    new IProtocolRegistryTypes.DeploymentConfig[](0),
                    new string[](0),
                    Env.deployVersion()
                )
            )
        });

        return Encode.gnosisSafe
            .execTransaction({
                from: address(Env.timelockController()),
                to: Env.multiSendCallOnly(),
                op: Encode.Operation.DelegateCall,
                data: Encode.multiSend(executorCalls)
            });
    }

    function testScript() public virtual override onlyIfUpgradeRequired("1.14.1") {
        runAsEOA();

        TimelockController timelock = Env.timelockController();
        bytes memory calldata_to_executor = _getCalldataToExecutor();
        bytes32 txHash = timelock.hashOperation({
            target: Env.executorMultisig(),
            value: 0,
            data: calldata_to_executor,
            predecessor: 0,
            salt: 0
        });

        assertFalse(timelock.isOperationPending(txHash), "Transaction should NOT be queued.");

        TestUtils.validateAllocationManagerViewImmutables(Env.impl.allocationManagerView());
        TestUtils.validateAllocationManagerImmutables(Env.impl.allocationManager());
        TestUtils.validateAllocationManagerInitialized(Env.impl.allocationManager());
        TestUtils.validateDelegationManagerImmutables(Env.impl.delegationManager());
        TestUtils.validateDelegationManagerInitialized(Env.impl.delegationManager());
        TestUtils.validateDelegationManagerVersion();
        TestUtils.validateEigenPodManagerImmutables(Env.impl.eigenPodManager());
        TestUtils.validateEigenPodManagerInitialized(Env.impl.eigenPodManager());
        TestUtils.validateEigenPodImmutables(Env.impl.eigenPod());
        TestUtils.validateEmissionsControllerImmutables(Env.impl.emissionsController());
        TestUtils.validateEmissionsControllerInitialized(Env.impl.emissionsController());

        execute();

        assertTrue(timelock.isOperationPending(txHash), "Transaction should be queued.");
    }
}
