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
import {IPausable} from "src/contracts/interfaces/IPausable.sol";

/// Purpose: Queue the v1.15.0 upgrade.
/// This script queues:
/// - the EigenPod beacon upgrade (proofless checkpoints and balance-based withdrawals)
/// - a pause of `verifyWithdrawalCredentials` and `verifyStaleBalance` in the EigenPodManager, so that no pod
///   can be credited new beacon chain ETH shares once checkpoints stop applying beacon chain proofs
/// - the v1.15.0 protocol version shipment
contract QueueUpgrade is DeployImplementations, MultisigBuilder {
    using Env for *;
    using Encode for *;
    using CoreUpgradeQueueBuilder for *;

    /// @dev `EigenPodPausingConstants.PAUSED_NEW_EIGENPODS`.
    uint8 internal constant PAUSED_NEW_EIGENPODS = 0;
    /// @dev `EigenPodPausingConstants.PAUSED_START_CHECKPOINT`.
    uint8 internal constant PAUSED_START_CHECKPOINT = 6;
    /// @dev `EigenPodPausingConstants.PAUSED_EIGENPODS_VERIFY_CREDENTIALS`.
    uint8 internal constant PAUSED_EIGENPODS_VERIFY_CREDENTIALS = 2;
    /// @dev `EigenPodPausingConstants.PAUSED_VERIFY_STALE_BALANCE`.
    uint8 internal constant PAUSED_VERIFY_STALE_BALANCE = 8;

    /// @dev The EigenPodManager pause flags set by this upgrade.
    uint256 internal constant EIGEN_POD_MANAGER_PAUSE_FLAGS =
        (1 << PAUSED_EIGENPODS_VERIFY_CREDENTIALS) | (1 << PAUSED_VERIFY_STALE_BALANCE);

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

        // Pause first, so share-crediting proofs are already closed when the new EigenPod goes live.
        executorCalls.append({
            to: address(Env.proxy.eigenPodManager()),
            data: abi.encodeCall(IPausable.pause, (_eigenPodManagerPausedStatus()))
        });
        executorCalls.upgradeEigenPod();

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

    /// @dev `Pausable.pause` replaces the whole bitmap and reverts if it would clear a flag that is already set, so
    /// the new status keeps every flag that is set today. The status is read when the batch is built: if a pauser
    /// changes an EigenPodManager flag between queueing and execution, the calldata built at execution no longer
    /// matches the queued operation and the upgrade has to be queued again.
    function _eigenPodManagerPausedStatus() internal view returns (uint256) {
        return Env.proxy.eigenPodManager().paused() | EIGEN_POD_MANAGER_PAUSE_FLAGS;
    }

    function testScript() public virtual override onlyIfUpgradeRequired("1.15.0") {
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

        TestUtils.validateEigenPodImmutables(Env.impl.eigenPod());

        execute();

        assertTrue(timelock.isOperationPending(txHash), "Transaction should be queued.");
    }
}
