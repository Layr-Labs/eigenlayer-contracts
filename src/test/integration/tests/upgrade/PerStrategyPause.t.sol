// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.27;

import "src/test/integration/UpgradeTest.t.sol";

/// @notice Mainnet-fork upgrade tests for the per-strategy pause in the AllocationManager
/// The release sets flag 3 (ALLOCATION | SLASHING) on the beacon-chain ETH strategy, from the executor
/// multisig in the same batch as the upgrade, so no AVS can slash or gain allocated beacon ETH.
/// `_upgradeEigenLayerContracts` only upgrades implementations; tests apply the pause explicitly.
contract Integration_Upgrade_PerStrategyPause_Base is UpgradeTest {
    using ArrayLib for *;

    /// @dev Global pause bits of the AllocationManager (see AllocationManagerStorage).
    uint8 constant PAUSED_MODIFY_ALLOCATIONS = 0;
    uint8 constant PAUSED_OPERATOR_SLASHING = 1;

    /// @dev Per-strategy pause flags.
    uint8 constant FLAG_NONE = 0;
    uint8 constant FLAG_ALLOCATION = 1;
    uint8 constant FLAG_SLASHING = 2;
    uint8 constant FLAG_ALL = 3;

    /// @dev Number of raw AllocationManager proxy storage slots compared across the upgrade.
    uint constant STORAGE_SLOTS_TO_COMPARE = 202; // slots 0..201: full layout through ReentrancyGuard `_status`

    IStrategy constant BEACON = IStrategy(0xbeaC0eeEeeeeEEeEeEEEEeeEEeEeeeEeeEEBEaC0);

    User staker;
    User operator;
    AVS preAvs;
    OperatorSet preSet; // created and allocated to on the OLD contracts
    AllocateParams preAllocation;

    IStrategy lst;
    IStrategy[] strategies; // [BEACON, lst]
    uint[] initTokenBalances;

    address mainnetPauser;
    address mainnetUnpauser;

    /// @dev Pinned to recent mainnet state for this test only. The shared framework pin stays older
    /// because other upgrade tests depend on pre-upgrade state that is already live at this block.
    uint constant PER_STRATEGY_PAUSE_FORK_BLOCK = 26_203_000;

    function setUp() public virtual override {
        mainnetForkBlock = PER_STRATEGY_PAUSE_FORK_BLOCK;
        super.setUp();
    }

    /// Pre-upgrade setup (old mainnet contracts, so no checks):
    /// 1. Create a staker holding beacon-chain ETH and one LST, an operator, and an AVS
    /// 2. Operator sets its allocation delay
    /// 3. Staker deposits and delegates to the operator
    /// 4. AVS creates an operator set with [beacon, LST]; operator registers
    /// 5. Operator allocates half its magnitude in each strategy; allocation completes
    function _init() internal virtual override {
        lst = lstStrats[0];
        strategies.push(BEACON);
        strategies.push(lst);

        // 1. Create entities
        (staker, initTokenBalances) = _newStaker(strategies);
        operator = _newRandomOperator_NoAssets();
        (preAvs,) = _newRandomAVS_v1CreateSet();

        // 2. Set the allocation delay
        operator.setAllocationDelay(ALLOCATION_CONFIGURATION_DELAY);
        rollForward({blocks: ALLOCATION_CONFIGURATION_DELAY + 1});

        // 3. Deposit and delegate
        staker.depositIntoEigenlayer(strategies, initTokenBalances);
        staker.delegateTo(operator);

        // 4. Create a pre-upgrade operator set and register
        preSet = preAvs.createOperatorSet_v1(strategies);
        operator.registerForOperatorSet(preSet);

        // 5. Allocate half of each strategy and complete the allocation
        preAllocation = _genAllocation_HalfAvailable(operator, preSet, strategies);
        operator.modifyAllocations(preAllocation);
        _rollBlocksForCompleteAllocation(operator, preSet, strategies);

        // Real pauser and unpauser from the deployed mainnet PauserRegistry
        mainnetPauser = pauserMultisig;
        mainnetUnpauser = eigenLayerPauserReg.unpauser();
        assertTrue(eigenLayerPauserReg.isPauser(mainnetPauser), "pauserMultisig should be a pauser on mainnet");
        assertTrue(mainnetUnpauser != address(0), "unpauser should be set on mainnet");
    }

    /// -----------------------------------------------------------------------
    /// Helpers
    /// -----------------------------------------------------------------------

    function _pauseStrategy(IStrategy strategy, uint8 flag) internal {
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit IAllocationManagerEvents.StrategyPauseStatusSet(mainnetPauser, strategy, flag);
        cheats.prank(mainnetPauser);
        allocationManager.pause(strategy, flag);
    }

    function _unpauseStrategy(IStrategy strategy, uint8 flag) internal {
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit IAllocationManagerEvents.StrategyPauseStatusSet(mainnetUnpauser, strategy, flag);
        cheats.prank(mainnetUnpauser);
        allocationManager.unpause(strategy, flag);
    }

    function _assertStrategyPaused(IStrategy strategy, bool allocation, bool slashing, string memory err) internal view {
        assertEq(
            allocationManager.paused(strategy, IAllocationManagerTypes.PauseAction.ALLOCATION),
            allocation,
            string.concat(err, ": allocation")
        );
        assertEq(
            allocationManager.paused(strategy, IAllocationManagerTypes.PauseAction.SLASHING), slashing, string.concat(err, ": slashing")
        );
    }

    /// @dev Creates a post-upgrade operator set (with the AVS as slasher) and registers the operator.
    function _newPostUpgradeSet(IStrategy[] memory setStrategies) internal returns (AVS avs, OperatorSet memory operatorSet) {
        (avs,) = _newRandomAVS();
        operatorSet = avs.createOperatorSet(setStrategies);
        operator.registerForOperatorSet(operatorSet);
        check_Registration_State_NoAllocation(operator, operatorSet, allStrats);
    }

    /// @dev Builds slashing params for [beacon, lst], sorted ascending.
    function _slashBoth(OperatorSet memory operatorSet, uint wad) internal returns (SlashingParams memory params) {
        params.operator = address(operator);
        params.operatorSetId = operatorSet.id;
        params.description = "per-strategy-pause";
        params.strategies = strategies.sort();
        params.wadsToSlash = new uint[](2);
        params.wadsToSlash[0] = wad;
        params.wadsToSlash[1] = wad;
    }

    /// @dev Allocation params that allocate all of the operator's currently allocatable magnitude.
    function _genAllocation_AllAllocatable(OperatorSet memory operatorSet, IStrategy[] memory strats)
        internal
        view
        returns (AllocateParams memory params)
    {
        params.operatorSet = operatorSet;
        params.strategies = strats;
        params.newMagnitudes = new uint64[](strats.length);
        for (uint i; i < strats.length; ++i) {
            params.newMagnitudes[i] = allocationManager.getAllocatableMagnitude(address(operator), strats[i]);
        }
    }

    function _indexOf(IStrategy[] memory arr, IStrategy s) internal pure returns (uint) {
        for (uint i; i < arr.length; ++i) {
            if (arr[i] == s) return i;
        }
        revert("_indexOf: not found");
    }

    function _countSkippedEvents(Vm.Log[] memory logs) internal view returns (uint count) {
        for (uint i; i < logs.length; ++i) {
            if (
                logs[i].emitter == address(allocationManager) && logs[i].topics.length > 0
                    && logs[i].topics[0] == IAllocationManagerEvents.StrategySlashingSkipped.selector
            ) ++count;
        }
    }
}

contract Integration_Upgrade_PerStrategyPause is Integration_Upgrade_PerStrategyPause_Base {
    using ArrayLib for *;

    struct StrategyState {
        uint64 maxMagnitude;
        uint64 encumberedMagnitude;
        uint64 allocatableMagnitude;
        Allocation allocation;
        uint operatorShares;
    }

    function _captureStrategyState(IStrategy strategy) internal view returns (StrategyState memory s) {
        s.maxMagnitude = allocationManager.getMaxMagnitude(address(operator), strategy);
        s.encumberedMagnitude = allocationManager.getEncumberedMagnitude(address(operator), strategy);
        s.allocatableMagnitude = allocationManager.getAllocatableMagnitude(address(operator), strategy);
        s.allocation = allocationManager.getAllocation(address(operator), preSet, strategy);
        s.operatorShares = delegationManager.operatorShares(address(operator), strategy);
    }

    function _assertStrategyStateEq(StrategyState memory a, StrategyState memory b, string memory err) internal {
        assertEq(a.maxMagnitude, b.maxMagnitude, string.concat(err, ": maxMagnitude"));
        assertEq(a.encumberedMagnitude, b.encumberedMagnitude, string.concat(err, ": encumberedMagnitude"));
        assertEq(a.allocatableMagnitude, b.allocatableMagnitude, string.concat(err, ": allocatableMagnitude"));
        assertEq(a.allocation.currentMagnitude, b.allocation.currentMagnitude, string.concat(err, ": currentMagnitude"));
        assertEq(a.allocation.pendingDiff, b.allocation.pendingDiff, string.concat(err, ": pendingDiff"));
        assertEq(a.allocation.effectBlock, b.allocation.effectBlock, string.concat(err, ": effectBlock"));
        assertEq(a.operatorShares, b.operatorShares, string.concat(err, ": operatorShares"));
    }

    /// 1. Upgrading the implementation preserves state, and every strategy starts unpaused
    function testFuzz_upgrade_preservesState_noStrategyPaused(uint24 _r) public rand(_r) {
        // Snapshot pre-upgrade state
        StrategyState memory beaconBefore = _captureStrategyState(BEACON);
        StrategyState memory lstBefore = _captureStrategyState(lst);
        IStrategy[] memory setStratsBefore = allocationManager.getStrategiesInOperatorSet(preSet);
        uint memberCountBefore = allocationManager.getMemberCount(preSet);
        uint setCountBefore = allocationManager.getOperatorSetCount(address(preAvs));
        uint globalPausedBefore = allocationManager.paused();

        bytes32[] memory slotsBefore = new bytes32[](STORAGE_SLOTS_TO_COMPARE);
        for (uint i; i < STORAGE_SLOTS_TO_COMPARE; ++i) {
            slotsBefore[i] = cheats.load(address(allocationManager), bytes32(i));
        }

        // 1. Upgrade
        _upgradeEigenLayerContracts();

        // Raw proxy storage (slots 0..199) is untouched by the upgrade
        for (uint i; i < STORAGE_SLOTS_TO_COMPARE; ++i) {
            assertEq(cheats.load(address(allocationManager), bytes32(i)), slotsBefore[i], "raw storage slot changed across upgrade");
        }

        // Allocations, magnitudes, shares, and operator sets are unchanged
        _assertStrategyStateEq(beaconBefore, _captureStrategyState(BEACON), "beacon state changed");
        _assertStrategyStateEq(lstBefore, _captureStrategyState(lst), "lst state changed");
        assertGt(beaconBefore.allocation.currentMagnitude, 0, "pre-upgrade beacon allocation should exist");
        assertGt(lstBefore.allocation.currentMagnitude, 0, "pre-upgrade lst allocation should exist");

        IStrategy[] memory setStratsAfter = allocationManager.getStrategiesInOperatorSet(preSet);
        assertEq(setStratsAfter.length, setStratsBefore.length, "operator set strategies length changed");
        for (uint i; i < setStratsAfter.length; ++i) {
            assertEq(address(setStratsAfter[i]), address(setStratsBefore[i]), "operator set strategy changed");
        }
        assertEq(allocationManager.getMemberCount(preSet), memberCountBefore, "member count changed");
        assertEq(allocationManager.getOperatorSetCount(address(preAvs)), setCountBefore, "operator set count changed");
        assertTrue(allocationManager.isMemberOfOperatorSet(address(operator), preSet), "operator should still be a member");
        assertEq(allocationManager.paused(), globalPausedBefore, "global pause bitmap changed");

        // Every strategy reports both actions unpaused
        for (uint i; i < allStrats.length; ++i) {
            _assertStrategyPaused(allStrats[i], false, false, "strategy should start unpaused");
        }
        _assertStrategyPaused(BEACON, false, false, "beacon should start unpaused");
        _assertStrategyPaused(eigenStrategy, false, false, "EIGEN strategy should start unpaused");
    }

    /// 1b. As in the release batch, the executor multisig pauses beacon (flag 3) right after the upgrade.
    /// The executor must be a pauser in the mainnet PauserRegistry for the batch not to revert.
    function testFuzz_upgrade_executorPausesBeacon(uint24 _r) public rand(_r) {
        uint globalPausedBefore = allocationManager.paused();
        _upgradeEigenLayerContracts();

        assertTrue(eigenLayerPauserReg.isPauser(executorMultisig), "executorMultisig should be a pauser on mainnet");
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit IAllocationManagerEvents.StrategyPauseStatusSet(executorMultisig, BEACON, FLAG_ALL);
        cheats.prank(executorMultisig);
        allocationManager.pause(BEACON, FLAG_ALL);

        _assertStrategyPaused(BEACON, true, true, "beacon should be paused");
        _assertStrategyPaused(lst, false, false, "lst should be unaffected");
        _assertStrategyPaused(eigenStrategy, false, false, "EIGEN strategy should be unaffected");
        assertEq(allocationManager.paused(), globalPausedBefore, "per-strategy pause should not touch global bitmap");
    }

    /// 2. Pause beacon (flag 3): beacon can be added to sets but not allocated to; LST allocation still works
    function testFuzz_upgrade_pauseBeacon_allocationBlocked(uint24 _r) public rand(_r) {
        // 1. Upgrade
        _upgradeEigenLayerContracts();

        // 2. Real pauser pauses beacon allocation and slashing
        uint globalPausedBefore = allocationManager.paused();
        _pauseStrategy(BEACON, FLAG_ALL);
        _assertStrategyPaused(BEACON, true, true, "beacon should be paused");
        _assertStrategyPaused(lst, false, false, "lst should be unaffected");
        assertEq(allocationManager.paused(), globalPausedBefore, "per-strategy pause should not touch global bitmap");

        // 3. AVS creates an LST set, then adds the beacon strategy to it
        (AVS avs, OperatorSet memory operatorSet) = _newPostUpgradeSet(lst.toArray());
        avs.addStrategiesToOperatorSet(operatorSet.id, BEACON.toArray());
        IStrategy[] memory setStrats = allocationManager.getStrategiesInOperatorSet(operatorSet);
        assertEq(setStrats.length, 2, "beacon should be added to the operator set");
        assertEq(address(setStrats[1]), address(BEACON), "beacon should be in the operator set");

        // 4. Allocation increase to beacon reverts
        AllocateParams memory beaconAlloc = _genAllocation_AllAllocatable(operatorSet, BEACON.toArray());
        assertGt(beaconAlloc.newMagnitudes[0], 0, "operator should have beacon magnitude available");
        cheats.expectRevert(IAllocationManagerErrors.StrategyAllocationsPaused.selector);
        operator.modifyAllocations(beaconAlloc);

        // 5. A batched [lst, beacon] increase also reverts as a whole
        AllocateParams memory bothAlloc = _genAllocation_AllAllocatable(operatorSet, setStrats);
        cheats.expectRevert(IAllocationManagerErrors.StrategyAllocationsPaused.selector);
        operator.modifyAllocations(bothAlloc);

        // 6. Allocation increase to the LST still works
        AllocateParams memory lstAlloc = _genAllocation_AllAllocatable(operatorSet, lst.toArray());
        operator.modifyAllocations(lstAlloc);
        check_IncrAlloc_State_Slashable(operator, lstAlloc);
        assertEq(
            allocationManager.getAllocation(address(operator), operatorSet, BEACON).currentMagnitude, 0, "no beacon magnitude allocated"
        );
    }

    /// 3. Allocation made before the pause: slashing skips beacon, slashes the LST; beacon deallocation still works
    function testFuzz_upgrade_allocate_pause_slash_deallocate(uint24 _r) public rand(_r) {
        // 1. Upgrade
        _upgradeEigenLayerContracts();

        // 2. New operator set with [beacon, lst]; allocate all remaining magnitude before the pause
        (t3Avs, t3Set) = _newPostUpgradeSet(strategies);
        AllocateParams memory alloc = AllocateParams({operatorSet: t3Set, strategies: strategies, newMagnitudes: new uint64[](2)});
        for (uint i; i < alloc.strategies.length; ++i) {
            alloc.newMagnitudes[i] = allocationManager.getAllocatableMagnitude(address(operator), alloc.strategies[i]);
        }
        operator.modifyAllocations(alloc);
        check_IncrAlloc_State_Slashable(operator, alloc);
        _rollBlocksForCompleteAllocation(operator, t3Set, strategies);

        // Pre-upgrade set also becomes slashable by its AVS after migrating its slasher
        allocationManager.migrateSlashers(preSet.toArray());

        // 3. Pause beacon
        _pauseStrategy(BEACON, FLAG_ALL);

        // 4. Slash [beacon, lst] by 50%: beacon is skipped, LST is slashed
        _slashPausedBeacon_newSet();

        // 5. The pre-upgrade allocation is protected too
        _slashPausedBeacon_preUpgradeSet();

        // 6. Deallocating beacon still works while paused
        uint64 encBefore = allocationManager.getEncumberedMagnitude(address(operator), BEACON);
        uint64 curBefore = allocationManager.getAllocation(address(operator), t3Set, BEACON).currentMagnitude;
        AllocateParams memory dealloc = _genDeallocation_Full(operator, t3Set, BEACON.toArray());
        operator.modifyAllocations(dealloc);
        check_DecrAlloc_State_Slashable(operator, dealloc);
        _rollForward_DeallocationDelay();
        assertEq(allocationManager.getAllocation(address(operator), t3Set, BEACON).currentMagnitude, 0, "beacon deallocated");
        assertEq(allocationManager.getEncumberedMagnitude(address(operator), BEACON), encBefore - curBefore, "beacon encumbered freed");
    }

    AVS t3Avs;
    OperatorSet t3Set;

    function _slashPausedBeacon_newSet() internal {
        uint64 beaconMaxBefore = allocationManager.getMaxMagnitude(address(operator), BEACON);
        uint64 beaconEncBefore = allocationManager.getEncumberedMagnitude(address(operator), BEACON);
        uint64 beaconCurBefore = allocationManager.getAllocation(address(operator), t3Set, BEACON).currentMagnitude;
        uint64 lstMaxBefore = allocationManager.getMaxMagnitude(address(operator), lst);
        uint64 lstCurBefore = allocationManager.getAllocation(address(operator), t3Set, lst).currentMagnitude;
        uint beaconSharesBefore = delegationManager.operatorShares(address(operator), BEACON);
        uint lstSharesBefore = delegationManager.operatorShares(address(operator), lst);
        assertGt(beaconCurBefore, 0, "beacon allocation should exist before pause");
        assertGt(beaconSharesBefore, 0, "operator should have beacon shares");

        SlashingParams memory slashParams = _slashBoth(t3Set, 0.5e18);
        uint bIdx = _indexOf(slashParams.strategies, BEACON);
        uint lIdx = _indexOf(slashParams.strategies, lst);

        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit IAllocationManagerEvents.StrategySlashingSkipped(address(operator), t3Set, BEACON);
        (, uint[] memory sharesSlashed) = t3Avs.slashOperator(slashParams);

        assertEq(sharesSlashed[bIdx], 0, "no beacon shares slashed");
        assertGt(sharesSlashed[lIdx], 0, "lst shares slashed");
        assertEq(allocationManager.getMaxMagnitude(address(operator), BEACON), beaconMaxBefore, "beacon maxMagnitude unchanged");
        assertEq(allocationManager.getEncumberedMagnitude(address(operator), BEACON), beaconEncBefore, "beacon encumbered unchanged");
        assertEq(
            allocationManager.getAllocation(address(operator), t3Set, BEACON).currentMagnitude,
            beaconCurBefore,
            "beacon allocation unchanged"
        );
        assertEq(delegationManager.operatorShares(address(operator), BEACON), beaconSharesBefore, "beacon operator shares unchanged");
        assertEq(
            allocationManager.getAllocation(address(operator), t3Set, lst).currentMagnitude,
            lstCurBefore - (lstCurBefore + 1) / 2,
            "lst allocation halved (rounded up)"
        );
        assertLt(allocationManager.getMaxMagnitude(address(operator), lst), lstMaxBefore, "lst maxMagnitude reduced");
        assertEq(
            delegationManager.operatorShares(address(operator), lst), lstSharesBefore - sharesSlashed[lIdx], "lst operator shares reduced"
        );
    }

    function _slashPausedBeacon_preUpgradeSet() internal {
        uint64 beaconMaxBefore = allocationManager.getMaxMagnitude(address(operator), BEACON);
        uint64 preBeaconCur = allocationManager.getAllocation(address(operator), preSet, BEACON).currentMagnitude;
        assertGt(preBeaconCur, 0, "pre-upgrade beacon allocation should exist");

        SlashingParams memory slashParams = _slashBoth(preSet, 1e18);
        uint bIdx = _indexOf(slashParams.strategies, BEACON);
        uint lIdx = _indexOf(slashParams.strategies, lst);

        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit IAllocationManagerEvents.StrategySlashingSkipped(address(operator), preSet, BEACON);
        (, uint[] memory sharesSlashed) = preAvs.slashOperator(slashParams);

        assertEq(sharesSlashed[bIdx], 0, "no beacon shares slashed from pre-upgrade set");
        assertGt(sharesSlashed[lIdx], 0, "lst shares slashed from pre-upgrade set");
        assertEq(
            allocationManager.getAllocation(address(operator), preSet, BEACON).currentMagnitude,
            preBeaconCur,
            "pre-upgrade beacon unchanged"
        );
        assertEq(allocationManager.getAllocation(address(operator), preSet, lst).currentMagnitude, 0, "pre-upgrade lst fully slashed");
        assertEq(allocationManager.getMaxMagnitude(address(operator), BEACON), beaconMaxBefore, "beacon maxMagnitude still unchanged");
    }

    /// 4. Unpause by the real unpauser restores allocation, then slashing
    function testFuzz_upgrade_pause_unpause_restores(uint24 _r) public rand(_r) {
        // 1. Upgrade, then pause beacon
        _upgradeEigenLayerContracts();
        _pauseStrategy(BEACON, FLAG_ALL);

        // 2. New set with [beacon, lst]; beacon allocation blocked
        (AVS avs, OperatorSet memory operatorSet) = _newPostUpgradeSet(strategies);
        AllocateParams memory beaconAlloc = AllocateParams({
            operatorSet: operatorSet,
            strategies: BEACON.toArray(),
            newMagnitudes: allocationManager.getAllocatableMagnitude(address(operator), BEACON).toArrayU64()
        });
        cheats.expectRevert(IAllocationManagerErrors.StrategyAllocationsPaused.selector);
        operator.modifyAllocations(beaconAlloc);

        // 3. Unpauser clears ALLOCATION only; slashing stays paused
        _unpauseStrategy(BEACON, FLAG_SLASHING);
        _assertStrategyPaused(BEACON, false, true, "only slashing should remain paused");

        // 4. Beacon allocation now works
        operator.modifyAllocations(beaconAlloc);
        check_IncrAlloc_State_Slashable(operator, beaconAlloc);
        AllocateParams memory lstAlloc = AllocateParams({
            operatorSet: operatorSet,
            strategies: lst.toArray(),
            newMagnitudes: allocationManager.getAllocatableMagnitude(address(operator), lst).toArrayU64()
        });
        operator.modifyAllocations(lstAlloc);
        check_IncrAlloc_State_Slashable(operator, lstAlloc);
        _rollBlocksForCompleteAllocation(operator, operatorSet, strategies);

        // 5. Slashing still skips beacon
        uint64 beaconMaxBefore = allocationManager.getMaxMagnitude(address(operator), BEACON);
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit IAllocationManagerEvents.StrategySlashingSkipped(address(operator), operatorSet, BEACON);
        avs.slashOperator(_slashBoth(operatorSet, 0.1e18));
        assertEq(allocationManager.getMaxMagnitude(address(operator), BEACON), beaconMaxBefore, "beacon still not slashed");

        // 6. Unpauser clears SLASHING; beacon is slashed again
        _unpauseStrategy(BEACON, FLAG_NONE);
        _assertStrategyPaused(BEACON, false, false, "beacon fully unpaused");

        uint beaconSharesBefore = delegationManager.operatorShares(address(operator), BEACON);
        SlashingParams memory slashParams = _slashBoth(operatorSet, 0.1e18);
        uint bIdx = _indexOf(slashParams.strategies, BEACON);
        cheats.recordLogs();
        (, uint[] memory sharesSlashed) = avs.slashOperator(slashParams);
        assertEq(_countSkippedEvents(cheats.getRecordedLogs()), 0, "no StrategySlashingSkipped after unpause");
        assertGt(sharesSlashed[bIdx], 0, "beacon shares slashed after unpause");
        assertLt(allocationManager.getMaxMagnitude(address(operator), BEACON), beaconMaxBefore, "beacon maxMagnitude reduced");
        assertEq(
            delegationManager.operatorShares(address(operator), BEACON),
            beaconSharesBefore - sharesSlashed[bIdx],
            "beacon operator shares reduced"
        );
    }

    /// 5a. Access control and set-only / clear-only semantics
    function testFuzz_upgrade_pauseAccessControl(uint24 _r) public rand(_r) {
        _upgradeEigenLayerContracts();

        // Non-pausers cannot pause
        address[3] memory nonPausers = [address(operator), address(preAvs), address(0xdead)];
        for (uint i; i < nonPausers.length; ++i) {
            assertFalse(eigenLayerPauserReg.isPauser(nonPausers[i]), "test address should not be a pauser");
            cheats.prank(nonPausers[i]);
            cheats.expectRevert(IPausable.OnlyPauser.selector);
            allocationManager.pause(BEACON, FLAG_ALL);
        }

        // Non-unpausers (including the pauser, if distinct) cannot unpause
        _pauseStrategy(BEACON, FLAG_ALL);
        if (mainnetPauser != mainnetUnpauser) {
            cheats.prank(mainnetPauser);
            cheats.expectRevert(IPausable.OnlyUnpauser.selector);
            allocationManager.unpause(BEACON, FLAG_NONE);
        }
        cheats.prank(address(operator));
        cheats.expectRevert(IPausable.OnlyUnpauser.selector);
        allocationManager.unpause(BEACON, FLAG_NONE);

        // Pauser cannot clear bits via pause()
        for (uint8 f; f < FLAG_ALL; ++f) {
            cheats.prank(mainnetPauser);
            cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
            allocationManager.pause(BEACON, f);
        }
        // Pauser cannot set bits beyond the two defined actions
        cheats.prank(mainnetPauser);
        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.pause(lst, 4);
        cheats.prank(mainnetPauser);
        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.pause(lst, 7);
        _assertStrategyPaused(BEACON, true, true, "beacon should remain fully paused");

        // Pauser can add bits incrementally; re-pausing the same flag is a no-op that succeeds
        _pauseStrategy(lst, FLAG_SLASHING);
        _assertStrategyPaused(lst, false, true, "lst slashing paused");
        _pauseStrategy(lst, FLAG_SLASHING);
        _pauseStrategy(lst, FLAG_ALL);
        _assertStrategyPaused(lst, true, true, "lst fully paused");

        // Unpauser cannot set bits via unpause()
        _unpauseStrategy(lst, FLAG_ALLOCATION);
        cheats.prank(mainnetUnpauser);
        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.unpause(lst, FLAG_ALL);
        cheats.prank(mainnetUnpauser);
        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.unpause(lst, FLAG_SLASHING);
        _assertStrategyPaused(lst, true, false, "lst allocation-only paused");
    }

    /// 5b. Global pause still takes precedence and is independent of per-strategy flags
    function testFuzz_upgrade_globalPausePrecedence(uint24 _r) public rand(_r) {
        _upgradeEigenLayerContracts();

        (AVS avs, OperatorSet memory operatorSet) = _newPostUpgradeSet(strategies);
        AllocateParams memory lstAlloc = AllocateParams({
            operatorSet: operatorSet,
            strategies: lst.toArray(),
            newMagnitudes: allocationManager.getAllocatableMagnitude(address(operator), lst).toArrayU64()
        });
        operator.modifyAllocations(lstAlloc);
        check_IncrAlloc_State_Slashable(operator, lstAlloc);
        _rollBlocksForCompleteAllocation(operator, operatorSet, strategies);

        _pauseStrategy(BEACON, FLAG_ALL);
        uint globalBefore = allocationManager.paused();
        assertFalse(allocationManager.paused(PAUSED_MODIFY_ALLOCATIONS), "global allocations should be unpaused on mainnet");
        assertFalse(allocationManager.paused(PAUSED_OPERATOR_SLASHING), "global slashing should be unpaused on mainnet");

        // Global allocation pause blocks allocations to unpaused strategies
        cheats.prank(mainnetPauser);
        allocationManager.pause(globalBefore | (uint(1) << PAUSED_MODIFY_ALLOCATIONS));
        lstAlloc.newMagnitudes[0] = 0;
        cheats.expectRevert(IPausable.CurrentlyPaused.selector);
        operator.modifyAllocations(lstAlloc);
        _assertStrategyPaused(lst, false, false, "global pause does not set per-strategy flags");

        // Global slashing pause blocks slashing of unpaused strategies (and the whole call)
        cheats.prank(mainnetPauser);
        allocationManager.pause(globalBefore | (uint(1) << PAUSED_MODIFY_ALLOCATIONS) | (uint(1) << PAUSED_OPERATOR_SLASHING));
        SlashingParams memory lstSlash = _genSlashing_SingleStrategy(operator, operatorSet, lst);
        cheats.expectRevert(IPausable.CurrentlyPaused.selector);
        avs.slashOperator(lstSlash);
        SlashingParams memory beaconSlash = _genSlashing_SingleStrategy(operator, operatorSet, BEACON);
        cheats.expectRevert(IPausable.CurrentlyPaused.selector);
        avs.slashOperator(beaconSlash);

        // Global unpause restores; per-strategy flags are untouched by global pause/unpause
        cheats.prank(mainnetUnpauser);
        allocationManager.unpause(globalBefore);
        assertEq(allocationManager.paused(), globalBefore, "global bitmap restored");
        _assertStrategyPaused(BEACON, true, true, "beacon flags survive global pause/unpause");

        lstSlash.wadsToSlash[0] = 0.25e18;
        (, uint[] memory sharesSlashed) = avs.slashOperator(lstSlash);
        assertGt(sharesSlashed[0], 0, "lst slashable again after global unpause");
    }
}
