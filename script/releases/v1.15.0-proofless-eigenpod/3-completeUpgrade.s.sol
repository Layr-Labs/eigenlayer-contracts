// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.12;

import {QueueUpgrade} from "./2-queueUpgrade.s.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {EigenPod} from "src/contracts/pods/EigenPod.sol";
import {EigenPodManager} from "src/contracts/pods/EigenPodManager.sol";
import {IEigenPodErrors} from "src/contracts/interfaces/IEigenPod.sol";
import {BeaconChainProofs} from "src/contracts/libraries/BeaconChainProofs.sol";
import "../Env.sol";
import "../TestUtils.sol";

/// Purpose: Execute the v1.15.0 upgrade queued in step 2 after the timelock delay, and validate it.
/// After execution every EigenPod uses proofless checkpoints and balance-based withdrawals, and
/// `verifyWithdrawalCredentials` and `verifyStaleBalance` are paused in the EigenPodManager.
contract ExecuteUpgrade is QueueUpgrade {
    using Env for *;

    struct PreUpgradeState {
        address eigenPodManagerImpl;
        address eigenPodManagerOwner;
        uint256 eigenPodManagerPaused;
        uint256 numPods;
        address proofTimestampSetter;
        uint64 pectraForkTimestamp;
    }

    function _runAsMultisig() internal virtual override prank(Env.protocolCouncilMultisig()) {
        bytes memory calldata_to_executor = _getCalldataToExecutor();

        TimelockController timelock = Env.timelockController();
        timelock.execute({
            target: Env.executorMultisig(),
            value: 0,
            payload: calldata_to_executor,
            predecessor: 0,
            salt: 0
        });
    }

    function testScript() public virtual override onlyIfUpgradeRequired("1.15.0") {
        PreUpgradeState memory state = _capturePreUpgradeState();

        super.runAsEOA();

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
        QueueUpgrade._runAsMultisig();
        _unsafeResetHasPranked();

        assertTrue(timelock.isOperationPending(txHash), "Transaction should be queued.");
        assertFalse(timelock.isOperationReady(txHash), "Transaction should NOT be ready for execution.");
        assertFalse(timelock.isOperationDone(txHash), "Transaction should NOT be complete.");

        vm.warp(block.timestamp + timelock.getMinDelay());
        assertTrue(timelock.isOperationReady(txHash), "Transaction should be executable.");

        execute();

        assertTrue(timelock.isOperationDone(txHash), "Transaction should be complete.");
        _validateEigenPodUpgrade();
        _validateEigenPodManager(state);
        _validateEigenPodBehavior();

        TestUtils.validateProxyAdmins();
        TestUtils.validateImplAddressesMatchProxy();

        // Run last since it calls pauseAll().
        TestUtils.validateProtocolRegistry();
    }

    function _capturePreUpgradeState() internal view returns (PreUpgradeState memory state) {
        EigenPodManager eigenPodManager = Env.proxy.eigenPodManager();
        state.eigenPodManagerImpl = TestUtils._getProxyImpl(address(eigenPodManager));
        state.eigenPodManagerOwner = eigenPodManager.owner();
        state.eigenPodManagerPaused = eigenPodManager.paused();
        state.numPods = eigenPodManager.numPods();
        state.proofTimestampSetter = eigenPodManager.proofTimestampSetter();
        state.pectraForkTimestamp = eigenPodManager.pectraForkTimestamp();
    }

    function _validateEigenPodUpgrade() internal view {
        assertEq(
            Env.beacon.eigenPod().implementation(),
            address(Env.impl.eigenPod()),
            "EigenPod beacon implementation incorrect"
        );
        TestUtils.validateEigenPodImmutables(EigenPod(payable(address(Env.impl.eigenPod()))));
    }

    /// @dev Exercises a new pod through the beacon to check that the upgraded implementation is the one pods run.
    /// Skipped where pod creation or checkpoints are already paused, since the pod cannot be exercised there.
    function _validateEigenPodBehavior() internal {
        EigenPodManager eigenPodManager = Env.proxy.eigenPodManager();
        if (eigenPodManager.paused(PAUSED_NEW_EIGENPODS) || eigenPodManager.paused(PAUSED_START_CHECKPOINT)) return;

        address podOwner = address(uint160(uint256(keccak256("v1.15.0 pod owner"))));
        vm.prank(podOwner);
        EigenPod pod = EigenPod(payable(eigenPodManager.createPod()));

        // A checkpoint finalizes when it starts, records the pod balance and leaves `lastCheckpointTimestamp` alone.
        vm.deal(address(pod), 2 ether);
        vm.prank(podOwner);
        pod.startCheckpoint(false);
        assertEq(pod.currentCheckpointTimestamp(), 0, "checkpoint should not stay open");
        assertEq(pod.lastCheckpointTimestamp(), 0, "lastCheckpointTimestamp should not change");
        assertEq(pod.withdrawableRestakedExecutionLayerGwei(), 2e9, "checkpoint should record the pod balance");
        assertEq(eigenPodManager.podOwnerDepositShares(podOwner), 0, "checkpoint should credit no shares");

        // Withdrawals are limited by the pod balance, not by the checkpointed ETH.
        vm.deal(address(pod), 5 ether);
        vm.prank(address(eigenPodManager));
        pod.withdrawRestakedBeaconChainETH(podOwner, 4 ether);
        assertEq(podOwner.balance, 4 ether, "withdrawal should be paid from the pod balance");
        assertEq(pod.withdrawableRestakedExecutionLayerGwei(), 0, "checkpointed ETH should floor at zero");

        // Credential proofs are paused.
        BeaconChainProofs.StateRootProof memory stateRootProof;
        vm.prank(podOwner);
        vm.expectRevert(IEigenPodErrors.CurrentlyPaused.selector);
        pod.verifyWithdrawalCredentials(0, stateRootProof, new uint40[](0), new bytes[](0), new bytes32[][](0));
    }

    function _validateEigenPodManager(
        PreUpgradeState memory state
    ) internal view {
        EigenPodManager eigenPodManager = Env.proxy.eigenPodManager();

        // The EigenPodManager itself is not upgraded.
        assertEq(
            TestUtils._getProxyImpl(address(eigenPodManager)),
            state.eigenPodManagerImpl,
            "EigenPodManager implementation changed"
        );
        assertEq(eigenPodManager.owner(), state.eigenPodManagerOwner, "EigenPodManager owner changed");
        assertEq(eigenPodManager.numPods(), state.numPods, "EigenPodManager pod count changed");
        assertEq(
            eigenPodManager.proofTimestampSetter(),
            state.proofTimestampSetter,
            "EigenPodManager proof timestamp setter changed"
        );
        assertEq(
            eigenPodManager.pectraForkTimestamp(),
            state.pectraForkTimestamp,
            "EigenPodManager Pectra fork timestamp changed"
        );

        // The batch only adds the two proof flags to the paused status.
        assertEq(
            eigenPodManager.paused(),
            state.eigenPodManagerPaused | EIGEN_POD_MANAGER_PAUSE_FLAGS,
            "EigenPodManager paused status incorrect"
        );
        assertTrue(
            eigenPodManager.paused(PAUSED_EIGENPODS_VERIFY_CREDENTIALS), "verifyWithdrawalCredentials should be paused"
        );
        assertTrue(eigenPodManager.paused(PAUSED_VERIFY_STALE_BALANCE), "verifyStaleBalance should be paused");
    }
}
