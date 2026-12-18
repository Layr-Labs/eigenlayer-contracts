// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.27;

import "src/test/integration/IntegrationChecks.t.sol";

contract Integration_DisableEigenPod is IntegrationCheckUtils {
    using ArrayLib for *;

    function _init() internal virtual override {
        _configUserTypes(DEFAULT);
    }

    function testFuzz_deposit_queue_disable_cleanup(uint24 _random) public rand(_random) {
        _configAssetTypes(HOLDS_ETH);
        (User staker, IStrategy[] memory strategies, uint[] memory tokenBalances) = _newRandomStaker();

        // 1. Deposit native ETH into EigenLayer.
        uint[] memory depositShares = _calculateExpectedShares(strategies, tokenBalances);
        staker.depositIntoEigenlayer(strategies, tokenBalances);
        check_Deposit_State(staker, strategies, depositShares);
        _checkpointPod(staker);

        // 2. Queue all native ETH shares.
        uint[] memory withdrawableShares = _getStakerWithdrawableShares(staker, strategies);
        Withdrawal[] memory withdrawals = staker.queueWithdrawals(strategies, depositShares);
        bytes32[] memory withdrawalRoots = _getWithdrawalHashes(withdrawals);
        check_QueuedWithdrawal_State(
            staker, User(payable(address(0))), strategies, depositShares, withdrawableShares, withdrawals, withdrawalRoots
        );

        // 3. Disable the pod once the beacon withdrawal is no longer slashable.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), 0, "native shares should remain queued out");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "disable should clear beacon withdrawal");
    }

    function testFuzz_depositQueueMixedSeparate_disable_completeLST(uint24 _random) public rand(_random) {
        IStrategy[] memory strategies = new IStrategy[](2);
        strategies[0] = beaconChainETHStrategy;
        strategies[1] = lstStrats[0];
        (User staker, uint[] memory tokenBalances) = _newStaker(strategies);

        // 1. Deposit native ETH and one LST.
        uint[] memory depositShares = _calculateExpectedShares(strategies, tokenBalances);
        staker.depositIntoEigenlayer(strategies, tokenBalances);
        check_Deposit_State(staker, strategies, depositShares);
        _checkpointPod(staker);

        // 2. Queue beacon-chain ETH and LST as separate withdrawals.
        IStrategy[] memory beaconStrategy = beaconChainETHStrategy.toArray();
        uint[] memory beaconShares = depositShares[0].toArrayU256();
        uint[] memory beaconWithdrawableShares = _getStakerWithdrawableShares(staker, beaconStrategy);
        Withdrawal[] memory beaconWithdrawals = staker.queueWithdrawals(beaconStrategy, beaconShares);
        check_QueuedWithdrawal_State(
            staker,
            User(payable(address(0))),
            beaconStrategy,
            beaconShares,
            beaconWithdrawableShares,
            beaconWithdrawals,
            _getWithdrawalHashes(beaconWithdrawals)
        );

        IStrategy[] memory lstStrategy = strategies[1].toArray();
        uint[] memory lstShares = depositShares[1].toArrayU256();
        uint[] memory lstWithdrawableShares = _getStakerWithdrawableShares(staker, lstStrategy);
        Withdrawal[] memory lstWithdrawals = staker.queueWithdrawals(lstStrategy, lstShares);
        check_QueuedWithdrawal_State(
            staker,
            User(payable(address(0))),
            lstStrategy,
            lstShares,
            lstWithdrawableShares,
            lstWithdrawals,
            _getWithdrawalHashes(lstWithdrawals)
        );

        // 3. Disable the pod.
        _rollBlocksForCompleteWithdrawals(lstWithdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 1, "only LST withdrawal should remain");

        // 4. Pure LST withdrawal remains completable after native restaking is disabled.
        uint[] memory expectedTokens = _calculateExpectedTokens(lstStrategy, lstWithdrawableShares);
        IERC20[] memory tokens = staker.completeWithdrawalAsTokens(lstWithdrawals[0]);
        check_Withdrawal_AsTokens_State(
            staker, User(payable(address(0))), lstWithdrawals[0], lstStrategy, lstWithdrawableShares, tokens, expectedTokens
        );
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "all withdrawals should be complete or cleared");
    }

    function testFuzz_deposit_beaconSlash_queue_disable(uint24 _random) public rand(_random) {
        _configAssetTypes(HOLDS_ETH);
        (User staker, IStrategy[] memory strategies, uint[] memory tokenBalances) = _newRandomStaker();
        cheats.assume(tokenBalances[0] >= 64 ether);

        // 1. Deposit native ETH into EigenLayer.
        uint[] memory depositShares = _calculateExpectedShares(strategies, tokenBalances);
        staker.depositIntoEigenlayer(strategies, tokenBalances);
        check_Deposit_State(staker, strategies, depositShares);

        // 2. Slash on the beacon chain and checkpoint the lower balance.
        uint40[] memory slashedValidators = _choose(staker.getActiveValidators());
        uint64 slashedGwei = beaconChain.slashValidators(slashedValidators, BeaconChainMock.SlashType.Minor);
        beaconChain.advanceEpoch_NoWithdrawNoRewards();
        staker.startCheckpoint();
        staker.completeCheckpoint();
        check_CompleteCheckpoint_WithCLSlashing_HandleRoundDown_State(staker, slashedGwei);
        assertLt(eigenPodManager.beaconChainSlashingFactor(address(staker)), WAD, "BCSF should be slashed");

        // 3. Queue all remaining native ETH shares.
        depositShares = _getStakerDepositShares(staker, strategies);
        uint[] memory withdrawableShares = _getStakerWithdrawableShares(staker, strategies);
        Withdrawal[] memory withdrawals = staker.queueWithdrawals(strategies, depositShares);
        check_QueuedWithdrawal_State(
            staker, User(payable(address(0))), strategies, depositShares, withdrawableShares, withdrawals, _getWithdrawalHashes(withdrawals)
        );

        // 4. A beacon-chain-slashed pod can still disable.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "slashed pod should be disabled");
    }

    function testFuzz_delegateToSlashedOperator_beaconSlash_queue_disable(uint24 _random) public rand(_random) {
        _configAssetTypes(HOLDS_ETH);
        (User staker, IStrategy[] memory strategies, uint[] memory tokenBalances) = _newRandomStaker();
        (User operator,,) = _newRandomOperator();
        (AVS avs,) = _newRandomAVS();
        cheats.assume(tokenBalances[0] >= 64 ether);

        // 1. Slash an operator before the staker delegates, creating a non-trivial DSF on later native deposits.
        {
            OperatorSet memory operatorSet = avs.createOperatorSet(strategies);
            operator.registerForOperatorSet(operatorSet);
            check_Registration_State_NoAllocation(operator, operatorSet, strategies);
            AllocateParams memory allocateParams = _genAllocation_AllAvailable(operator, operatorSet, strategies);
            operator.modifyAllocations(allocateParams);
            check_IncrAlloc_State_Slashable_NoDelegatedStake(operator, allocateParams);
            _rollBlocksForCompleteAllocation(operator, operatorSet, strategies);

            SlashingParams memory slashParams = _genSlashing_Custom(operator, operatorSet, 333_333_333_333_333_333);
            (uint slashId,) = avs.slashOperator(slashParams);
            check_Base_Slashing_State(operator, allocateParams, slashParams, slashId);
        }

        // 2. Delegate to the already-slashed operator, then deposit native ETH.
        staker.delegateTo(operator);
        check_Delegation_State(staker, operator, new IStrategy[](0), new uint[](0));
        uint[] memory depositShares = _calculateExpectedShares(strategies, tokenBalances);
        staker.depositIntoEigenlayer(strategies, tokenBalances);
        check_Deposit_State(staker, strategies, depositShares);
        assertGt(delegationManager.depositScalingFactor(address(staker), beaconChainETHStrategy), WAD, "DSF should forgive prior slash");

        // 3. Beacon slash the pod to combine operator magnitude rounding with BCSF rounding.
        {
            uint40[] memory slashedValidators = _choose(staker.getActiveValidators());
            uint64 slashedGwei = beaconChain.slashValidators(slashedValidators, BeaconChainMock.SlashType.Minor);
            beaconChain.advanceEpoch_NoWithdrawNoRewards();
            staker.startCheckpoint();
            staker.completeCheckpoint();
            check_CompleteCheckpoint_WithCLSlashing_HandleRoundDown_State(staker, slashedGwei);
        }

        // 4. Queue all native ETH shares.
        depositShares = _getStakerDepositShares(staker, strategies);
        Withdrawal[] memory withdrawals;
        {
            uint[] memory withdrawableShares = _getStakerWithdrawableShares(staker, strategies);
            withdrawals = staker.queueWithdrawals(strategies, depositShares);
            check_QueuedWithdrawal_State(
                staker, operator, strategies, depositShares, withdrawableShares, withdrawals, _getWithdrawalHashes(withdrawals)
            );
        }

        // 5. Disable once the queue is no longer slashable.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
    }

    function testFuzz_delegate_queue_slashBeforeDelay_disable(uint24 _random) public rand(_random) {
        _configAssetTypes(HOLDS_ETH);
        (User staker, IStrategy[] memory strategies, uint[] memory tokenBalances) = _newRandomStaker();
        (User operator,,) = _newRandomOperator();
        (AVS avs,) = _newRandomAVS();

        // 1. Deposit native ETH and delegate to an operator.
        uint[] memory depositShares = _calculateExpectedShares(strategies, tokenBalances);
        staker.depositIntoEigenlayer(strategies, tokenBalances);
        check_Deposit_State(staker, strategies, depositShares);
        staker.delegateTo(operator);
        check_Delegation_State(staker, operator, strategies, depositShares);
        _checkpointPod(staker);

        // 2. Allocate the delegated native stake to an AVS.
        OperatorSet memory operatorSet = avs.createOperatorSet(strategies);
        operator.registerForOperatorSet(operatorSet);
        check_Registration_State_NoAllocation(operator, operatorSet, strategies);
        AllocateParams memory allocateParams = _genAllocation_AllAvailable(operator, operatorSet, strategies);
        operator.modifyAllocations(allocateParams);
        check_IncrAlloc_State_Slashable(operator, allocateParams);
        _rollBlocksForCompleteAllocation(operator, operatorSet, strategies);

        // 3. Queue all native shares.
        uint[] memory withdrawableShares = _getStakerWithdrawableShares(staker, strategies);
        Withdrawal[] memory withdrawals = staker.queueWithdrawals(strategies, depositShares);
        check_QueuedWithdrawal_State(
            staker, operator, strategies, depositShares, withdrawableShares, withdrawals, _getWithdrawalHashes(withdrawals)
        );

        // 4. Slash while the queued withdrawal is still slashable.
        SlashingParams memory slashParams = _genSlashing_Half(operator, operatorSet);
        (uint slashId,) = avs.slashOperator(slashParams);
        check_Base_Slashing_State(operator, allocateParams, slashParams, slashId);

        // 5. Disable succeeds even though the pod holds more than the slashed queued withdrawal is worth.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        {
            (uint podBalanceWei, uint queuedBeaconWei) = _podAndQueuedBeaconWei(staker);
            assertGt(podBalanceWei, queuedBeaconWei, "queue slash should reduce queued entitlement below pod value");
        }

        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "disable should clear beacon withdrawal");
    }

    function testFuzz_deposit_delegate_undelegate_disable_cleanup(uint24 _random) public rand(_random) {
        _configAssetTypes(HOLDS_ETH);
        (User staker, IStrategy[] memory strategies, uint[] memory tokenBalances) = _newRandomStaker();
        User operator = _newRandomOperator_NoAssets();

        // 1. Deposit native ETH and delegate.
        uint[] memory depositShares = _calculateExpectedShares(strategies, tokenBalances);
        staker.depositIntoEigenlayer(strategies, tokenBalances);
        check_Deposit_State(staker, strategies, depositShares);
        staker.delegateTo(operator);
        check_Delegation_State(staker, operator, strategies, depositShares);
        _checkpointPod(staker);

        // 2. Undelegate, creating a real delegation-lifecycle queued beacon withdrawal.
        uint[] memory withdrawableShares = _getStakerWithdrawableShares(staker, strategies);
        Withdrawal[] memory withdrawals = staker.undelegate();
        bytes32[] memory withdrawalRoots = _getWithdrawalHashes(withdrawals);
        check_Undelegate_State(staker, operator, withdrawals, withdrawalRoots, strategies, withdrawableShares);

        // 3. Disable after the queue is no longer slashable.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");

        // 4. Disable clears the undelegate-created beacon withdrawal.
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "disable should clear beacon withdrawal");
    }

    function testFuzz_deposit_queue_disable_exitValidators_sweep(uint24 _random) public rand(_random) {
        User staker = _newEmptyStaker();

        // 1. Start 0x01 validators and verify them into EigenLayer.
        (uint40[] memory validators, uint64 totalBalanceGwei) = staker.startETH1Validators(uint8(_randUint({min: 2, max: 8})));
        staker.verifyWithdrawalCredentials(validators);
        IStrategy[] memory strategies = beaconChainETHStrategy.toArray();
        uint[] memory depositShares = (totalBalanceGwei * GWEI_TO_WEI).toArrayU256();
        check_Deposit_State(staker, strategies, depositShares);
        _checkpointPod(staker);

        // 2. Queue all native ETH shares and disable once the queue is no longer slashable.
        uint[] memory withdrawableShares = _getStakerWithdrawableShares(staker, strategies);
        Withdrawal[] memory withdrawals = staker.queueWithdrawals(strategies, depositShares);
        check_QueuedWithdrawal_State(
            staker, User(payable(address(0))), strategies, depositShares, withdrawableShares, withdrawals, _getWithdrawalHashes(withdrawals)
        );
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");

        // 3. After disable, the owner can request full validator exits without re-entering restaking.
        uint64 exitedBalanceGwei = staker.exitValidators(validators);
        beaconChain.advanceEpoch_NoRewards();
        assertEq(address(staker.pod()).balance, uint(exitedBalanceGwei) * GWEI_TO_WEI, "exited ETH should land in disabled pod");

        // 4. The owner can sweep ETH that arrived in the disabled pod.
        address recipient = address(0xBEEF);
        uint recipientBalanceBefore = recipient.balance;
        uint podBalanceBefore = address(staker.pod()).balance;
        staker.withdrawDisabledPodETH(recipient);
        assertEq(address(staker.pod()).balance, 0, "pod should be swept");
        assertEq(recipient.balance, recipientBalanceBefore + podBalanceBefore, "recipient should receive disabled pod ETH");
    }

    function testFuzz_deposit_queue_disable_consolidate_exit_sweep(uint24 _random) public rand(_random) {
        User staker = _newEmptyStaker();

        // 1. Start 0x01 validators and verify them into EigenLayer.
        (uint40[] memory validators, uint64 totalBalanceGwei) = staker.startETH1Validators(uint8(_randUint({min: 2, max: 8})));
        staker.verifyWithdrawalCredentials(validators);
        IStrategy[] memory strategies = beaconChainETHStrategy.toArray();
        uint[] memory depositShares = (totalBalanceGwei * GWEI_TO_WEI).toArrayU256();
        check_Deposit_State(staker, strategies, depositShares);
        _checkpointPod(staker);

        // 2. Queue all native ETH shares and disable once the queue is no longer slashable.
        uint[] memory withdrawableShares = _getStakerWithdrawableShares(staker, strategies);
        Withdrawal[] memory withdrawals = staker.queueWithdrawals(strategies, depositShares);
        check_QueuedWithdrawal_State(
            staker, User(payable(address(0))), strategies, depositShares, withdrawableShares, withdrawals, _getWithdrawalHashes(withdrawals)
        );
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");

        // 3. Compact the validators; balance moves on the beacon chain only and the disabled pod does not track it.
        (uint40[] memory newValidators, uint40[] memory consolidated) = staker.maxConsolidation(validators);
        assertEq(newValidators.length + consolidated.length, validators.length, "every validator should be a target or a source");
        uint64 remainingBalanceGwei;
        for (uint i; i < newValidators.length; ++i) {
            remainingBalanceGwei += beaconChain.currentBalance(newValidators[i]);
        }
        for (uint i; i < consolidated.length; ++i) {
            assertEq(beaconChain.currentBalance(consolidated[i]), 0, "consolidated source should have moved its balance");
        }
        assertEq(remainingBalanceGwei, totalBalanceGwei, "consolidation should preserve total balance");
        assertEq(staker.pod().activeValidatorCount(), validators.length, "disabled pod should no longer track validator changes");

        // 4. Exit the remaining validators; ETH lands in the disabled pod and the owner sweeps it.
        uint64 exitedBalanceGwei = staker.exitValidators(newValidators);
        beaconChain.advanceEpoch_NoRewards();
        assertEq(exitedBalanceGwei, totalBalanceGwei, "all consolidated balance should exit");
        assertEq(address(staker.pod()).balance, uint(exitedBalanceGwei) * GWEI_TO_WEI, "exited ETH should land in disabled pod");

        address recipient = address(0xBEEF);
        uint recipientBalanceBefore = recipient.balance;
        staker.withdrawDisabledPodETH(recipient);
        assertEq(address(staker.pod()).balance, 0, "pod should be swept");
        assertEq(
            recipient.balance, recipientBalanceBefore + uint(exitedBalanceGwei) * GWEI_TO_WEI, "recipient should receive disabled pod ETH"
        );
    }

    function testFuzz_verifyWC_queue_openCheckpoint_disable_exitValidators_sweep(uint24 _random) public rand(_random) {
        User staker = _newEmptyStaker();

        // 1. Start 0x01 validators and verify them into EigenLayer.
        (uint40[] memory validators, uint64 totalBalanceGwei) = staker.startETH1Validators(uint8(_randUint({min: 2, max: 8})));
        staker.verifyWithdrawalCredentials(validators);
        IStrategy[] memory strategies = beaconChainETHStrategy.toArray();
        uint[] memory depositShares = (totalBalanceGwei * GWEI_TO_WEI).toArrayU256();
        check_Deposit_State(staker, strategies, depositShares);

        // 2. Queue all native ETH shares.
        uint[] memory withdrawableShares = _getStakerWithdrawableShares(staker, strategies);
        Withdrawal[] memory withdrawals = staker.queueWithdrawals(strategies, depositShares);
        check_QueuedWithdrawal_State(
            staker, User(payable(address(0))), strategies, depositShares, withdrawableShares, withdrawals, _getWithdrawalHashes(withdrawals)
        );

        // 3. Start a checkpoint and leave it open.
        beaconChain.advanceEpoch_NoRewards();
        staker.startCheckpoint();
        assertTrue(staker.pod().currentCheckpointTimestamp() != 0, "checkpoint should be open");

        // 4. Disable once the queue is no longer slashable.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");

        // 5. Exit the validators and sweep the pod.
        uint64 exitedBalanceGwei = staker.exitValidators(validators);
        beaconChain.advanceEpoch_NoRewards();
        uint podBalanceBefore = address(staker.pod()).balance;
        assertEq(podBalanceBefore, uint(exitedBalanceGwei) * GWEI_TO_WEI, "exited ETH should land in disabled pod");

        address recipient = address(0xBEEF);
        uint recipientBalanceBefore = recipient.balance;
        staker.withdrawDisabledPodETH(recipient);
        assertEq(address(staker.pod()).balance, 0, "pod should be swept");
        assertEq(recipient.balance, recipientBalanceBefore + podBalanceBefore, "recipient should receive disabled pod ETH");
    }

    /// @notice The pod's tracked value exceeds the queued beacon value, a state the removed
    /// `PodValueExceedsQueuedWithdrawals` check rejected: an operator slash lowers the queued value while the
    /// pod keeps all its ETH, and extra ETH is checkpointed into the pod after the first queue.
    function testFuzz_delegate_slash_queue_checkpointExtraETH_disable_exitValidators_sweep(uint24 _random) public rand(_random) {
        User staker = _newEmptyStaker();
        User operator = _newRandomOperator_NoAssets();
        IStrategy[] memory strategies = beaconChainETHStrategy.toArray();

        // 1. Start 0x01 validators, verify them, delegate, and checkpoint.
        (uint40[] memory validators, uint64 totalBalanceGwei) = _startVerifyDelegateCheckpoint(staker, operator);

        // 2. Slash the operator's beacon allocation before queueing.
        _allocateAndSlashHalf(operator, strategies);

        // 3. Queue all native ETH shares.
        Withdrawal[] memory withdrawals = _queueAllBeacon(staker, operator);

        // 4. Send extra ETH to the pod and checkpoint it, minting new deposit shares.
        uint extraWei = _randUint({min: 1, max: 10 ether / GWEI_TO_WEI}) * GWEI_TO_WEI;
        cheats.deal(address(this), extraWei);
        (bool success,) = payable(address(staker.pod())).call{value: extraWei}("");
        assertTrue(success, "pod should accept ETH");
        beaconChain.advanceEpoch_NoWithdrawNoRewards();
        _checkpointPod(staker);
        assertEq(uint(eigenPodManager.podOwnerDepositShares(address(staker))), extraWei, "extra ETH should be credited as shares");

        // 5. Queue the newly credited shares too, so deposit shares are 0 again.
        Withdrawal[] memory extraWithdrawals = _queueAllBeacon(staker, operator);

        // 6. Pod value exceeds queued beacon value by more than the old 1 gwei tolerance.
        _rollBlocksForCompleteWithdrawals(extraWithdrawals);
        {
            (uint podBalanceWei, uint queuedBeaconWei) = _podAndQueuedBeaconWei(staker);
            assertGt(podBalanceWei, queuedBeaconWei + GWEI_TO_WEI, "pod value should exceed queued value beyond 1 gwei");
        }

        // 7. Disable clears both beacon withdrawals.
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        assertFalse(delegationManager.pendingWithdrawals(delegationManager.calculateWithdrawalRoot(withdrawals[0])), "first cleared");
        assertFalse(delegationManager.pendingWithdrawals(delegationManager.calculateWithdrawalRoot(extraWithdrawals[0])), "second cleared");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "disable should clear beacon withdrawals");

        // 8. Exit the validators and sweep the full pod balance, including the slashed part.
        uint64 exitedBalanceGwei = staker.exitValidators(validators);
        beaconChain.advanceEpoch_NoRewards();
        assertEq(exitedBalanceGwei, totalBalanceGwei, "beacon balance should be untouched by the operator slash");
        _sweepAndCheck(staker, uint(exitedBalanceGwei) * GWEI_TO_WEI + extraWei);
    }

    /// @notice With SLASHING paused for the beacon strategy, an operator slash skips beacon ETH, so a queued
    /// beacon withdrawal keeps its value and the owner recovers all ETH after disabling.
    function testFuzz_delegate_queue_pauseBeaconSlashing_slash_disable_sweep(uint24 _random) public rand(_random) {
        User staker = _newEmptyStaker();
        User operator = _newRandomOperator_NoAssets();
        (AVS avs,) = _newRandomAVS();
        IStrategy[] memory strategies = beaconChainETHStrategy.toArray();

        // 1. Start 0x01 validators, verify them, delegate, and checkpoint.
        (uint40[] memory validators, uint64 totalBalanceGwei) = _startVerifyDelegateCheckpoint(staker, operator);

        // 2. Allocate the operator's beacon magnitude to an operator set.
        OperatorSet memory operatorSet = avs.createOperatorSet(strategies);
        operator.registerForOperatorSet(operatorSet);
        check_Registration_State_NoAllocation(operator, operatorSet, strategies);
        {
            AllocateParams memory allocateParams = _genAllocation_AllAvailable(operator, operatorSet, strategies);
            operator.modifyAllocations(allocateParams);
            check_IncrAlloc_State_Slashable(operator, allocateParams);
            _rollBlocksForCompleteAllocation(operator, operatorSet, strategies);
        }

        // 3. Queue all native ETH shares.
        Withdrawal[] memory withdrawals = _queueAllBeacon(staker, operator);
        (, uint[][] memory queuedSharesBefore) = delegationManager.getQueuedWithdrawals(address(staker));

        // 4. Pause slashing for the beacon strategy (the mainnet pauser multisig on forks).
        cheats.prank(eigenLayerPauserReg.isPauser(pauser) ? pauser : pauserMultisig);
        allocationManager.pause(beaconChainETHStrategy, uint8(1 << uint8(IAllocationManagerTypes.PauseAction.SLASHING)));
        assertTrue(allocationManager.paused(beaconChainETHStrategy, IAllocationManagerTypes.PauseAction.SLASHING), "slashing paused");

        // 5. Slash the operator while the beacon withdrawal is still slashable. Beacon is skipped.
        {
            uint64 maxMagnitudeBefore = allocationManager.getMaxMagnitude(address(operator), beaconChainETHStrategy);
            SlashingParams memory slashParams = _genSlashing_Half(operator, operatorSet);
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit IAllocationManagerEvents.StrategySlashingSkipped(address(operator), operatorSet, beaconChainETHStrategy);
            (, uint[] memory slashedShares) = avs.slashOperator(slashParams);
            assertEq(slashedShares[0], 0, "no beacon shares should be slashed");
            assertEq(
                allocationManager.getMaxMagnitude(address(operator), beaconChainETHStrategy), maxMagnitudeBefore, "max magnitude unchanged"
            );
            (, uint[][] memory queuedSharesAfter) = delegationManager.getQueuedWithdrawals(address(staker));
            assertEq(queuedSharesAfter[0][0], queuedSharesBefore[0][0], "queued beacon value should be unchanged");
        }

        // 6. Disable once the queue is no longer slashable.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "disable should clear beacon withdrawal");

        // 7. Exit the validators and sweep the full ETH balance.
        uint64 exitedBalanceGwei = staker.exitValidators(validators);
        beaconChain.advanceEpoch_NoRewards();
        assertEq(exitedBalanceGwei, totalBalanceGwei, "all ETH should exit");
        _sweepAndCheck(staker, uint(totalBalanceGwei) * GWEI_TO_WEI);
    }

    /// @notice A checkpoint left open at disable is frozen: it cannot complete, so a beacon chain slash it
    /// would have applied does not change shares or the beacon chain slashing factor.
    function testFuzz_delegate_queue_beaconSlash_openCheckpoint_disable_checkpointFrozen(uint24 _random) public rand(_random) {
        _queue_openCheckpoint_disable_checkpointFrozen({slashValidator: true});
    }

    /// @notice A checkpoint left open at disable is frozen: it cannot complete, so a balance increase it
    /// would have credited does not mint deposit shares or operator shares.
    function testFuzz_delegate_queue_rewards_openCheckpoint_disable_checkpointFrozen(uint24 _random) public rand(_random) {
        _queue_openCheckpoint_disable_checkpointFrozen({slashValidator: false});
    }

    function testFuzz_queue_disable_podActionsRevert(uint24 _random) public rand(_random) {
        User staker = _newEmptyStaker();

        // 1. Start 0x01 validators, verify them, checkpoint, queue all shares, and disable.
        (uint40[] memory validators,) = staker.startETH1Validators(uint8(_randUint({min: 2, max: 8})));
        staker.verifyWithdrawalCredentials(validators);
        _checkpointPod(staker);
        Withdrawal[] memory withdrawals = _queueAllBeacon(staker, User(payable(address(0))));
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");

        // 2. A stale balance proof for a slashed validator cannot start a checkpoint.
        beaconChain.slashValidators(_asArray(validators[0]), BeaconChainMock.SlashType.Minor);
        beaconChain.advanceEpoch_NoWithdrawNoRewards();
        cheats.expectRevert(IEigenPodErrors.RestakingDisabled.selector);
        staker.verifyStaleBalance(validators[0]);

        // 3. Checkpoints cannot be started.
        cheats.expectRevert(IEigenPodErrors.RestakingDisabled.selector);
        staker.startCheckpoint();

        // 4. New validators cannot be verified.
        (uint40[] memory newValidators,) = staker.startETH1Validators(1);
        cheats.expectRevert(IEigenPodErrors.RestakingDisabled.selector);
        staker.verifyWithdrawalCredentials(newValidators);

        // 5. The pod cannot stake through the EigenPodManager.
        cheats.deal(address(staker), 32 ether);
        cheats.prank(address(staker));
        cheats.expectRevert(IEigenPodErrors.RestakingDisabled.selector);
        eigenPodManager.stake{value: 32 ether}(bytes("pubkey"), bytes("signature"), bytes32(0));

        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), 0, "no shares should be credited");
    }

    function testFuzz_depositQueueMixed_revert_disable_completeMixed_disable(uint24 _random) public rand(_random) {
        IStrategy[] memory strategies = new IStrategy[](2);
        strategies[0] = beaconChainETHStrategy;
        strategies[1] = lstStrats[0];
        (User staker, uint[] memory tokenBalances) = _newStaker(strategies);

        // 1. Deposit native ETH and one LST.
        uint[] memory depositShares = _calculateExpectedShares(strategies, tokenBalances);
        staker.depositIntoEigenlayer(strategies, tokenBalances);
        check_Deposit_State(staker, strategies, depositShares);
        _checkpointPod(staker);

        // 2. Queue beacon chain ETH and the LST in one withdrawal.
        uint[] memory withdrawableShares = _getStakerWithdrawableShares(staker, strategies);
        Withdrawal[] memory withdrawals = staker.queueWithdrawals(strategies, depositShares);
        check_QueuedWithdrawal_State(
            staker, User(payable(address(0))), strategies, depositShares, withdrawableShares, withdrawals, _getWithdrawalHashes(withdrawals)
        );

        // 3. Disable reverts on the mixed withdrawal even after its delay.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        cheats.expectRevert(IDelegationManagerErrors.MixedWithdrawalNotClearable.selector);
        staker.disablePod();
        assertFalse(staker.pod().restakingDisabled(), "pod should not be disabled");

        // 4. Complete the mixed withdrawal; disable then succeeds.
        staker.completeWithdrawalAsTokens(withdrawals[0]);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
    }

    /// @notice A queued beacon withdrawal is slashable through `startBlock + minWithdrawalDelayBlocks`
    /// inclusive, so disable reverts at that block and succeeds one block later.
    function testFuzz_deposit_queue_disableAtDelayBoundary(uint24 _random) public rand(_random) {
        _configAssetTypes(HOLDS_ETH);
        (User staker, IStrategy[] memory strategies, uint[] memory tokenBalances) = _newRandomStaker();

        // 1. Deposit native ETH and queue all of it.
        uint[] memory depositShares = _calculateExpectedShares(strategies, tokenBalances);
        staker.depositIntoEigenlayer(strategies, tokenBalances);
        check_Deposit_State(staker, strategies, depositShares);
        _checkpointPod(staker);
        Withdrawal[] memory withdrawals = staker.queueWithdrawals(strategies, depositShares);
        uint32 slashableUntil = withdrawals[0].startBlock + delegationManager.minWithdrawalDelayBlocks();

        // 2. Disable reverts while the withdrawal is still slashable.
        cheats.roll(slashableUntil);
        cheats.expectRevert(IDelegationManagerErrors.WithdrawalDelayNotElapsed.selector);
        staker.disablePod();
        assertFalse(staker.pod().restakingDisabled(), "pod should not be disabled at the boundary");

        // 3. Disable succeeds one block later.
        cheats.roll(slashableUntil + 1);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "disable should clear beacon withdrawal");
    }

    /// @notice Pre-slashing-upgrade (legacy) withdrawals are not tracked per staker, so disable neither checks
    /// nor clears them. After disable they can no longer be completed; the ETH is recovered by sweeping the pod.
    function testFuzz_queue_legacyWithdrawal_disable_legacyNotCompletable_sweep(uint24 _random) public rand(_random) {
        User staker = _newEmptyStaker();

        // 1. Start 0x01 validators, verify them, checkpoint, and queue all shares.
        (uint40[] memory validators, uint64 totalBalanceGwei) = staker.startETH1Validators(uint8(_randUint({min: 2, max: 8})));
        staker.verifyWithdrawalCredentials(validators);
        _checkpointPod(staker);
        Withdrawal[] memory withdrawals = _queueAllBeacon(staker, User(payable(address(0))));

        // 2. Emulate a legacy beacon withdrawal: pending in the DelegationManager, but not in the staker's roots.
        Withdrawal memory legacy = Withdrawal({
            staker: address(staker),
            delegatedTo: address(0),
            withdrawer: address(staker),
            nonce: type(uint).max,
            startBlock: uint32(block.number),
            strategies: beaconChainETHStrategy.toArray(),
            scaledShares: uint(1 ether).toArrayU256()
        });
        bytes32 legacyRoot = delegationManager.calculateWithdrawalRoot(legacy);
        // `pendingWithdrawals` is at storage slot 158 of the DelegationManager.
        cheats.store(address(delegationManager), keccak256(abi.encode(legacyRoot, uint(158))), bytes32(uint(1)));
        assertTrue(delegationManager.pendingWithdrawals(legacyRoot), "legacy withdrawal should be pending");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 1, "legacy root should not be tracked");

        // 3. Disable clears the tracked withdrawal and leaves the legacy one pending.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "tracked withdrawal should be cleared");
        assertTrue(delegationManager.pendingWithdrawals(legacyRoot), "legacy withdrawal should remain pending");

        // 4. The legacy withdrawal can no longer be completed, as tokens or as shares.
        // Called directly: the User helper would first exit validators and start a checkpoint.
        IERC20[] memory tokens = NATIVE_ETH.toArray();
        cheats.prank(address(staker));
        cheats.expectRevert(IEigenPodErrors.RestakingDisabled.selector);
        delegationManager.completeQueuedWithdrawal(legacy, tokens, true);
        cheats.prank(address(staker));
        cheats.expectRevert(IEigenPodManagerErrors.RestakingDisabled.selector);
        delegationManager.completeQueuedWithdrawal(legacy, tokens, false);

        // 5. The owner recovers all ETH by exiting and sweeping.
        uint64 exitedBalanceGwei = staker.exitValidators(validators);
        beaconChain.advanceEpoch_NoRewards();
        assertEq(exitedBalanceGwei, totalBalanceGwei, "all ETH should exit");
        _sweepAndCheck(staker, uint(totalBalanceGwei) * GWEI_TO_WEI);
    }

    /// @notice After disabling, undelegating has nothing to queue: no beacon withdrawal is created and the
    /// operator's beacon shares are unchanged.
    function testFuzz_delegate_queue_disable_undelegate(uint24 _random) public rand(_random) {
        User staker = _newEmptyStaker();
        User operator = _newRandomOperator_NoAssets();

        // 1. Start 0x01 validators, verify them, delegate, checkpoint, queue all shares, and disable.
        _startVerifyDelegateCheckpoint(staker, operator);
        Withdrawal[] memory withdrawals = _queueAllBeacon(staker, operator);
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        uint operatorSharesBefore = delegationManager.operatorShares(address(operator), beaconChainETHStrategy);

        // 2. Undelegate succeeds without queueing a beacon withdrawal.
        Withdrawal[] memory undelegateWithdrawals = staker.undelegate();
        assertEq(undelegateWithdrawals.length, 0, "undelegate should expect no withdrawals");
        assertFalse(delegationManager.isDelegated(address(staker)), "staker should be undelegated");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "no withdrawal should be queued");
        assertEq(
            delegationManager.operatorShares(address(operator), beaconChainETHStrategy), operatorSharesBefore, "operator shares unchanged"
        );
        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), 0, "deposit shares should stay 0");
    }

    /// @notice After disabling, redelegating has nothing to move: no beacon withdrawal is created and neither
    /// operator's beacon shares change.
    function testFuzz_delegate_queue_disable_redelegate(uint24 _random) public rand(_random) {
        User staker = _newEmptyStaker();
        User operator = _newRandomOperator_NoAssets();
        User newOperator = _newRandomOperator_NoAssets();

        // 1. Start 0x01 validators, verify them, delegate, checkpoint, queue all shares, and disable.
        _startVerifyDelegateCheckpoint(staker, operator);
        Withdrawal[] memory withdrawals = _queueAllBeacon(staker, operator);
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        uint operatorSharesBefore = delegationManager.operatorShares(address(operator), beaconChainETHStrategy);
        uint newOperatorSharesBefore = delegationManager.operatorShares(address(newOperator), beaconChainETHStrategy);

        // 2. Redelegate succeeds without queueing a beacon withdrawal.
        Withdrawal[] memory redelegateWithdrawals = staker.redelegate(newOperator);
        assertEq(redelegateWithdrawals.length, 0, "redelegate should expect no withdrawals");
        assertEq(delegationManager.delegatedTo(address(staker)), address(newOperator), "staker should be delegated to new operator");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "no withdrawal should be queued");
        assertEq(
            delegationManager.operatorShares(address(operator), beaconChainETHStrategy),
            operatorSharesBefore,
            "old operator shares unchanged"
        );
        assertEq(
            delegationManager.operatorShares(address(newOperator), beaconChainETHStrategy),
            newOperatorSharesBefore,
            "new operator shares unchanged"
        );
        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), 0, "deposit shares should stay 0");
    }

    /// @notice Documents the assumption `disablePod` relies on: beacon chain ETH slashing is paused in the
    /// AllocationManager. Without the pause, an operator slash that lands while the beacon withdrawal is queued
    /// lowers the queued value, yet `disablePod` still succeeds once the delay elapses and the owner sweeps the
    /// pod's full ETH, including the slashed part. The pause is what prevents this.
    function testFuzz_beaconSlashingNotPaused_delegate_queue_slash_disable_sweepsSlashedETH(uint24 _random) public rand(_random) {
        User staker = _newEmptyStaker();
        User operator = _newRandomOperator_NoAssets();
        (AVS avs,) = _newRandomAVS();
        IStrategy[] memory strategies = beaconChainETHStrategy.toArray();
        assertFalse(
            allocationManager.paused(beaconChainETHStrategy, IAllocationManagerTypes.PauseAction.SLASHING),
            "this test requires beacon slashing to be unpaused"
        );

        // 1. Start 0x01 validators, verify them, delegate, and checkpoint.
        (uint40[] memory validators, uint64 totalBalanceGwei) = _startVerifyDelegateCheckpoint(staker, operator);

        // 2. Allocate the operator's beacon magnitude to an operator set.
        OperatorSet memory operatorSet = avs.createOperatorSet(strategies);
        operator.registerForOperatorSet(operatorSet);
        check_Registration_State_NoAllocation(operator, operatorSet, strategies);
        AllocateParams memory allocateParams = _genAllocation_AllAvailable(operator, operatorSet, strategies);
        operator.modifyAllocations(allocateParams);
        check_IncrAlloc_State_Slashable(operator, allocateParams);
        _rollBlocksForCompleteAllocation(operator, operatorSet, strategies);

        // 3. Queue all native ETH shares.
        Withdrawal[] memory withdrawals = _queueAllBeacon(staker, operator);
        (, uint[][] memory queuedSharesBefore) = delegationManager.getQueuedWithdrawals(address(staker));

        // 4. Slash the operator while the beacon withdrawal is still slashable; the queued value drops.
        {
            SlashingParams memory slashParams = _genSlashing_Half(operator, operatorSet);
            (uint slashId,) = avs.slashOperator(slashParams);
            check_Base_Slashing_State(operator, allocateParams, slashParams, slashId);
            (, uint[][] memory queuedSharesAfter) = delegationManager.getQueuedWithdrawals(address(staker));
            assertLt(queuedSharesAfter[0][0], queuedSharesBefore[0][0], "slash should reduce the queued beacon value");
        }

        // 5. Once the delay elapses, disable still succeeds and clears the slashed withdrawal.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "disable should clear beacon withdrawal");

        // 6. The owner exits and sweeps all ETH, including the part the slash was meant to remove.
        uint64 exitedBalanceGwei = staker.exitValidators(validators);
        beaconChain.advanceEpoch_NoRewards();
        assertEq(exitedBalanceGwei, totalBalanceGwei, "beacon balance should be untouched by the operator slash");
        _sweepAndCheck(staker, uint(totalBalanceGwei) * GWEI_TO_WEI);
    }

    /// @notice `disablePod` clears every queued beacon withdrawal in a single transaction, so it must fit in the
    /// EIP-7825 per-transaction gas cap (2^24). The cap applies to gas before refunds, which is what `gasleft()`
    /// measures. Run isolated so storage is cold and its tx-start values are the queued (nonzero) ones.
    /// forge-config: default.isolate = true
    /// forge-config: forktest.isolate = true
    function test_disablePod_manyBeaconWithdrawals_withinTxGasCap() public rand(0) {
        uint numWithdrawals = 200;
        uint txGasCap = 16_777_216;
        User staker = _newEmptyStaker();

        // 1. Start one 0x01 validator, verify it, and checkpoint.
        (uint40[] memory validators,) = staker.startETH1Validators(1);
        staker.verifyWithdrawalCredentials(validators);
        _checkpointPod(staker);

        // 2. Queue all deposit shares as `numWithdrawals` beacon-only withdrawals, in batches so each
        // isolated queueing transaction also stays under the cap.
        uint batchSize = 20;
        uint totalShares = uint(eigenPodManager.podOwnerDepositShares(address(staker)));
        uint sharesPerWithdrawal = totalShares / numWithdrawals / GWEI_TO_WEI * GWEI_TO_WEI;
        for (uint b; b < numWithdrawals / batchSize; ++b) {
            QueuedWithdrawalParams[] memory params = new QueuedWithdrawalParams[](batchSize);
            for (uint i; i < batchSize; ++i) {
                bool last = b * batchSize + i == numWithdrawals - 1;
                uint shares = last ? totalShares - sharesPerWithdrawal * (numWithdrawals - 1) : sharesPerWithdrawal;
                params[i] = QueuedWithdrawalParams({
                    strategies: beaconChainETHStrategy.toArray(),
                    depositShares: shares.toArrayU256(),
                    __deprecated_withdrawer: address(staker)
                });
            }
            cheats.prank(address(staker));
            delegationManager.queueWithdrawals(params);
        }
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, numWithdrawals, "all withdrawals should be queued");
        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), 0, "all deposit shares should be queued");
        cheats.roll(block.number + delegationManager.minWithdrawalDelayBlocks() + 1);

        // 3. Disable and measure the gas used by the call.
        cheats.prank(address(staker));
        uint gasBefore = gasleft();
        eigenPodManager.disablePod();
        uint gasUsed = gasBefore - gasleft();
        emit log_named_uint("disablePod gas used", gasUsed);

        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");
        assertEq(delegationManager.getQueuedWithdrawalRoots(address(staker)).length, 0, "all withdrawals should be cleared");
        // Add the 21,000 intrinsic gas of the transaction.
        assertLt(gasUsed + 21_000, txGasCap, "disablePod should fit in the EIP-7825 tx gas cap");
    }

    function _queue_openCheckpoint_disable_checkpointFrozen(bool slashValidator) internal {
        User staker = _newEmptyStaker();
        User operator = _newRandomOperator_NoAssets();

        // 1. Start 0x01 validators, verify them, delegate, and checkpoint.
        (uint40[] memory validators,) = _startVerifyDelegateCheckpoint(staker, operator);

        // 2. Queue all native ETH shares.
        Withdrawal[] memory withdrawals = _queueAllBeacon(staker, operator);

        // 3. Change the beacon balance and open a checkpoint that would apply the change.
        if (slashValidator) {
            beaconChain.slashValidators(_asArray(validators[0]), BeaconChainMock.SlashType.Minor);
            beaconChain.advanceEpoch_NoWithdrawNoRewards();
        } else {
            beaconChain.advanceEpoch_NoWithdraw();
        }
        staker.startCheckpoint();
        uint64 checkpointTimestamp = staker.pod().currentCheckpointTimestamp();
        assertTrue(checkpointTimestamp != 0, "checkpoint should be open");

        // 4. Disable with the checkpoint open.
        _rollBlocksForCompleteWithdrawals(withdrawals);
        int depositSharesBefore = eigenPodManager.podOwnerDepositShares(address(staker));
        uint operatorSharesBefore = delegationManager.operatorShares(address(operator), beaconChainETHStrategy);
        uint64 bcsfBefore = eigenPodManager.beaconChainSlashingFactor(address(staker));
        staker.disablePod();
        assertTrue(staker.pod().restakingDisabled(), "pod should be disabled");

        // 5. The open checkpoint can no longer be completed and nothing changes.
        cheats.expectRevert(IEigenPodErrors.RestakingDisabled.selector);
        staker.completeCheckpoint();
        assertEq(staker.pod().currentCheckpointTimestamp(), checkpointTimestamp, "checkpoint should stay open");
        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), depositSharesBefore, "deposit shares unchanged");
        assertEq(
            delegationManager.operatorShares(address(operator), beaconChainETHStrategy), operatorSharesBefore, "operator shares unchanged"
        );
        assertEq(eigenPodManager.beaconChainSlashingFactor(address(staker)), bcsfBefore, "BCSF unchanged");
    }

    /// @dev Starts 2-8 0x01 validators, verifies them, delegates to `operator`, and completes a checkpoint.
    function _startVerifyDelegateCheckpoint(User staker, User operator)
        internal
        returns (uint40[] memory validators, uint64 totalBalanceGwei)
    {
        (validators, totalBalanceGwei) = staker.startETH1Validators(uint8(_randUint({min: 2, max: 8})));
        staker.verifyWithdrawalCredentials(validators);
        IStrategy[] memory strategies = beaconChainETHStrategy.toArray();
        uint[] memory depositShares = (totalBalanceGwei * GWEI_TO_WEI).toArrayU256();
        check_Deposit_State(staker, strategies, depositShares);
        staker.delegateTo(operator);
        check_Delegation_State(staker, operator, strategies, depositShares);
        _checkpointPod(staker);
    }

    /// @dev Allocates all of the operator's available magnitude to a new operator set and slashes half of it.
    function _allocateAndSlashHalf(User operator, IStrategy[] memory strategies) internal {
        (AVS avs,) = _newRandomAVS();
        OperatorSet memory operatorSet = avs.createOperatorSet(strategies);
        operator.registerForOperatorSet(operatorSet);
        check_Registration_State_NoAllocation(operator, operatorSet, strategies);
        AllocateParams memory allocateParams = _genAllocation_AllAvailable(operator, operatorSet, strategies);
        operator.modifyAllocations(allocateParams);
        check_IncrAlloc_State_Slashable(operator, allocateParams);
        _rollBlocksForCompleteAllocation(operator, operatorSet, strategies);

        SlashingParams memory slashParams = _genSlashing_Half(operator, operatorSet);
        (uint slashId,) = avs.slashOperator(slashParams);
        check_Base_Slashing_State(operator, allocateParams, slashParams, slashId);
    }

    /// @dev Queues all of the staker's beacon chain ETH deposit shares in one withdrawal.
    function _queueAllBeacon(User staker, User operator) internal returns (Withdrawal[] memory withdrawals) {
        IStrategy[] memory strategies = beaconChainETHStrategy.toArray();
        uint[] memory depositShares = _getStakerDepositShares(staker, strategies);
        uint[] memory withdrawableShares = _getStakerWithdrawableShares(staker, strategies);
        withdrawals = staker.queueWithdrawals(strategies, depositShares);
        check_QueuedWithdrawal_State(
            staker, operator, strategies, depositShares, withdrawableShares, withdrawals, _getWithdrawalHashes(withdrawals)
        );
        assertEq(eigenPodManager.podOwnerDepositShares(address(staker)), 0, "all deposit shares should be queued");
    }

    /// @dev Sweeps the disabled pod and checks the recipient receives `expectedWei`.
    function _sweepAndCheck(User staker, uint expectedWei) internal {
        assertEq(address(staker.pod()).balance, expectedWei, "pod should hold the expected ETH");
        address recipient = address(0xBEEF);
        uint recipientBalanceBefore = recipient.balance;
        staker.withdrawDisabledPodETH(recipient);
        assertEq(address(staker.pod()).balance, 0, "pod should be swept");
        assertEq(recipient.balance, recipientBalanceBefore + expectedWei, "recipient should receive the full pod balance");
    }

    function _podAndQueuedBeaconWei(User staker) internal view returns (uint podBalanceWei, uint queuedBeaconWei) {
        (Withdrawal[] memory withdrawals, uint[][] memory shares) = delegationManager.getQueuedWithdrawals(address(staker));

        for (uint i; i < withdrawals.length; ++i) {
            for (uint j; j < withdrawals[i].strategies.length; ++j) {
                if (withdrawals[i].strategies[j] == beaconChainETHStrategy) queuedBeaconWei += shares[i][j];
            }
        }

        IEigenPodTypes.Checkpoint memory checkpoint = staker.pod().currentCheckpoint();
        int podBalanceGwei = int(uint(staker.pod().withdrawableRestakedExecutionLayerGwei())) + int(uint(checkpoint.prevBeaconBalanceGwei))
            + int(checkpoint.balanceDeltasGwei);
        podBalanceWei = podBalanceGwei <= 0 ? 0 : uint(podBalanceGwei) * GWEI_TO_WEI;
    }

    function _asArray(uint40 validator) internal pure returns (uint40[] memory array) {
        array = new uint40[](1);
        array[0] = validator;
    }

    function _checkpointPod(User staker) internal {
        staker.startCheckpoint();
        staker.completeCheckpoint();
    }
}
