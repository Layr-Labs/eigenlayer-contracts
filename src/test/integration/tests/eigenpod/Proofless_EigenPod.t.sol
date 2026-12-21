// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.27;

import "src/test/integration/IntegrationChecks.t.sol";

/// @notice Post-Glamsterdam flows: checkpoints finalize without proofs and queued beacon chain ETH withdrawals are
/// paid from the pod balance, so the DelegationManager withdrawal flow keeps working without beacon chain proofs.
contract Integration_ProoflessEigenPod is IntegrationCheckUtils {
    using ArrayLib for *;

    User staker;
    IEigenPod pod;
    uint[] depositShares;

    function _init() internal virtual override {
        _configUserTypes(DEFAULT);
        _configAssetTypes(HOLDS_ETH);
    }

    function _depositNative(uint24 _random) internal {
        IStrategy[] memory strategies;
        uint[] memory tokenBalances;
        (staker, strategies, tokenBalances) = _newRandomStaker();
        depositShares = _calculateExpectedShares(strategies, tokenBalances);
        staker.depositIntoEigenlayer(strategies, tokenBalances);
        check_Deposit_State(staker, strategies, depositShares);
        pod = staker.pod();
        _random;
    }

    function _queueAllNative() internal returns (Withdrawal memory) {
        Withdrawal[] memory withdrawals = staker.queueWithdrawals(beaconChainETHStrategy.toArray(), depositShares);
        _rollBlocksForCompleteWithdrawals(withdrawals);
        return withdrawals[0];
    }

    function _exitAll(bool withRewards) internal {
        staker.exitValidators(staker.getActiveValidators());
        if (withRewards) beaconChain.advanceEpoch();
        else beaconChain.advanceEpoch_NoRewards();
    }

    /// @dev Completes directly through the DelegationManager, skipping the User helper's checkpoint proofs.
    function _completeAsTokens(Withdrawal memory withdrawal) internal {
        cheats.prank(address(staker));
        delegationManager.completeQueuedWithdrawal(withdrawal, new IERC20[](1), true);
    }

    function _completeAsShares(Withdrawal memory withdrawal) internal {
        cheats.prank(address(staker));
        delegationManager.completeQueuedWithdrawal(withdrawal, new IERC20[](1), false);
    }

    function _startCheckpoint() internal {
        cheats.prank(address(staker));
        pod.startCheckpoint(false);
    }

    /// startCheckpoint finalizes at once, credits no shares, and records the pod balance as checkpointed EL ETH;
    /// there is never a checkpoint to prove.
    function testFuzz_startCheckpoint_finalizesWithoutProofs(uint24 _random) public rand(_random) {
        _depositNative(_random);
        _exitAll(true);
        int sharesBefore = eigenPodManager.podOwnerDepositShares(address(staker));
        uint64 lastProvenCheckpoint = pod.lastCheckpointTimestamp();
        _startCheckpoint();

        assertEq(pod.currentCheckpointTimestamp(), 0, "checkpoint should not stay open");
        assertEq(pod.lastCheckpointTimestamp(), lastProvenCheckpoint, "lastCheckpointTimestamp should not move");
        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), sharesBefore, "no shares credited");
        assertEq(pod.withdrawableRestakedExecutionLayerGwei(), uint64(address(pod).balance / 1 gwei), "pod balance checkpointed");
        assertEq(eigenPodManager.beaconChainSlashingFactor(address(staker)), WAD, "BCSF unchanged");

        BeaconChainProofs.BalanceProof[] memory proofs;
        BeaconChainProofs.BalanceContainerProof memory containerProof;
        cheats.expectRevert(IEigenPodErrors.NoActiveCheckpoint.selector);
        pod.verifyCheckpointProofs(containerProof, proofs);

        // A second checkpoint in the same block is allowed and changes nothing.
        _startCheckpoint();
        assertEq(pod.lastCheckpointTimestamp(), lastProvenCheckpoint, "lastCheckpointTimestamp should not move");
        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), sharesBefore, "no shares credited");
    }

    /// A checkpoint left open from before the upgrade is abandoned by the next startCheckpoint.
    function testFuzz_startCheckpoint_abandonsOpenCheckpoint(uint24 _random) public rand(_random) {
        _depositNative(_random);
        // Simulate a checkpoint opened under the proof-based implementation. `currentCheckpointTimestamp` is packed
        // after `lastCheckpointTimestamp` in the slot that holds both.
        uint64 openTimestamp = uint64(block.timestamp);
        _setCurrentCheckpointTimestamp(openTimestamp);
        assertEq(pod.currentCheckpointTimestamp(), openTimestamp, "checkpoint should be open");

        cheats.warp(block.timestamp + 12);
        cheats.expectEmit(true, true, true, true, address(pod));
        emit IEigenPodEvents.CheckpointAbandoned(openTimestamp);
        _startCheckpoint();
        assertEq(pod.currentCheckpointTimestamp(), 0, "open checkpoint should be abandoned");
    }

    /// verifyCheckpointProofs abandons a checkpoint left open from before the upgrade instead of applying it, so ETH
    /// withdrawn while it was open is not counted as a beacon chain loss.
    function testFuzz_verifyCheckpointProofs_abandonsOpenCheckpoint(uint24 _random) public rand(_random) {
        _depositNative(_random);
        Withdrawal memory withdrawal = _queueAllNative();
        uint64 openTimestamp = uint64(block.timestamp);
        _setCurrentCheckpointTimestamp(openTimestamp);

        // Withdraw ETH that the open checkpoint has not accounted for.
        _exitAll(false);
        _completeAsTokens(withdrawal);
        int sharesBefore = eigenPodManager.podOwnerDepositShares(address(staker));

        BeaconChainProofs.BalanceProof[] memory proofs;
        BeaconChainProofs.BalanceContainerProof memory containerProof;
        cheats.expectEmit(true, true, true, true, address(pod));
        emit IEigenPodEvents.CheckpointAbandoned(openTimestamp);
        pod.verifyCheckpointProofs(containerProof, proofs);

        assertEq(pod.currentCheckpointTimestamp(), 0, "open checkpoint should be abandoned");
        assertEq(pod.currentCheckpoint().proofsRemaining, 0, "checkpoint state should be cleared");
        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), sharesBefore, "no shares applied");
        assertEq(eigenPodManager.beaconChainSlashingFactor(address(staker)), WAD, "no beacon chain loss recorded");

        cheats.expectRevert(IEigenPodErrors.NoActiveCheckpoint.selector);
        pod.verifyCheckpointProofs(containerProof, proofs);
    }

    function testFuzz_verifyCheckpointProofs_disabledPod_reverts(uint24 _random) public rand(_random) {
        _depositNative(_random);
        _queueAllNative();
        _setCurrentCheckpointTimestamp(uint64(block.timestamp));
        staker.disablePod();

        BeaconChainProofs.BalanceProof[] memory proofs;
        BeaconChainProofs.BalanceContainerProof memory containerProof;
        cheats.expectRevert(IEigenPodErrors.RestakingDisabled.selector);
        pod.verifyCheckpointProofs(containerProof, proofs);
    }

    /// The standard flow: queue, exit, checkpoint, complete as tokens, with no beacon chain proofs.
    function testFuzz_queue_exit_checkpoint_completeAsTokens(uint24 _random) public rand(_random) {
        _depositNative(_random);
        Withdrawal memory withdrawal = _queueAllNative();
        _exitAll(false);
        _startCheckpoint();

        uint podBalanceBefore = address(pod).balance;
        uint stakerBalanceBefore = address(staker).balance;
        _completeAsTokens(withdrawal);

        assertEq(address(staker).balance - stakerBalanceBefore, depositShares[0], "staker should receive queued ETH");
        assertEq(podBalanceBefore - address(pod).balance, depositShares[0], "pod should pay queued ETH");
        assertFalse(delegationManager.pendingWithdrawals(delegationManager.calculateWithdrawalRoot(withdrawal)), "withdrawal completed");
    }

    /// withdrawableRestakedExecutionLayerGwei tracks checkpointed ETH: zero until a checkpoint, the pod balance after
    /// one, and reduced by withdrawals. A withdrawal completed before any checkpoint floors it at zero.
    function testFuzz_withdrawableRestakedELGwei_tracksCheckpointedETH(uint24 _random) public rand(_random) {
        _depositNative(_random);
        Withdrawal memory withdrawal = _queueAllNative();
        _exitAll(false);
        cheats.deal(address(pod), address(pod).balance + 1 ether); // rewards beyond the owner's shares
        uint64 balanceGwei = uint64(address(pod).balance / 1 gwei);
        assertGt(balanceGwei, depositShares[0] / 1 gwei, "rewards should exceed shares");
        assertEq(pod.withdrawableRestakedExecutionLayerGwei(), 0, "nothing checkpointed before the checkpoint");

        _startCheckpoint();
        assertEq(pod.withdrawableRestakedExecutionLayerGwei(), balanceGwei, "checkpoint records the pod balance");
        assertEq(address(pod).balance / 1 gwei - pod.withdrawableRestakedExecutionLayerGwei(), 0, "nothing left uncheckpointed");

        _completeAsTokens(withdrawal);
        assertEq(
            pod.withdrawableRestakedExecutionLayerGwei(),
            balanceGwei - uint64(depositShares[0] / 1 gwei),
            "withdrawal reduces checkpointed ETH"
        );
        assertEq(pod.withdrawableRestakedExecutionLayerGwei(), uint64(address(pod).balance / 1 gwei), "matches the pod balance");
    }

    function testFuzz_withdrawableRestakedELGwei_floorsWithoutCheckpoint(uint24 _random) public rand(_random) {
        _depositNative(_random);
        Withdrawal memory withdrawal = _queueAllNative();
        _exitAll(false);
        _completeAsTokens(withdrawal);
        assertEq(pod.withdrawableRestakedExecutionLayerGwei(), 0, "floored at zero");

        cheats.deal(address(pod), address(pod).balance + 1 ether);
        _startCheckpoint();
        assertEq(
            pod.withdrawableRestakedExecutionLayerGwei(), uint64(address(pod).balance / 1 gwei), "later checkpoint records the balance"
        );
    }

    /// revertIfNoBalance reverts once the pod balance is fully checkpointed.
    function testFuzz_startCheckpoint_revertIfNoBalance(uint24 _random) public rand(_random) {
        _depositNative(_random);
        _exitAll(false);
        cheats.prank(address(staker));
        pod.startCheckpoint(true);

        cheats.warp(block.timestamp + 12);
        cheats.prank(address(staker));
        cheats.expectRevert(IEigenPodErrors.NoBalanceToCheckpoint.selector);
        pod.startCheckpoint(true);
    }

    /// Completing before the exited ETH reaches the pod reverts, then succeeds once it arrives.
    function testFuzz_completeBeforeExit_reverts_thenSucceeds(uint24 _random) public rand(_random) {
        _depositNative(_random);
        Withdrawal memory withdrawal = _queueAllNative();

        cheats.prank(address(staker));
        cheats.expectRevert(IEigenPodErrors.InsufficientWithdrawableBalance.selector);
        delegationManager.completeQueuedWithdrawal(withdrawal, new IERC20[](1), true);

        _exitAll(false);
        uint stakerBalanceBefore = address(staker).balance;
        _completeAsTokens(withdrawal);
        assertEq(address(staker).balance - stakerBalanceBefore, depositShares[0], "staker should receive queued ETH");
    }

    /// Beacon chain rewards beyond the owner's shares stay in the pod and are swept after disabling.
    function testFuzz_complete_thenDisable_sweepsRewards(uint24 _random) public rand(_random) {
        _depositNative(_random);
        Withdrawal memory withdrawal = _queueAllNative();
        _exitAll(true);
        _completeAsTokens(withdrawal);
        uint leftover = address(pod).balance;

        staker.disablePod();
        uint stakerBalanceBefore = address(staker).balance;
        staker.withdrawDisabledPodETH(address(staker));
        assertEq(address(staker).balance - stakerBalanceBefore, leftover, "leftover ETH should be swept");
        assertEq(address(pod).balance, 0, "pod should be empty");
    }

    /// Completing as shares still works without proofs, and the shares can be requeued and withdrawn as tokens.
    function testFuzz_completeAsShares_requeue_completeAsTokens(uint24 _random) public rand(_random) {
        _depositNative(_random);
        Withdrawal memory withdrawal = _queueAllNative();
        _completeAsShares(withdrawal);
        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), int(depositShares[0]), "shares should return");

        Withdrawal memory requeued = _queueAllNative();
        _exitAll(false);
        uint stakerBalanceBefore = address(staker).balance;
        _completeAsTokens(requeued);
        assertEq(address(staker).balance - stakerBalanceBefore, depositShares[0], "staker should receive requeued ETH");
    }

    /// Owners with positive shares still cannot disable.
    function testFuzz_positiveShares_disable_reverts(uint24 _random) public rand(_random) {
        _depositNative(_random);
        cheats.prank(address(staker));
        cheats.expectRevert(IEigenPodManagerErrors.DepositSharesNotZero.selector);
        eigenPodManager.disablePod();
    }

    function _setCurrentCheckpointTimestamp(uint64 timestamp) internal {
        (uint slot, uint offset) = _checkpointTimestampSlot();
        bytes32 word = cheats.load(address(pod), bytes32(slot));
        uint mask = uint(type(uint64).max) << (offset * 8);
        word = bytes32((uint(word) & ~mask) | (uint(timestamp) << (offset * 8)));
        cheats.store(address(pod), bytes32(slot), word);
    }

    /// @dev Location of `currentCheckpointTimestamp` in the EigenPod storage layout.
    function _checkpointTimestampSlot() internal pure returns (uint slot, uint offset) {
        return (CURRENT_CHECKPOINT_TIMESTAMP_SLOT, CURRENT_CHECKPOINT_TIMESTAMP_OFFSET);
    }

    uint internal constant CURRENT_CHECKPOINT_TIMESTAMP_SLOT = 58;
    uint internal constant CURRENT_CHECKPOINT_TIMESTAMP_OFFSET = 8;
}
