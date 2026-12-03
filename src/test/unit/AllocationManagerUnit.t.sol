// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.27;

import "src/test/harnesses/AllocationManagerHarness.sol";
import "src/contracts/core/AllocationManagerView.sol";
import "src/test/utils/EigenLayerUnitTestSetup.sol";
import "src/test/mocks/MockAVSRegistrar.sol";

contract AllocationManagerUnitTests is EigenLayerUnitTestSetup, IAllocationManagerErrors, IAllocationManagerEvents {
    using StdStyle for *;
    using ArrayLib for *;

    /// -----------------------------------------------------------------------
    /// Constants
    /// -----------------------------------------------------------------------

    address internal constant DEFAULT_BURN_ADDRESS = 0x00000000000000000000000000000000000E16E4;

    /// NOTE: Raising these values directly increases cpu time for tests.
    uint internal constant FUZZ_MAX_ALLOCATIONS = 8;
    uint internal constant FUZZ_MAX_STRATS = 8;
    uint internal constant FUZZ_MAX_OP_SETS = 8;

    uint8 internal constant PAUSED_MODIFY_ALLOCATIONS = 0;
    uint8 internal constant PAUSED_OPERATOR_SLASHING = 1;
    uint8 internal constant PAUSED_OPERATOR_SET_REGISTRATION_AND_DEREGISTRATION = 2;

    uint32 constant ASSUMED_BLOCK_TIME = 12 seconds;
    uint32 constant DEALLOCATION_DELAY = 14 days / ASSUMED_BLOCK_TIME;
    uint32 constant ALLOCATION_CONFIGURATION_DELAY = 17.5 days / ASSUMED_BLOCK_TIME;
    uint32 constant DEFAULT_OPERATOR_ALLOCATION_DELAY = 1 days / ASSUMED_BLOCK_TIME;

    uint constant DEFAULT_OPERATOR_SHARES = 1e18;

    /// -----------------------------------------------------------------------
    /// Mocks
    /// -----------------------------------------------------------------------

    IAllocationManager allocationManager;
    ERC20PresetFixedSupply tokenMock;
    StrategyBase strategyMock;

    /// -----------------------------------------------------------------------
    /// Defaults
    /// -----------------------------------------------------------------------

    OperatorSet defaultOperatorSet;
    IStrategy[] defaultStrategies;
    address defaultOperator = address(this);
    address defaultAVS = address(new MockAVSRegistrar());
    IStrategy eigenStrategy;

    /// -----------------------------------------------------------------------
    /// Internal Storage Helpers
    /// -----------------------------------------------------------------------
    mapping(IStrategy => uint64) _encumberedMagnitudes;

    /// -----------------------------------------------------------------------
    /// Setup
    /// -----------------------------------------------------------------------

    function setUp() public virtual override {
        EigenLayerUnitTestSetup.setUp();
        eigenStrategy = IStrategy(cheats.randomAddress());
        _initializeAllocationManager(pauserRegistry, 0);
        tokenMock = new ERC20PresetFixedSupply("Mock Token", "MOCK", type(uint).max, address(this));
        strategyMock = StrategyBase(
            address(
                new TransparentUpgradeableProxy(
                    address(new StrategyBase(IStrategyManager(address(strategyManagerMock)), pauserRegistry)),
                    address(eigenLayerProxyAdmin),
                    abi.encodeWithSelector(StrategyBase.initialize.selector, tokenMock)
                )
            )
        );
        defaultStrategies = strategyMock.toArray();
        defaultOperatorSet = OperatorSet(defaultAVS, 0);

        cheats.prank(defaultAVS);
        allocationManager.updateAVSMetadataURI(defaultAVS, "https://example.com");

        _createOperatorSet(defaultOperatorSet, defaultStrategies);
        _registerOperator(defaultOperator);
        _setAllocationDelay(defaultOperator, DEFAULT_OPERATOR_ALLOCATION_DELAY);
        _registerForOperatorSet(defaultOperator, defaultOperatorSet);
        _grantDelegatedStake(defaultOperator, defaultOperatorSet, DEFAULT_OPERATOR_SHARES);
    }

    /// -----------------------------------------------------------------------
    /// Internal Helpers
    /// -----------------------------------------------------------------------

    function _initializeAllocationManager(IPauserRegistry _pauserRegistry, uint _initialPausedStatus)
        internal
        returns (IAllocationManager)
    {
        IAllocationManagerView allocationManagerView = new AllocationManagerView(
            IDelegationManager(address(delegationManagerMock)), eigenStrategy, DEALLOCATION_DELAY, ALLOCATION_CONFIGURATION_DELAY
        );
        return allocationManager = IAllocationManager(
            address(
                new TransparentUpgradeableProxy(
                    address(
                        new AllocationManagerHarness(
                            allocationManagerView,
                            IDelegationManager(address(delegationManagerMock)),
                            eigenStrategy,
                            _pauserRegistry,
                            IPermissionController(address(permissionController)),
                            DEALLOCATION_DELAY,
                            ALLOCATION_CONFIGURATION_DELAY
                        )
                    ),
                    address(eigenLayerProxyAdmin),
                    abi.encodeWithSelector(AllocationManager.initialize.selector, _initialPausedStatus)
                )
            )
        );
    }

    function _registerOperator(address operator) internal {
        delegationManagerMock.setIsOperator(operator, true);
    }

    function _setAllocationDelay(address operator, uint32 delay) internal {
        cheats.prank(operator);
        allocationManager.setAllocationDelay(operator, delay);
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);
    }

    function _createOperatorSet(OperatorSet memory operatorSet, IStrategy[] memory strategies) internal returns (OperatorSet memory) {
        cheats.prank(operatorSet.avs);
        allocationManager.createOperatorSets(
            operatorSet.avs, CreateSetParamsV2({operatorSetId: operatorSet.id, strategies: strategies, slasher: operatorSet.avs}).toArray()
        );
        return operatorSet;
    }

    function _createOperatorSets(OperatorSet[] memory operatorSets, IStrategy[] memory strategies) internal {
        CreateSetParamsV2[] memory createSetParams = new CreateSetParamsV2[](operatorSets.length);

        for (uint i; i < operatorSets.length; ++i) {
            createSetParams[i] =
                CreateSetParamsV2({operatorSetId: operatorSets[i].id, strategies: strategies, slasher: operatorSets[i].avs});
        }

        cheats.prank(operatorSets[0].avs);
        allocationManager.createOperatorSets(operatorSets[0].avs, createSetParams);
    }

    function _createRedistributingOperatorSet(
        OperatorSet memory operatorSet,
        IStrategy[] memory strategies,
        address redistributionRecipient
    ) internal returns (OperatorSet memory) {
        cheats.prank(operatorSet.avs);
        allocationManager.createRedistributingOperatorSets(
            operatorSet.avs,
            CreateSetParamsV2({operatorSetId: operatorSet.id, strategies: strategies, slasher: operatorSet.avs}).toArray(),
            redistributionRecipient.toArray()
        );
        return operatorSet;
    }

    function _createRedistributingOperatorSets(
        OperatorSet[] memory operatorSets,
        IStrategy[] memory strategies,
        address[] memory redistributionRecipients
    ) internal {
        CreateSetParamsV2[] memory createSetParams = new CreateSetParamsV2[](operatorSets.length);

        for (uint i; i < operatorSets.length; ++i) {
            createSetParams[i] =
                CreateSetParamsV2({operatorSetId: operatorSets[i].id, strategies: strategies, slasher: operatorSets[i].avs});
        }

        cheats.prank(operatorSets[0].avs);
        allocationManager.createRedistributingOperatorSets(operatorSets[0].avs, createSetParams, redistributionRecipients);
    }

    function _registerForOperatorSet(address operator, OperatorSet memory operatorSet) internal {
        cheats.prank(operator);
        allocationManager.registerForOperatorSets(
            operator, RegisterParams({avs: operatorSet.avs, operatorSetIds: operatorSet.id.toArrayU32(), data: ""})
        );
    }

    function _grantDelegatedStake(address operator, OperatorSet memory operatorSet, uint stake) internal {
        IStrategy[] memory strategies = allocationManager.getStrategiesInOperatorSet(operatorSet);
        delegationManagerMock.setOperatorsShares(operator, strategies, stake);
    }

    function _registerForOperatorSets(address operator, OperatorSet[] memory operatorSets) internal {
        cheats.startPrank(operator);
        for (uint i; i < operatorSets.length; ++i) {
            allocationManager.registerForOperatorSets(
                operator, RegisterParams({avs: operatorSets[i].avs, operatorSetIds: operatorSets[i].id.toArrayU32(), data: ""})
            );
        }
        cheats.stopPrank();
    }

    struct Magnitudes {
        uint encumbered;
        uint max;
        uint allocatable;
    }

    /// Get expected post slash storage values
    /// Assumes that:
    /// 1. WAD is max before slash
    /// 2. encumbered is equal to magnitude before slash
    function _getExpectedSlashVals(uint wadToSlash, uint64 magBeforeSlash)
        internal
        pure
        returns (uint wadSlashed, uint64 newCurrentMag, uint64 newMaxMag, uint64 newEncumberedMag)
    {
        return _getExpectedSlashVals(wadToSlash, magBeforeSlash, magBeforeSlash);
    }
    /// Get expected post slash storage values
    /// Assumes that:
    /// 1. WAD is max before slash

    function _getExpectedSlashVals(uint wadToSlash, uint64 magBeforeSlash, uint64 encumberedMagBeforeSlash)
        internal
        pure
        returns (uint wadSlashed, uint64 newCurrentMag, uint64 newMaxMag, uint64 newEncumberedMag)
    {
        // Get slippage to apply to returned values - we basically recreate mulWadRoundUp here
        uint64 slippage = _calculateSlippage(magBeforeSlash, wadToSlash);
        // Get the magnitude to slash - this value is rounded UP in the implementation
        uint64 slashedMag = uint64((uint(magBeforeSlash) * wadToSlash / WAD + slippage));
        wadSlashed = slashedMag;
        newCurrentMag = magBeforeSlash - slashedMag;
        newMaxMag = WAD - slashedMag;
        newEncumberedMag = encumberedMagBeforeSlash - slashedMag;
    }

    /// @dev Returns 0 or 1, depending on the remainder of the division
    function _calculateSlippage(uint64 magnitude, uint wadToSlash) internal pure returns (uint64) {
        return mulmod(magnitude, wadToSlash, WAD) > 0 ? 1 : 0;
    }

    function _checkAllocationStorage(
        address operator,
        OperatorSet memory operatorSet,
        IStrategy strategy,
        Allocation memory expectedAllocation,
        Magnitudes memory expectedMagnitudes
    ) internal view {
        Allocation memory allocation = allocationManager.getAllocation(operator, operatorSet, strategy);

        console.log("\nChecking Allocation Storage:".yellow());
        console.log("   currentMagnitude: %d", allocation.currentMagnitude);
        console.log("   pendingDiff: %d", allocation.pendingDiff);
        console.log("   effectBlock: %d", allocation.effectBlock);

        assertEq(expectedAllocation.currentMagnitude, allocation.currentMagnitude, "currentMagnitude != expected");
        assertEq(expectedAllocation.pendingDiff, allocation.pendingDiff, "pendingDiff != expected");
        assertEq(expectedAllocation.effectBlock, allocation.effectBlock, "effectBlock != expected");

        uint encumberedMagnitude = allocationManager.getEncumberedMagnitude(operator, strategy);
        uint maxMagnitude = allocationManager.getMaxMagnitudes(operator, strategy.toArray())[0];
        uint allocatableMagnitude = allocationManager.getAllocatableMagnitude(operator, strategy);

        console.log("   encumberedMagnitude: %d", encumberedMagnitude);
        console.log("   maxMagnitude: %d", maxMagnitude);
        console.log("   allocatableMagnitude: %d", allocatableMagnitude);

        assertEq(expectedMagnitudes.encumbered, encumberedMagnitude, "encumberedMagnitude != expected");
        assertEq(expectedMagnitudes.max, maxMagnitude, "maxMagnitude != expected");
        assertEq(expectedMagnitudes.allocatable, allocatableMagnitude, "allocatableMagnitude != expected");

        // Check `getMaxMagnitudes` alias for coverage.
        assertEq(expectedMagnitudes.max, allocationManager.getMaxMagnitudes(operator.toArray(), strategy)[0], "maxMagnitude != expected");

        // Check `getAllocations` alias for coverage.
        Allocation memory getAllocations = allocationManager.getAllocations(operator.toArray(), operatorSet, strategy)[0];
        assertEq(expectedAllocation.currentMagnitude, getAllocations.currentMagnitude, "currentMagnitude != expected");
        assertEq(expectedAllocation.pendingDiff, getAllocations.pendingDiff, "pendingDiff != expected");
        assertEq(expectedAllocation.effectBlock, getAllocations.effectBlock, "effectBlock != expected");

        console.log("Success!".green().bold());
    }

    /// @dev Check that the deallocation queue is in ascending order of effectBlocks
    function _checkDeallocationQueueOrder(address operator, IStrategy strategy, uint numDeallocations) internal view {
        uint32 lastEffectBlock = 0;

        for (uint i = 0; i < numDeallocations; ++i) {
            bytes32 operatorSetKey = AllocationManagerHarness(address(allocationManager)).deallocationQueueAtIndex(operator, strategy, i);
            Allocation memory allocation = allocationManager.getAllocation(operator, OperatorSetLib.decode(operatorSetKey), strategy);

            assertTrue(lastEffectBlock <= allocation.effectBlock, "Deallocation queue is not in ascending order of effectBlocks");

            lastEffectBlock = allocation.effectBlock;
        }
    }

    function _checkSlashableStake(
        OperatorSet memory operatorSet,
        address operator,
        IStrategy[] memory strategies,
        uint expectedSlashableStake
    ) internal view {
        _checkSlashableStake(operatorSet, operator, strategies, expectedSlashableStake, block.number);
    }

    function _checkSlashableStake(
        OperatorSet memory operatorSet,
        address operator,
        IStrategy[] memory strategies,
        uint expectedSlashableStake,
        uint futureBlock
    ) internal view {
        uint[][] memory slashableStake = allocationManager.getMinimumSlashableStake({
            operatorSet: operatorSet,
            operators: operator.toArray(),
            strategies: strategies,
            futureBlock: uint32(futureBlock)
        });

        for (uint i = 0; i < strategies.length; i++) {
            console.log("\nChecking Slashable Stake:".yellow());
            console.log("   slashableStake[%d] = %d", i, slashableStake[0][i]);
            assertEq(slashableStake[0][i], expectedSlashableStake, "slashableStake != expected");
        }

        console.log("Success!".green().bold());
    }

    function _checkAllocationEvents(
        address operator,
        OperatorSet memory operatorSet,
        IStrategy strategy,
        uint64 magnitude,
        uint64 encumberedMagnitude,
        uint32 effectBlock
    ) internal {
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit EncumberedMagnitudeUpdated(operator, strategy, encumberedMagnitude);
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit AllocationUpdated(operator, operatorSet, strategy, magnitude, effectBlock);
    }

    function _checkDeallocationEvent(
        address operator,
        OperatorSet memory operatorSet,
        IStrategy strategy,
        uint64 magnitude,
        uint32 effectBlock
    ) internal {
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit AllocationUpdated(operator, operatorSet, strategy, magnitude, effectBlock);
    }

    function _checkClearDeallocationQueueEvents(address operator, IStrategy strategy, uint64 encumberedMagnitude) internal {
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit EncumberedMagnitudeUpdated(operator, strategy, encumberedMagnitude);
    }

    function _checkSlashEvents(
        address operator,
        OperatorSet memory operatorSet,
        IStrategy strategy,
        uint wadToSlash,
        string memory description,
        uint64 currentMag,
        uint64 maxMag,
        uint64 encumberedMag
    ) internal {
        return _checkSlashEvents(
            operator,
            operatorSet,
            strategy.toArray(),
            wadToSlash.toArrayU256(),
            description,
            currentMag.toArrayU64(),
            maxMag.toArrayU64(),
            encumberedMag.toArrayU64()
        );
    }

    function _checkSlashEvents(
        address operator,
        OperatorSet memory operatorSet,
        IStrategy[] memory strategies,
        uint[] memory wadToSlash,
        string memory description,
        uint64[] memory currentMags,
        uint64[] memory maxMags,
        uint64[] memory encumberedMags
    ) internal {
        for (uint i = 0; i < strategies.length; i++) {
            // If there is nothing slashed, we don't emit events for encumbered magnitude
            if (wadToSlash[i] == 0) continue;
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit EncumberedMagnitudeUpdated(operator, strategies[i], encumberedMags[i]);
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit AllocationUpdated(operator, operatorSet, strategies[i], currentMags[i], uint32(block.number));
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit MaxMagnitudeUpdated(operator, strategies[i], maxMags[i]);
        }
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit OperatorSlashed(operator, operatorSet, strategies, wadToSlash, description);
    }

    /// -----------------------------------------------------------------------
    /// Allocate/deallocate params
    /// -----------------------------------------------------------------------

    /// @dev Create allocate params, allocating `magnitude` to each strategy in the set
    function _newAllocateParams(OperatorSet memory operatorSet, uint64 magnitude) internal view returns (AllocateParams[] memory) {
        IStrategy[] memory strategies = allocationManager.getStrategiesInOperatorSet(operatorSet);
        uint64[] memory newMagnitudes = new uint64[](strategies.length);

        for (uint i; i < strategies.length; ++i) {
            newMagnitudes[i] = magnitude;
        }

        return AllocateParams({operatorSet: operatorSet, strategies: strategies, newMagnitudes: newMagnitudes}).toArray();
    }

    /// @dev Create allocate params for multiple operator sets
    function _newAllocateParams(OperatorSet[] memory operatorSets, uint64 magnitude) internal view returns (AllocateParams[] memory) {
        AllocateParams[] memory allocateParams = new AllocateParams[](operatorSets.length);

        for (uint i; i < operatorSets.length; ++i) {
            allocateParams[i] = _newAllocateParams(operatorSets[i], magnitude)[0];
        }

        return allocateParams;
    }

    /// @dev Create random allocation params to the default operator set and strategy
    function _randAllocateParams_DefaultOpSet() internal returns (AllocateParams[] memory) {
        return _randAllocateParams_SingleMockStrategy(defaultOperatorSet.toArray());
    }

    /// @dev Create allocate params for random magnitudes to the same default strategy across multiple operator sets
    function _randAllocateParams_SingleMockStrategy(OperatorSet[] memory operatorSets) internal returns (AllocateParams[] memory) {
        // Give each set a minimum of 1 magnitude
        uint64[] memory magnitudes = new uint64[](operatorSets.length);
        uint64 usedMagnitude;
        for (uint8 i = 0; i < magnitudes.length; ++i) {
            magnitudes[i] = 1;
            usedMagnitude++;
        }

        // Distribute remaining magnitude
        uint64 maxMagnitude = WAD;
        for (uint8 i = 0; i < magnitudes.length; ++i) {
            uint64 remainingMagnitude = maxMagnitude - usedMagnitude;
            if (remainingMagnitude > 0) {
                magnitudes[i] += uint64(random().Uint256(0, remainingMagnitude));
                usedMagnitude += magnitudes[i] - 1;
            }
        }

        AllocateParams[] memory params = new AllocateParams[](magnitudes.length);
        for (uint i; i < params.length; ++i) {
            params[i] =
                AllocateParams({operatorSet: operatorSets[i], strategies: defaultStrategies, newMagnitudes: magnitudes[i].toArrayU64()});
        }

        return params;
    }

    /// @dev Create allocate params for random magnitudes to the same default strategy across multiple operator sets
    /// NOTE: this variant allocates ALL magnitude (1 WAD)
    function _randAllocateParams_SingleMockStrategy_AllocAll(OperatorSet[] memory operatorSets) internal returns (AllocateParams[] memory) {
        // Give each set a minimum of 1 magnitude
        uint64[] memory magnitudes = new uint64[](operatorSets.length);
        uint64 usedMagnitude;
        for (uint8 i = 0; i < magnitudes.length; ++i) {
            magnitudes[i] = 1;
            usedMagnitude++;
        }

        // Distribute remaining magnitude
        uint64 maxMagnitude = WAD;
        for (uint8 i = 0; i < magnitudes.length; ++i) {
            uint64 remainingMagnitude = maxMagnitude - usedMagnitude;
            if (remainingMagnitude > 0) {
                magnitudes[i] += uint64(random().Uint64(0, remainingMagnitude));
                usedMagnitude += magnitudes[i] - 1;
            }
        }

        // If there's any left, dump it on a random set
        uint64 magnitudeLeft = maxMagnitude - usedMagnitude;
        if (magnitudeLeft > 0) {
            uint randIdx = random().Uint256(0, magnitudes.length - 1);
            magnitudes[randIdx] += magnitudeLeft;
            usedMagnitude += magnitudeLeft;
        }

        AllocateParams[] memory params = new AllocateParams[](magnitudes.length);
        for (uint i; i < params.length; ++i) {
            params[i] =
                AllocateParams({operatorSet: operatorSets[i], strategies: defaultStrategies, newMagnitudes: magnitudes[i].toArrayU64()});
        }

        return params;
    }

    /// @dev Create allocate/deallocate params to the same default strategy across multiple sets
    function _randAllocAndDeallocParams_SingleMockStrategy(OperatorSet[] memory operatorSets)
        internal
        returns (AllocateParams[] memory, AllocateParams[] memory)
    {
        AllocateParams[] memory allocateParams = _randAllocateParams_SingleMockStrategy(operatorSets);
        AllocateParams[] memory deallocateParams = new AllocateParams[](allocateParams.length);

        // Generate a random deallocation for each operator set
        for (uint i; i < deallocateParams.length; ++i) {
            deallocateParams[i] = AllocateParams({
                operatorSet: allocateParams[i].operatorSet,
                strategies: allocateParams[i].strategies,
                newMagnitudes: uint64(random().Uint256({min: 0, max: allocateParams[i].newMagnitudes[0] - 1})).toArrayU64()
            });
        }

        return (allocateParams, deallocateParams);
    }

    /// -----------------------------------------------------------------------
    /// Utils
    /// -----------------------------------------------------------------------

    function _maxNumToClear() internal pure returns (uint16[] memory) {
        uint16[] memory numToClear = new uint16[](1);
        numToClear[0] = type(uint16).max;
        return numToClear;
    }

    function _defaultAllocEffectBlock() internal view returns (uint32) {
        return uint32(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
    }

    /// -----------------------------------------------------------------------
    /// Per-strategy pause helpers
    /// -----------------------------------------------------------------------

    /// @dev Sets the per-strategy pause flag of `strategy` to `flag` as the pauser (`address(this)`).
    function _pauseStrategy(IStrategy strategy, uint8 flag) internal {
        allocationManager.pause(strategy, flag);
    }

    /// @dev Sets the per-strategy pause flag of `strategy` to `flag` as the unpauser.
    function _unpauseStrategy(IStrategy strategy, uint8 flag) internal {
        cheats.prank(unpauser);
        allocationManager.unpause(strategy, flag);
    }
}

contract AllocationManagerUnitTests_Initialization_Setters is AllocationManagerUnitTests {
    /// -----------------------------------------------------------------------
    /// initialize()
    /// -----------------------------------------------------------------------
    /// @dev Asserts the following:
    /// 1. The fn can only be called once, during deployment.
    /// 2. The fn initializes the contract state correctly (owner, pauserRegistry, and initialPausedStatus).
    function testFuzz_Initialize(Randomness r) public rand(r) {
        // Generate random values for the expected initial state of the contract.
        IPauserRegistry expectedPauserRegistry = IPauserRegistry(r.Address());

        // Deploy the contract with the expected initial state.
        uint initialPausedStatus = r.Uint256();
        IAllocationManager alm = _initializeAllocationManager(expectedPauserRegistry, initialPausedStatus);

        // Assert that the contract can only be initialized once.
        vm.expectRevert("Initializable: contract is already initialized");
        alm.initialize(initialPausedStatus);

        // Assert immutable state
        assertEq(address(alm.delegation()), address(delegationManagerMock));
        assertEq(alm.DEALLOCATION_DELAY(), DEALLOCATION_DELAY);
        assertEq(alm.ALLOCATION_CONFIGURATION_DELAY(), ALLOCATION_CONFIGURATION_DELAY);

        // Assert initialization state
        // assertEq(alm.owner(), expectedInitialOwner);
        assertEq(alm.paused(), initialPausedStatus);
    }
}

contract AllocationManagerUnitTests_SlashOperator is AllocationManagerUnitTests {
    using ArrayLib for *;
    using SlashingLib for *;

    /// -----------------------------------------------------------------------
    /// slashOperator()
    /// -----------------------------------------------------------------------

    function _randSlashingParams(address operator, uint32 operatorSetId) internal returns (SlashingParams memory) {
        return SlashingParams({
            operator: operator,
            operatorSetId: operatorSetId,
            strategies: defaultStrategies,
            wadsToSlash: random().Uint256(1, WAD).toArrayU256(),
            description: "test"
        });
    }

    function test_revert_paused() public {
        allocationManager.pause(2**PAUSED_OPERATOR_SLASHING);
        cheats.expectRevert(IPausable.CurrentlyPaused.selector);
        allocationManager.slashOperator(defaultAVS, _randSlashingParams(defaultOperator, 0));
    }

    function test_revert_slashZero() public {
        SlashingParams memory slashingParams = _randSlashingParams(defaultOperator, 0);
        slashingParams.wadsToSlash[0] = 0;

        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidWadToSlash.selector);
        allocationManager.slashOperator(defaultAVS, slashingParams);
    }

    function test_revert_slashGreaterThanWAD() public {
        SlashingParams memory slashingParams = _randSlashingParams(defaultOperator, 0);
        slashingParams.wadsToSlash[0] = WAD + 1;

        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidWadToSlash.selector);
        allocationManager.slashOperator(defaultAVS, slashingParams);
    }

    function test_revert_NotRegisteredToSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(OperatorNotSlashable.selector);
        allocationManager.slashOperator(defaultAVS, _randSlashingParams(random().Address(), 0));
    }

    function test_revert_NotMemberOfSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(OperatorNotSlashable.selector);
        allocationManager.slashOperator(defaultAVS, _randSlashingParams(random().Address(), 0));
    }

    function test_revert_InputArrayLengthMismatch() public {
        SlashingParams memory slashingParams = _randSlashingParams(defaultOperator, 0);
        slashingParams.strategies = slashingParams.strategies.setLength(2);

        cheats.prank(defaultAVS);
        cheats.expectRevert(InputArrayLengthMismatch.selector);
        allocationManager.slashOperator(defaultAVS, slashingParams);
    }

    function test_revert_StrategiesMustBeInAscendingOrder() public {
        IStrategy[] memory strategies = new IStrategy[](3);
        strategies[0] = IStrategy(address(3));
        strategies[1] = IStrategy(address(2));
        strategies[2] = IStrategy(address(1));

        _createOperatorSet(OperatorSet(defaultAVS, 1), strategies);
        _registerForOperatorSet(defaultOperator, OperatorSet(defaultAVS, 1));

        cheats.prank(defaultAVS);
        cheats.expectRevert(StrategiesMustBeInAscendingOrder.selector);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: 1,
                strategies: strategies,
                wadsToSlash: uint(0.5 ether).toArrayU256(3),
                description: "test"
            })
        );
    }

    function test_revert_StrategyNotInOperatorSet() public {
        IStrategy[] memory strategies = new IStrategy[](3);
        strategies[0] = IStrategy(address(1));
        strategies[1] = IStrategy(address(2));
        strategies[2] = IStrategy(address(3));

        _createOperatorSet(OperatorSet(defaultAVS, 1), strategies);
        _registerForOperatorSet(defaultOperator, OperatorSet(defaultAVS, 1));

        strategies = strategies.setLength(4);
        strategies[3] = IStrategy(address(4));

        cheats.prank(defaultAVS);
        cheats.expectRevert(StrategyNotInOperatorSet.selector);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: 1,
                strategies: defaultStrategies,
                wadsToSlash: uint(0.5 ether).toArrayU256(),
                description: "test"
            })
        );
    }

    /// Attempts to slash an operator before the allocation is active
    /// Validates:
    /// 1. The events of the slash indicate nothing was slashed
    /// 2. Storage is not mutated post slash
    /// 3. The operator's allocation takes effect as normal post slash
    function test_operatorAllocated_notActive() public {
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, WAD);

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        uint64 encumberedMagnitudeBefore = allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock);
        uint64 maxMagnitudeBefore = allocationManager.getMaxMagnitudes(defaultOperator, strategyMock.toArray())[0];

        // The only slash event we expect is the OperatorSlashed. Validate the number
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit OperatorSlashed(defaultOperator, defaultOperatorSet, defaultStrategies, uint(0).toArrayU256(), "test");

        uint numLogsBefore = cheats.getRecordedLogs().length;
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: allocateParams[0].operatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: WAD.toArrayU256(),
                description: "test"
            })
        );
        uint numLogsAfter = cheats.getRecordedLogs().length;

        // Assert only 1 log was emitted
        assertEq(numLogsAfter, numLogsBefore + 1, "Incorrect number of logs emitted");

        // Assert encumberedMagnitude and maxMagnitude are unchanged
        assertEq(
            encumberedMagnitudeBefore,
            allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock),
            "encumberedMagnitude mutated"
        );

        assertEq(maxMagnitudeBefore, allocationManager.getMaxMagnitudes(defaultOperator, strategyMock.toArray())[0], "maxMagnitude mutated");

        // Roll to effect block and validate allocation
        uint32 effectBlock = uint32(block.number) + DEFAULT_OPERATOR_ALLOCATION_DELAY;
        uint64 pendingIncrease = allocateParams[0].newMagnitudes[0];
        cheats.roll(effectBlock);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: pendingIncrease, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: pendingIncrease, max: WAD, allocatable: WAD - pendingIncrease})
        });
    }

    /// Allocates all magnitude to for a single strategy to an operatorSet. Slashes 25%
    /// Validates:
    /// 1. Events are emitted
    /// 2. Allocation & info introspection
    /// 3. Slashable stake introspection
    function test_slashPostAllocation() public {
        // Generate allocation for this operator set, we allocate max
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, WAD);

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            wadToSlash: uint(25e16),
            description: "test",
            currentMag: uint64(75e16),
            maxMag: uint64(75e16),
            encumberedMag: uint64(75e16)
        });

        // Slash operator for 25%
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: 25e16.toArrayU256(),
                description: "test"
            })
        );

        // Check storage
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 75e16, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: 75e16, max: 75e16, allocatable: 0})
        });

        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: DEFAULT_OPERATOR_SHARES.mulWad(75e16)
        });
    }

    /// @notice Same test as above, but fuzzes the allocation
    function testFuzz_slashPostAllocation(Randomness r) public rand(r) {
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();

        // Allocate magnitude and roll forward to completable block
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        SlashingParams memory slashingParams = _randSlashingParams(defaultOperator, defaultOperatorSet.id);

        (uint expectedWadSlashed, uint64 expectedCurrentMag, uint64 expectedMaxMag, uint64 expectedEncumberedMag) =
            _getExpectedSlashVals({magBeforeSlash: allocateParams[0].newMagnitudes[0], wadToSlash: slashingParams.wadsToSlash[0]});

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            wadToSlash: expectedWadSlashed,
            description: "test",
            currentMag: expectedCurrentMag,
            maxMag: expectedMaxMag,
            encumberedMag: expectedEncumberedMag
        });

        // Slash Operator
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: expectedCurrentMag, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: expectedEncumberedMag,
                max: expectedMaxMag,
                allocatable: expectedMaxMag - expectedEncumberedMag
            })
        });

        uint slashedStake = DEFAULT_OPERATOR_SHARES.mulWad(expectedWadSlashed); // Wad is same as slashed mag since we start with max mag
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: (DEFAULT_OPERATOR_SHARES - slashedStake).mulWad(expectedCurrentMag.divWad(expectedMaxMag))
        });
    }

    /// Allocates half of magnitude for a single strategy to an operatorSet. Then allocates again. Slashes 50%
    /// Asserts that:
    /// 1. Events are emitted
    /// 2. Encumbered mag is updated
    /// 3. Max mag is updated
    /// 4. Calculations for `getAllocatableMagnitude` and `getAllocation` are correct
    /// 5. The second allocation is not slashed from
    function testFuzz_slash_oneCompletedAlloc_onePendingAlloc(Randomness r) public rand(r) {
        uint wadToSlash = r.Uint256(0.01 ether, WAD);

        // Generate allocation for `strategyMock`, we allocate half
        {
            AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, 5e17);
            cheats.prank(defaultOperator);
            allocationManager.modifyAllocations(defaultOperator, allocateParams);
            cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
        }

        // Allocate the other half
        AllocateParams[] memory allocateParams2 = _newAllocateParams(defaultOperatorSet, WAD);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams2);
        uint32 secondAllocEffectBlock = _defaultAllocEffectBlock();

        // Slash operator for 50%
        SlashingParams memory slashingParams = SlashingParams({
            operator: defaultOperator,
            operatorSetId: defaultOperatorSet.id,
            strategies: defaultStrategies,
            wadsToSlash: wadToSlash.toArrayU256(),
            description: "test"
        });

        (uint expectedWadSlashed, uint64 expectedCurrentMag, uint64 expectedMaxMag, uint64 expectedEncumberedMag) =
            _getExpectedSlashVals({magBeforeSlash: 5e17, encumberedMagBeforeSlash: WAD, wadToSlash: wadToSlash});

        uint slashedStake = DEFAULT_OPERATOR_SHARES.mulWad(expectedWadSlashed); // Wad is same as slashed mag since we start with max mag
        uint newTotalStake = DEFAULT_OPERATOR_SHARES - slashedStake;

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            wadToSlash: expectedWadSlashed,
            description: "test",
            currentMag: expectedCurrentMag,
            maxMag: expectedMaxMag,
            encumberedMag: expectedEncumberedMag
        });

        // Slash Operator
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: expectedCurrentMag, pendingDiff: 5e17, effectBlock: secondAllocEffectBlock}),
            expectedMagnitudes: Magnitudes({encumbered: expectedEncumberedMag, max: expectedMaxMag, allocatable: 0})
        });

        // Slashable stake should include first allocation and slashed magnitude
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: newTotalStake.mulWad(expectedCurrentMag.divWad(expectedMaxMag))
        });

        cheats.roll(secondAllocEffectBlock);

        uint64 newSlashableMagnitude = expectedCurrentMag + 5e17;
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: newSlashableMagnitude, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: expectedEncumberedMag, max: expectedMaxMag, allocatable: 0})
        });

        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: newTotalStake.mulWad(newSlashableMagnitude.divWad(expectedMaxMag))
        });
    }

    /// Allocates 100% magnitude for a single strategy to an operatorSet.
    /// First slashes 99% from the operatorSet, slashes 99.99% a second time, and on the third slash, slashes
    /// 99.9999999999999% which should get rounded up to 100% or WAD wadSlashed leaving the operator with no magnitude
    /// in the operatorSet, 0 encumbered magnitude, and 0 max magnitude.
    ///
    /// Asserts that:
    /// 1. Events are emitted
    /// 2. Storage properly updated after each slash
    /// 3. Slashed amounts are rounded up to ensure magnitude is always slashed
    /// 4. SlashCount increments
    function test_repeatUntilFullSlash() public {
        // Generate allocation for `strategyMock`, we allocate 100% to opSet 0
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, WAD);

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // 1. Slash operator for 99% in opSet 0 bringing their magnitude to 1e16
        SlashingParams memory slashingParams = SlashingParams({
            operator: defaultOperator,
            operatorSetId: defaultOperatorSet.id,
            strategies: defaultStrategies,
            wadsToSlash: 99e16.toArrayU256(),
            description: "test"
        });

        uint64 expectedEncumberedMagnitude = 1e16; // After slashing 99%, only 1% expected encumberedMagnitude
        uint64 magnitudeAfterSlash = 1e16;
        uint64 maxMagnitudeAfterSlash = 1e16; // 1e15 is maxMagnitude

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            wadToSlash: uint(99e16),
            description: "test",
            currentMag: magnitudeAfterSlash,
            maxMag: maxMagnitudeAfterSlash,
            encumberedMag: expectedEncumberedMagnitude
        });

        // Slash Operator
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        // Check storage
        assertEq(allocationManager.getSlashCount(defaultOperatorSet), 1, "slash count should be 1");
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: magnitudeAfterSlash, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: expectedEncumberedMagnitude,
                max: maxMagnitudeAfterSlash,
                allocatable: maxMagnitudeAfterSlash - expectedEncumberedMagnitude
            })
        });

        // 2. Slash operator again for 99.99% in opSet 0 bringing their magnitude to 1e14
        slashingParams = SlashingParams({
            operator: defaultOperator,
            operatorSetId: defaultOperatorSet.id,
            strategies: defaultStrategies,
            wadsToSlash: 9999e14.toArrayU256(),
            description: "test"
        });

        expectedEncumberedMagnitude = 1e12; // After slashing 99.99%, only 0.01% expected encumberedMagnitude
        magnitudeAfterSlash = 1e12;
        maxMagnitudeAfterSlash = 1e12;

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            wadToSlash: uint(9999e14),
            description: "test",
            currentMag: magnitudeAfterSlash,
            maxMag: maxMagnitudeAfterSlash,
            encumberedMag: expectedEncumberedMagnitude
        });

        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        // Check storage
        assertEq(allocationManager.getSlashCount(defaultOperatorSet), 2, "slash count should be 2");
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: magnitudeAfterSlash, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: expectedEncumberedMagnitude,
                max: maxMagnitudeAfterSlash,
                allocatable: maxMagnitudeAfterSlash - expectedEncumberedMagnitude
            })
        });

        // 3. Slash operator again for 99.9999999999999% in opSet 0
        slashingParams = SlashingParams({
            operator: defaultOperator,
            operatorSetId: defaultOperatorSet.id,
            strategies: defaultStrategies,
            wadsToSlash: uint(WAD - 1e3).toArrayU256(),
            description: "test"
        });
        // Should technically be 1e3 remaining but with rounding error and rounding up slashed amounts
        // the remaining magnitude is 0
        expectedEncumberedMagnitude = 0; // Should technically be 1e3 remaining but with rounding error and rounding up slashed amounts.
        magnitudeAfterSlash = 0;
        maxMagnitudeAfterSlash = 0;

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            wadToSlash: WAD,
            description: "test",
            currentMag: magnitudeAfterSlash,
            maxMag: maxMagnitudeAfterSlash,
            encumberedMag: expectedEncumberedMagnitude
        });

        // Slash Operator
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        // Check storage
        assertEq(allocationManager.getSlashCount(defaultOperatorSet), 3, "slash count should be 3");
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 0, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: 0, max: 0, allocatable: 0})
        });

        // Check slashable amount after final slash
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: 0
        });
    }

    /// Allocates all of magnitude to a single strategy to an operatorSet. Deallocate half. Finally, slash while deallocation is pending
    /// Asserts that:
    /// 1. Events are emitted, including for deallocation
    /// 2. Encumbered mag is updated
    /// 3. Max mag is updated
    /// 4. Calculations for `getAllocatableMagnitude` and `getAllocation` are correct
    /// 5. The deallocation is slashed from
    /// 6. Pending magnitude updates post deallocation are valid
    function testFuzz_SlashWhileDeallocationPending(Randomness r) public rand(r) {
        // Initialize state
        AllocateParams[] memory allocateParams = r.AllocateParams(defaultAVS, 1, 1);
        AllocateParams[] memory deallocateParams = r.DeallocateParams(allocateParams);
        CreateSetParams[] memory createSetParams = r.CreateSetParams(allocateParams);
        RegisterParams memory registerParams = r.RegisterParams(allocateParams);
        SlashingParams memory slashingParams = r.SlashingParams(defaultOperator, allocateParams[0]);

        delegationManagerMock.setOperatorShares(defaultOperator, allocateParams[0].strategies[0], DEFAULT_OPERATOR_SHARES);

        cheats.prank(defaultAVS);
        allocationManager.createOperatorSets(defaultAVS, createSetParams);
        cheats.startPrank(defaultOperator);
        allocationManager.registerForOperatorSets(defaultOperator, registerParams);

        // Allocate
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate
        allocationManager.modifyAllocations(defaultOperator, deallocateParams);
        uint32 deallocationEffectBlock = uint32(block.number + DEALLOCATION_DELAY + 1);
        cheats.stopPrank();

        uint magnitudeAllocated = allocateParams[0].newMagnitudes[0];
        uint magnitudeDeallocated = magnitudeAllocated - deallocateParams[0].newMagnitudes[0];
        uint magnitudeSlashed = (magnitudeAllocated * slashingParams.wadsToSlash[0] / WAD)
            + _calculateSlippage(uint64(magnitudeAllocated), slashingParams.wadsToSlash[0]);
        uint expectedCurrentMagnitude = magnitudeAllocated - magnitudeSlashed;
        int128 expectedPendingDiff =
            -int128(uint128(magnitudeDeallocated - magnitudeDeallocated.mulWadRoundUp(slashingParams.wadsToSlash[0])));

        // Manually check slash events since we have a deallocation pending
        // Deallocation update is emitted first
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit AllocationUpdated(
            defaultOperator,
            allocateParams[0].operatorSet,
            allocateParams[0].strategies[0],
            uint64(uint128(int128(uint128(expectedCurrentMagnitude)) + expectedPendingDiff)),
            deallocationEffectBlock
        );
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit EncumberedMagnitudeUpdated(defaultOperator, allocateParams[0].strategies[0], uint64(magnitudeAllocated - magnitudeSlashed));
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit AllocationUpdated(
            defaultOperator,
            allocateParams[0].operatorSet,
            allocateParams[0].strategies[0],
            uint64(expectedCurrentMagnitude),
            uint32(block.number)
        );
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit MaxMagnitudeUpdated(defaultOperator, allocateParams[0].strategies[0], uint64(WAD - magnitudeSlashed));
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit OperatorSlashed(
            defaultOperator,
            allocateParams[0].operatorSet,
            allocateParams[0].strategies,
            magnitudeSlashed.toArrayU256(),
            ""
        );

        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: allocateParams[0].operatorSet,
            strategy: allocateParams[0].strategies[0],
            expectedAllocation: Allocation({
                currentMagnitude: uint64(expectedCurrentMagnitude),
                pendingDiff: expectedPendingDiff,
                effectBlock: deallocationEffectBlock
            }),
            expectedMagnitudes: Magnitudes({encumbered: expectedCurrentMagnitude, max: uint64(WAD - magnitudeSlashed), allocatable: 0})
        });

        cheats.roll(deallocationEffectBlock);
        allocationManager.clearDeallocationQueue(defaultOperator, allocateParams[0].strategies, _maxNumToClear());

        uint64 newMag = uint64(uint128(int128(uint128(expectedCurrentMagnitude)) + expectedPendingDiff));

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: allocateParams[0].operatorSet,
            strategy: allocateParams[0].strategies[0],
            expectedAllocation: Allocation({currentMagnitude: newMag, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: newMag,
                max: uint64(WAD - magnitudeSlashed),
                allocatable: uint128(-expectedPendingDiff) // This works because we allocated all in the randomization allocation helper
            })
        });
    }

    /// Allocates all magnitude to a single opSet. Then slashes the entire magnitude
    /// Validates:
    /// 1. Storage post slash
    /// 2. The operator cannot allocate again
    function testRevert_allocateAfterSlashedEntirely() public {
        // Allocate all magnitude
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, WAD);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            wadToSlash: WAD,
            description: "test",
            currentMag: 0,
            maxMag: 0,
            encumberedMag: 0
        });

        // Slash operator for 100%
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: allocateParams[0].operatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: WAD.toArrayU256(),
                description: "test"
            })
        );

        // Validate storage post slash
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 0, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: 0, max: 0, allocatable: 0})
        });

        OperatorSet memory operatorSet = _createOperatorSet(OperatorSet(defaultAVS, random().Uint32()), defaultStrategies);
        AllocateParams[] memory allocateParams2 = _newAllocateParams(operatorSet, 1);

        // Attempt to allocate
        cheats.prank(defaultOperator);
        cheats.expectRevert(InsufficientMagnitude.selector);
        allocationManager.modifyAllocations(defaultOperator, allocateParams2);
    }

    /// Allocates all magnitude to a single opSet. Deallocates magnitude. Slashes all
    /// Asserts that:
    /// 1. The Allocation is 0 after slash
    /// 2. Them storage post slash for encumbered and maxMags is zero
    function test_slash_allocateAll_deallocateAll() public {
        // Allocate all magnitude
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, WAD));
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate all
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, 0));

        // Validate event for the deallocation
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit AllocationUpdated(defaultOperator, defaultOperatorSet, strategyMock, 0, uint32(block.number + DEALLOCATION_DELAY + 1));

        // Slash operator for 100%
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: WAD.toArrayU256(),
                description: "test"
            })
        );

        // forgefmt: disable-next-item
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 0, pendingDiff: 0, effectBlock: uint32(block.number) + DEALLOCATION_DELAY + 1}),
            expectedMagnitudes: Magnitudes({encumbered: 0, max: 0, allocatable: 0})
        });

        // Complete deallocation
        cheats.roll(uint32(block.number) + DEALLOCATION_DELAY + 1);
        allocationManager.clearDeallocationQueue(defaultOperator, defaultStrategies, _maxNumToClear());

        // Validate allocatable amount is 0
        assertEq(0, allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock), "Allocatable magnitude should be 0");
    }

    /// Slashes the operator after deallocation, even if the deallocation has not been cleared.
    /// Validates that:
    /// 1. Even if we do not clear deallocation queue, the deallocation is NOT slashed from since we're passed the deallocationEffectBlock
    /// 2. Validates storage post slash & post clearing deallocation queue
    /// 3. Max magnitude only decreased proportionally by the magnitude set after deallocation
    function test_allocate_deallocate_slashAfterDeallocation() public {
        // Allocate all magnitude
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, WAD);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate half
        AllocateParams[] memory deallocateParams = _newAllocateParams(defaultOperatorSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams);
        uint32 deallocationEffectBlock = uint32(block.number + DEALLOCATION_DELAY + 1);

        // Warp to deallocation effect block
        cheats.roll(deallocationEffectBlock);

        // Slash operator for 25%
        SlashingParams memory slashingParams = SlashingParams({
            operator: defaultOperator,
            operatorSetId: defaultOperatorSet.id,
            strategies: defaultStrategies,
            wadsToSlash: 25e16.toArrayU256(),
            description: "test"
        });

        uint64 expectedEncumberedMagnitude = 375e15; // 25e16 is slashed. 5e17 was previously
        uint64 magnitudeAfterSlash = 375e15;
        uint64 maxMagnitudeAfterSlash = 875e15; // Operator can only allocate up to 75e16 magnitude since 25% is slashed
        uint expectedSlashedMagnitude = SlashingLib.mulWadRoundUp(5e17, 25e16);

        // Slash Operator, only emit events assuming that there is no deallocation
        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            wadToSlash: expectedSlashedMagnitude,
            description: "test",
            currentMag: magnitudeAfterSlash,
            maxMag: maxMagnitudeAfterSlash,
            encumberedMag: expectedEncumberedMagnitude
        });

        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        allocationManager.clearDeallocationQueue(defaultOperator, defaultStrategies, _maxNumToClear());

        uint64 allocatableMagnitudeAfterSlash = allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: magnitudeAfterSlash, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: expectedEncumberedMagnitude,
                max: maxMagnitudeAfterSlash,
                allocatable: allocatableMagnitudeAfterSlash
            })
        });
    }

    /// Allocates to multiple operatorSets for a strategy. Only slashes from one operatorSet.
    /// Validates:
    /// 1. The first operatorSet has less slashable shares post slash
    /// 2. The second operatorSet has the same number slashable shares post slash (within slippage)
    /// 3. The PROPORTION that is slashable for opSet 2 has increased
    function testFuzz_allocateMultipleOpsets_slashSingleOpset(Randomness r) public rand(r) {
        // Get magnitude to allocate
        uint64 magnitudeToAllocate = r.Uint64(1, 5e17);
        uint wadToSlash = r.Uint256(1, 1e18);

        OperatorSet memory operatorSet = OperatorSet(defaultAVS, 1);
        OperatorSet memory operatorSet2 = OperatorSet(defaultAVS, 2);

        // Allocate 40% to firstOperatorSet, 40% to secondOperatorSet
        AllocateParams[] memory allocateParams = new AllocateParams[](2);
        allocateParams[0] = _newAllocateParams(_createOperatorSet(OperatorSet(defaultAVS, 1), defaultStrategies), magnitudeToAllocate)[0];
        allocateParams[1] = _newAllocateParams(_createOperatorSet(OperatorSet(defaultAVS, 2), defaultStrategies), magnitudeToAllocate)[0];

        // Register operator for both operatorSets
        _registerForOperatorSet(defaultOperator, operatorSet);
        _registerForOperatorSet(defaultOperator, operatorSet2);

        // Modify allocations
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Get slashable shares for each operatorSet
        uint[][] memory opset2SlashableSharesBefore =
            allocationManager.getMinimumSlashableStake(operatorSet2, defaultOperator.toArray(), defaultStrategies, uint32(block.number));
        // Slash operator on operatorSet1 for 50%
        SlashingParams memory slashingParams = SlashingParams({
            operator: defaultOperator,
            operatorSetId: allocateParams[0].operatorSet.id,
            strategies: defaultStrategies,
            wadsToSlash: wadToSlash.toArrayU256(),
            description: "test"
        });

        (, uint64 expectedCurrentMag, uint64 expectedMaxMag, uint64 expectedEncumberedMag) = _getExpectedSlashVals({
            magBeforeSlash: allocateParams[0].newMagnitudes[0],
            wadToSlash: slashingParams.wadsToSlash[0],
            encumberedMagBeforeSlash: allocateParams[0].newMagnitudes[0] * 2
        });

        // Slash Operator
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        // Validate storage operatorSet1
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: operatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: expectedCurrentMag, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: expectedEncumberedMag,
                max: expectedMaxMag,
                allocatable: expectedMaxMag - expectedEncumberedMag
            })
        });

        // Validate storage for operatorSet2
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: operatorSet2,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: magnitudeToAllocate, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: expectedEncumberedMag,
                max: expectedMaxMag,
                allocatable: expectedMaxMag - expectedEncumberedMag
            })
        });

        // Check proportion after slash
        uint opSet2PortionOfMaxMagnitudeAfterSlash = uint(magnitudeToAllocate) * WAD / expectedMaxMag;
        assertGt(
            opSet2PortionOfMaxMagnitudeAfterSlash,
            magnitudeToAllocate, // This is the same as proportion before slash
            "opSet2 should have a greater proportion to slash from previous"
        );

        // Assert that slashable stake is the same - we add slippage here due to rounding error from the slash itself
        uint[][] memory minSlashableStake =
            allocationManager.getMinimumSlashableStake(operatorSet2, defaultOperator.toArray(), defaultStrategies, uint32(block.number));
        assertEq(opset2SlashableSharesBefore[0][0], minSlashableStake[0][0] + 1, "opSet2 slashable shares should be the same");
    }

    /// Allocates to multiple strategies for the given operatorSetKey. Slashes from both strategies Validates a slash propagates to both strategies.
    /// Validates that
    /// 1. Proper events are emitted for each strategy slashed
    /// 2. Each strategy is slashed proportional to its allocation
    /// 3. Storage is updated for each strategy, opSet
    function testFuzz_allocateMultipleStrategies_slashMultiple(Randomness r) public rand(r) {
        // Initialize random params
        uint64 strategy1Magnitude = r.Uint64(1, 1e18);
        uint64 strategy2Magnitude = r.Uint64(1, 1e18);
        uint wadToSlash = r.Uint256(1, 1e18);

        // Crate and allocate to operatorSets
        OperatorSet memory operatorSet = OperatorSet(defaultAVS, random().Uint32());
        _createOperatorSet(operatorSet, random().StrategyArray(2));
        _registerForOperatorSet(defaultOperator, operatorSet);

        IStrategy[] memory strategies = allocationManager.getStrategiesInOperatorSet(operatorSet);
        uint[] memory wadsToSlash = new uint[](strategies.length);
        {
            if (strategies[1] < strategies[0]) {
                IStrategy temp = strategies[0];
                strategies[0] = strategies[1];
                strategies[1] = temp;
            }
            AllocateParams memory allocateParams =
                AllocateParams({operatorSet: operatorSet, strategies: strategies, newMagnitudes: new uint64[](2)});
            allocateParams.newMagnitudes[0] = strategy1Magnitude;
            allocateParams.newMagnitudes[1] = strategy2Magnitude;

            cheats.prank(defaultOperator);
            allocationManager.modifyAllocations(defaultOperator, allocateParams.toArray());
            cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

            for (uint i = 0; i < strategies.length; i++) {
                wadsToSlash[i] = wadToSlash;
            }
        }

        // Store post-slash vars to check against
        uint64[] memory expectedEncumberedMags = new uint64[](2);
        uint[] memory expectedSlashedMagnitude = new uint[](2);
        uint64[] memory expectedMagnitudeAfterSlash = new uint64[](2);
        uint64[] memory expectedMaxMagnitudeAfterSlash = new uint64[](2);

        {
            (
                uint strat1ExpectedWadSlashed,
                uint64 strat1ExpectedCurrentMag,
                uint64 strat1ExpectedMaxMag,
                uint64 strat1ExpectedEncumberedMag
            ) = _getExpectedSlashVals({magBeforeSlash: strategy1Magnitude, wadToSlash: wadToSlash});
            expectedEncumberedMags[0] = strat1ExpectedEncumberedMag;
            expectedSlashedMagnitude[0] = strat1ExpectedWadSlashed;
            expectedMagnitudeAfterSlash[0] = strat1ExpectedCurrentMag;
            expectedMaxMagnitudeAfterSlash[0] = strat1ExpectedMaxMag;
        }
        {
            (
                uint strat2ExpectedWadSlashed,
                uint64 strat2ExpectedCurrentMag,
                uint64 strat2ExpectedMaxMag,
                uint64 strat2ExpectedEncumberedMag
            ) = _getExpectedSlashVals({magBeforeSlash: strategy2Magnitude, wadToSlash: wadToSlash});
            expectedEncumberedMags[1] = strat2ExpectedEncumberedMag;
            expectedSlashedMagnitude[1] = strat2ExpectedWadSlashed;
            expectedMagnitudeAfterSlash[1] = strat2ExpectedCurrentMag;
            expectedMaxMagnitudeAfterSlash[1] = strat2ExpectedMaxMag;
        }

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: operatorSet,
            strategies: strategies,
            wadToSlash: expectedSlashedMagnitude,
            description: "test",
            currentMags: expectedMagnitudeAfterSlash,
            maxMags: expectedMaxMagnitudeAfterSlash,
            encumberedMags: expectedEncumberedMags
        });

        // Slash Operator
        {
            SlashingParams memory slashingParams = SlashingParams({
                operator: defaultOperator,
                operatorSetId: operatorSet.id,
                strategies: strategies,
                wadsToSlash: wadsToSlash,
                description: "test"
            });
            cheats.prank(defaultAVS);
            allocationManager.slashOperator(defaultAVS, slashingParams);
        }

        // Check storage
        for (uint i; i < strategies.length; ++i) {
            _checkAllocationStorage({
                operator: defaultOperator,
                operatorSet: operatorSet,
                strategy: strategies[i],
                expectedAllocation: Allocation({currentMagnitude: expectedMagnitudeAfterSlash[i], pendingDiff: 0, effectBlock: 0}),
                expectedMagnitudes: Magnitudes({
                    encumbered: expectedEncumberedMags[i],
                    max: expectedMaxMagnitudeAfterSlash[i],
                    allocatable: expectedMaxMagnitudeAfterSlash[i] - expectedEncumberedMags[i]
                })
            });
        }
    }

    /// @dev Allocates magnitude. Deallocates some. Slashes a portion, and then allocates up to the max available magnitude
    function testFuzz_allocate_deallocate_allocateMax(Randomness r) public rand(r) {
        AllocateParams[] memory allocateParams = r.AllocateParams({avs: defaultAVS, numAllocations: 1, numStrats: 1});
        AllocateParams[] memory deallocateParams = r.DeallocateParams(allocateParams);
        CreateSetParams[] memory createSetParams = r.CreateSetParams(allocateParams);
        OperatorSet memory operatorSet = allocateParams[0].operatorSet;
        IStrategy strategy = allocateParams[0].strategies[0];

        cheats.prank(defaultAVS);
        allocationManager.createOperatorSets(defaultAVS, createSetParams);

        _registerForOperatorSet(defaultOperator, operatorSet);

        // Allocate some magnitude, then deallocate some.
        cheats.startPrank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams);
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);
        cheats.stopPrank();

        // Slash operator for some random amount (1% -> 99%).
        SlashingParams memory slashingParams = SlashingParams({
            operator: defaultOperator,
            operatorSetId: operatorSet.id,
            strategies: strategy.toArray(),
            wadsToSlash: (r.Uint256(0.01 ether, 0.99 ether)).toArrayU256(),
            description: "test"
        });

        (uint expectedWadSlashed, uint64 expectedCurrentMag, uint64 expectedMaxMag, uint64 expectedEncumberedMag) =
            _getExpectedSlashVals({magBeforeSlash: deallocateParams[0].newMagnitudes[0], wadToSlash: slashingParams.wadsToSlash[0]});

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: operatorSet,
            strategy: allocateParams[0].strategies[0],
            wadToSlash: expectedWadSlashed,
            description: "test",
            currentMag: expectedCurrentMag,
            maxMag: expectedMaxMag,
            encumberedMag: expectedEncumberedMag
        });

        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        // Clear deallocation queue.
        allocationManager.clearDeallocationQueue(defaultOperator, strategy.toArray(), _maxNumToClear());

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: operatorSet,
            strategy: strategy,
            expectedAllocation: Allocation({currentMagnitude: expectedCurrentMag, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: expectedEncumberedMag,
                max: expectedMaxMag,
                allocatable: expectedMaxMag - expectedEncumberedMag
            })
        });

        // Allocate up to max magnitude
        AllocateParams[] memory allocateParams2 = _newAllocateParams(operatorSet, expectedMaxMag);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams2);

        int128 pendingDiff = int128(uint128(expectedMaxMag - expectedCurrentMag));

        // Check storage
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: operatorSet,
            strategy: strategy,
            expectedAllocation: Allocation({
                currentMagnitude: expectedCurrentMag,
                pendingDiff: pendingDiff,
                effectBlock: _defaultAllocEffectBlock()
            }),
            expectedMagnitudes: Magnitudes({encumbered: expectedMaxMag, max: expectedMaxMag, allocatable: 0})
        });
    }

    /// Allocates magnitude to an operator, deallocates all, warps to deallocation effect block and attempts to slash
    /// Asserts that the operator is not slashed
    function test_noFundsSlashedAfterDeallocationDelay() public {
        // Allocate all magnitude
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, WAD));
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate all
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, 0));

        // Warp to deallocation effect block
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);

        // Slash operator for all wad
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: WAD.toArrayU256(),
                description: "test"
            })
        );

        // Assert that the operator's max magnitude and allocatable magnitude are still WAD
        assertEq(WAD, allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock), "Allocatable magnitude should be WAD");
        assertEq(WAD, allocationManager.getMaxMagnitude(defaultOperator, strategyMock), "Max magnitude should be WAD");
    }

    function testRevert_noFundsSlashedAfterDeregistration() public {
        // Allocate all magnitude
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, WAD));
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deregister operator
        DeregisterParams memory deregisterParams =
            DeregisterParams({operator: defaultOperator, avs: defaultAVS, operatorSetIds: defaultOperatorSet.id.toArrayU32()});
        cheats.prank(defaultOperator);
        allocationManager.deregisterFromOperatorSets(deregisterParams);

        // Warp to deallocation effect block
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);

        // Slash operator for all wad
        cheats.expectRevert(OperatorNotSlashable.selector);
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: WAD.toArrayU256(),
                description: "test"
            })
        );
    }

    function test_deallocationSlashedJustBeforeEffectBlock() public {
        // Allocate all magnitude
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, WAD));
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate all
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, 0));

        // Warp to just before deallocation effect block
        cheats.roll(block.number + DEALLOCATION_DELAY);

        // Slash operator for all wad
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: WAD.toArrayU256(),
                description: "test"
            })
        );

        // Assert that the operator has no max magnitude or allocatable magnitude
        assertEq(0, allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock), "Allocatable magnitude should be 0");
        assertEq(0, allocationManager.getMaxMagnitude(defaultOperator, strategyMock), "Max magnitude should be 0");
    }

    function test_deregisteredOperatorSlashableBeforeDelay() public {
        // Allocate all magnitude
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, WAD));
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deregister operator
        DeregisterParams memory deregisterParams =
            DeregisterParams({operator: defaultOperator, avs: defaultAVS, operatorSetIds: defaultOperatorSet.id.toArrayU32()});
        cheats.prank(defaultOperator);
        allocationManager.deregisterFromOperatorSets(deregisterParams);

        // Roll to the slashableUntil at block
        cheats.roll(block.number + DEALLOCATION_DELAY);

        // Slash operator for all wad
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: WAD.toArrayU256(),
                description: "test"
            })
        );

        // Assert that the operator has no max magnitude or allocatable magnitude
        assertEq(0, allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock), "Allocatable magnitude should be 0");
        assertEq(0, allocationManager.getMaxMagnitude(defaultOperator, strategyMock), "Max magnitude should be 0");
    }

    /// @notice Tests that an AVS can update the slasher, and it can slash once the slasher is active
    function test_slash_updateSlasher_slashAgain() public {
        // Allocate all magnitude
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, WAD));
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        SlashingParams memory slashingParams = SlashingParams({
            operator: defaultOperator,
            operatorSetId: defaultOperatorSet.id,
            strategies: defaultStrategies,
            wadsToSlash: 5e17.toArrayU256(),
            description: "test"
        });

        // Slash the operator for half
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        // Update the slasher
        address appointee1 = address(0x1);
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, appointee1);

        // Warp to just before the effect block of the slasher - fail to slash
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY);
        cheats.prank(appointee1);
        cheats.expectRevert(InvalidCaller.selector);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        // Warp to the effect block of the slasher
        cheats.roll(block.number + 1);

        // Slash the operator again for half
        cheats.prank(appointee1);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        // Sanity checks
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 25e16, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: 25e16, max: 25e16, allocatable: 0})
        });

        // Slashable stake should include first allocation and slashed magnitude
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: 25e16
        });
    }
}

contract AllocationManagerUnitTests_ModifyAllocations is AllocationManagerUnitTests {
    using ArrayLib for *;
    using OperatorSetLib for *;
    using SlashingLib for *;

    /// @dev Thrown when the caller is not allowed to call a function on behalf of an account.
    error InvalidPermissions();

    function test_revert_paused() public {
        allocationManager.pause(2**PAUSED_MODIFY_ALLOCATIONS);
        cheats.expectRevert(IPausable.CurrentlyPaused.selector);
        allocationManager.modifyAllocations(address(this), new AllocateParams[](0));
    }

    function test_revert_InvalidCaller() public {
        address invalidOperator = address(0x2);
        cheats.expectRevert(InvalidPermissions.selector);
        allocationManager.modifyAllocations(invalidOperator, new AllocateParams[](0));
    }

    function test_revert_allocationDelayNotSet() public {
        address invalidOperator = address(0x2);
        cheats.prank(invalidOperator);
        cheats.expectRevert(UninitializedAllocationDelay.selector);
        allocationManager.modifyAllocations(invalidOperator, new AllocateParams[](0));
    }

    function test_revert_allocationDelayNotInEffect() public {
        address operator = address(0x2);
        _registerOperator(operator);

        cheats.startPrank(operator);
        allocationManager.setAllocationDelay(operator, 5);
        // even though the operator has an allocation delay set, it is not in effect
        // and modifyAllocations should still be blocked
        cheats.expectRevert(UninitializedAllocationDelay.selector);
        allocationManager.modifyAllocations(operator, new AllocateParams[](0));
    }

    function test_revert_lengthMismatch() public {
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();
        allocateParams[0].newMagnitudes = new uint64[](0);

        cheats.expectRevert(InputArrayLengthMismatch.selector);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
    }

    function test_revert_invalidOperatorSet() public {
        AllocateParams[] memory allocateParams = AllocateParams({
                operatorSet: OperatorSet(random().Address(), 0),
                strategies: defaultStrategies,
                newMagnitudes: uint64(0.5 ether).toArrayU64()
            }).toArray();

        cheats.expectRevert(InvalidOperatorSet.selector);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
    }

    function test_revert_multiAlloc_modificationAlreadyPending_diffTx() public {
        // Allocate magnitude
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();
        cheats.startPrank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Warp to just before allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY - 1);

        // Attempt to allocate magnitude again
        cheats.expectRevert(ModificationAlreadyPending.selector);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.stopPrank();
    }

    function test_revert_multiAlloc_modificationAlreadyPending_sameTx() public {
        // Allocate magnitude
        AllocateParams[] memory allocateParams = new AllocateParams[](2);
        allocateParams[0] = _randAllocateParams_DefaultOpSet()[0];
        allocateParams[1] = allocateParams[0];

        cheats.expectRevert(ModificationAlreadyPending.selector);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
    }

    /// @notice Regression tests for the bugfix where pending modifications were checked by
    /// require(allocation.pendingDiff == 0, ModificationAlreadyPending());
    /// which would overwrite the effectBlock, pendingDiff if a pendingDiff
    /// of a deallocation was slashed to become 0.
    ///
    /// This test checks that the effectBlock, pendingDiff are not overwritten even if the pendingDiff is 0
    /// when attempting to modify allocations again
    function test_modifyAllocations_PendingDiffZero() public {
        // Step 1: Allocate to the operator set
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, 501);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Step 2: Roll blocks forward until the allocation effectBlock
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Step 3: Deallocate from the operator set
        AllocateParams[] memory deallocateParams = _newAllocateParams(defaultOperatorSet, 500);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams);

        Allocation memory allocation = allocationManager.getAllocation(defaultOperator, defaultOperatorSet, strategyMock);
        uint32 originalEffectBlock = allocation.effectBlock;

        // Step 4: Slash the operator to adjust pendingDiff to 0, slashing rounds up the amount of magnitude to slash
        // so with an existing deallocation/pendingDiff of 1, it should result in a pendingDiff of 0
        SlashingParams memory slashingParams = SlashingParams({
            operator: defaultOperator,
            operatorSetId: defaultOperatorSet.id,
            strategies: defaultStrategies,
            wadsToSlash: 5e17.toArrayU256(),
            description: "Test slashing"
        });
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);
        allocation = allocationManager.getAllocation(defaultOperator, defaultOperatorSet, strategyMock);
        assertEq(allocation.pendingDiff, 0, "Pending diff should be 0");
        assertEq(allocation.effectBlock, originalEffectBlock, "Effect block should not have changed");

        // Step 5: Modify allocations again (Should not be called)
        AllocateParams[] memory newAllocateParams = _newAllocateParams(defaultOperatorSet, 1000);
        cheats.prank(defaultOperator);
        cheats.expectRevert(ModificationAlreadyPending.selector);
        allocationManager.modifyAllocations(defaultOperator, newAllocateParams);

        // Assert that the allocation was modified without reverting
        allocation = allocationManager.getAllocation(defaultOperator, defaultOperatorSet, strategyMock);
        assertEq(allocation.currentMagnitude, 250, "Allocation should be updated to 250 after slashing 50%");

        // Note: These 2 assertions fail prior to the bugfix and if we kept the same
        // require(allocation.pendingDiff == 0, ModificationAlreadyPending());
        // in the code. The effectBlock, pendingDiff would get overwritten with the new modification
        // but the deallocationQueue would now be unordered(in terms of effectBlocks) with this overwrite.
        assertEq(allocation.effectBlock, originalEffectBlock, "Effect block should not have changed");
        assertEq(allocation.pendingDiff, 0, "Pending diff should still be 0");
    }

    /// @notice Regression tests for the bugfix where pending modifications were checked by
    /// require(allocation.pendingDiff == 0, ModificationAlreadyPending());
    /// which would overwrite the effectBlock, pendingDiff if a pendingDiff
    /// of a deallocation was slashed to become 0.
    ///
    /// This test checks that the deallocationQueue is ascending ordered by effectBlocks
    function test_modifyAllocations_PendingDiffZero_CheckOrderedDeallocationQueue() public {
        // Step 1: Register the operator to multiple operator sets
        OperatorSet memory operatorSet1 = OperatorSet(defaultAVS, 1);
        OperatorSet memory operatorSet2 = OperatorSet(defaultAVS, 2);
        _createOperatorSet(operatorSet1, defaultStrategies);
        _createOperatorSet(operatorSet2, defaultStrategies);
        _registerForOperatorSet(defaultOperator, operatorSet1);
        _registerForOperatorSet(defaultOperator, operatorSet2);

        // Step 2: Allocate to both operator sets
        AllocateParams[] memory allocateParams1 = _newAllocateParams(operatorSet1, 1001);
        AllocateParams[] memory allocateParams2 = _newAllocateParams(operatorSet2, 1000);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams1);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams2);

        // Step 3: Roll blocks forward until the allocation effectBlock
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Step 4: Deallocate from both operator sets
        AllocateParams[] memory deallocateParams1 = _newAllocateParams(operatorSet1, 1000);
        AllocateParams[] memory deallocateParams2 = _newAllocateParams(operatorSet2, 0);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams1);
        // roll blocks forward so that deallocations have different effectBlocks
        cheats.roll(block.number + 100);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams2);

        // Step 5: Slash the first deallocation to adjust pendingDiff to 0
        SlashingParams memory slashingParams1 = SlashingParams({
            operator: defaultOperator,
            operatorSetId: operatorSet1.id,
            strategies: defaultStrategies,
            wadsToSlash: 5e17.toArrayU256(),
            description: "Test slashing"
        });
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams1);

        // Step 6: Modify allocations again for operatorSet1 making another deallocation and
        // overwriting/increasing the effectBlock
        // roll blocks forward so that deallocations have different effectBlocks
        cheats.roll(block.number + 100);
        // Note: this should revert but previously it would not prior to the bugfix
        AllocateParams[] memory newAllocateParams1 = _newAllocateParams(operatorSet1, 400);
        cheats.prank(defaultOperator);
        cheats.expectRevert(ModificationAlreadyPending.selector);
        allocationManager.modifyAllocations(defaultOperator, newAllocateParams1);

        // Assert that the deallocationQueue is unordered for the 2 deallocations in queue
        _checkDeallocationQueueOrder(defaultOperator, defaultStrategies[0], 2);
    }

    /// @notice Regression tests for the bugfix where pending modifications were checked by
    /// require(allocation.pendingDiff == 0, ModificationAlreadyPending());
    /// which would overwrite the effectBlock, pendingDiff if a pendingDiff
    /// of a deallocation was slashed to become 0.
    ///
    /// This test checks that the deallocationQueue is ascending ordered by effectBlocks
    /// In this case the new modifyAllocations call is an allocation
    /// where the effectBlock is increased and the deallocationQueue is unordered as well because the operator
    /// allocationDelay configured to be long enough.
    function test_modifyAllocations_PendingDiffZero_Allocation() public {
        // Step 1: Register the operator to multiple operator sets
        OperatorSet memory operatorSet1 = OperatorSet(defaultAVS, 1);
        OperatorSet memory operatorSet2 = OperatorSet(defaultAVS, 2);
        _createOperatorSet(operatorSet1, defaultStrategies);
        _createOperatorSet(operatorSet2, defaultStrategies);
        _registerForOperatorSet(defaultOperator, operatorSet1);
        _registerForOperatorSet(defaultOperator, operatorSet2);

        // Step 2: Allocate to both operator sets
        AllocateParams[] memory allocateParams1 = _newAllocateParams(operatorSet1, 1001);
        AllocateParams[] memory allocateParams2 = _newAllocateParams(operatorSet2, 1000);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams1);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams2);

        // Step 3: Update operator allocation delay
        cheats.prank(defaultOperator);
        allocationManager.setAllocationDelay(defaultOperator, DEALLOCATION_DELAY + 10 days);
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY);

        // Step 4: Deallocate from both operator sets
        AllocateParams[] memory deallocateParams1 = _newAllocateParams(operatorSet1, 1000);
        AllocateParams[] memory deallocateParams2 = _newAllocateParams(operatorSet2, 0);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams1);
        // roll blocks forward so that deallocations have different effectBlocks
        cheats.roll(block.number + 100);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams2);

        // Step 5: Slash the first deallocation to adjust pendingDiff to 0
        SlashingParams memory slashingParams1 = SlashingParams({
            operator: defaultOperator,
            operatorSetId: operatorSet1.id,
            strategies: defaultStrategies,
            wadsToSlash: 5e17.toArrayU256(),
            description: "Test slashing"
        });
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams1);

        // Step 6: Modify allocations again for operatorSet1 making an allocation and
        // overwriting/increasing the effectBlock
        // Note: this should revert but previously it would not prior to the bugfix
        AllocateParams[] memory newAllocateParams1 = _newAllocateParams(operatorSet1, 5000);
        cheats.prank(defaultOperator);
        cheats.expectRevert(ModificationAlreadyPending.selector);
        allocationManager.modifyAllocations(defaultOperator, newAllocateParams1);

        // Assert that the deallocationQueue is unordered for the 2 deallocations in queue
        _checkDeallocationQueueOrder(defaultOperator, defaultStrategies[0], 2);
    }

    function test_revert_allocateZeroMagnitude() public {
        // Allocate exact same magnitude as initial allocation (0)
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();
        allocateParams[0].newMagnitudes[0] = 0;

        cheats.expectRevert(SameMagnitude.selector);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
    }

    function test_revert_allocateSameMagnitude() public {
        // Allocate nonzero magnitude
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Warp to allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Attempt to allocate no magnitude (i.e. same magnitude)
        cheats.expectRevert(SameMagnitude.selector);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
    }

    function testFuzz_revert_insufficientAllocatableMagnitude(Randomness r) public rand(r) {
        // Allocate some magnitude
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Warp to allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Attempt to allocate more magnitude than the operator has
        // uint64 allocatedMag = allocateParams[0].newMagnitudes[0];
        allocateParams[0].newMagnitudes[0] = WAD + 1;
        cheats.expectRevert(InsufficientMagnitude.selector);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
    }

    function test_revert_allocateDeallocate_modificationPending() public {
        // Allocate
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Deallocate
        allocateParams[0].newMagnitudes[0] -= 1;
        cheats.expectRevert(ModificationAlreadyPending.selector);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
    }

    function test_revert_deallocateTwice_modificationPending() public {
        // Allocate
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Warp past allocation complete timestsamp
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate
        allocateParams[0].newMagnitudes[0] -= 1;
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Deallocate again -> expect revert
        cheats.expectRevert(ModificationAlreadyPending.selector);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
    }

    function test_revert_safeCastOverflow() public {
        // setup additional operatorSets for tests
        OperatorSet memory opSet1 = OperatorSet(defaultAVS, 1);
        _createOperatorSet(opSet1, defaultStrategies);
        _registerOperator(defaultOperator);
        _setAllocationDelay(defaultOperator, DEFAULT_OPERATOR_ALLOCATION_DELAY);
        _registerForOperatorSet(defaultOperator, opSet1);

        OperatorSet memory opSet2 = OperatorSet(defaultAVS, 2);
        _createOperatorSet(opSet2, defaultStrategies);
        _registerOperator(defaultOperator);
        _setAllocationDelay(defaultOperator, DEFAULT_OPERATOR_ALLOCATION_DELAY);
        _registerForOperatorSet(defaultOperator, opSet2);

        // 1. Allocate all available magnitude for the strategy (WAD)
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();
        allocateParams[0].newMagnitudes[0] = WAD;
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        assertEq(allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock), 0, "Allocatable magnitude should be 0");
        assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock), WAD, "Encumbered magnitude should be WAD");

        // 2. allocate to another operatorSet for the same strategy to reset encumberedMagnitude back to 0
        allocateParams[0].operatorSet = opSet1;
        allocateParams[0].newMagnitudes[0] = type(uint64).max - WAD + 1;
        cheats.prank(defaultOperator);
        cheats.expectRevert("SafeCast: value doesn't fit in 64 bits");
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // 3. after resetting encumberedMagnitude, attempt to allocate to opSet2 with WAD
        allocateParams[0].operatorSet = opSet2;
        allocateParams[0].newMagnitudes[0] = WAD;
        cheats.prank(defaultOperator);
        cheats.expectRevert(InsufficientMagnitude.selector);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // 4. after resetting encumberedMagnitude, attempt to allocate to opSet2 with 1
        allocateParams[0].operatorSet = opSet2;
        allocateParams[0].newMagnitudes[0] = 1;
        cheats.prank(defaultOperator);
        cheats.expectRevert(InsufficientMagnitude.selector);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
    }

    /// @notice Tests edge cases around allocation delay:
    /// 1. Set allocation delay to a value greater than ALLOCATION_CONFIGURATION_DELAY
    /// 2. Allocate magnitude before the configured delay is hit
    /// 3. Set allocation delay to a value less than ALLOCATION_CONFIGURATION_DELAY
    /// 4. Allocate magnitude after allocation in step 2 takes effect, but before the new delay is hit
    /// Validates that you should be able to allocate in step 4 since there is no other pending modifications
    function testFuzz_ShouldBeAbleToAllocateSoonerThanLastDelay(Randomness r) public rand(r) {
        uint32 firstDelay = r.Uint32(ALLOCATION_CONFIGURATION_DELAY, type(uint24).max);
        uint32 secondDelay = r.Uint32(1, ALLOCATION_CONFIGURATION_DELAY - 1);
        uint64 half = 0.5 ether;

        cheats.prank(defaultAVS);
        allocationManager.createOperatorSets(defaultAVS, CreateSetParams(1, defaultStrategies).toArray());

        cheats.startPrank(defaultOperator);

        allocationManager.setAllocationDelay(defaultOperator, firstDelay);

        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, half));

        // Validate storage - the `firstDelay` should not be applied yet
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 0, pendingDiff: int64(half), effectBlock: _defaultAllocEffectBlock()}),
            expectedMagnitudes: Magnitudes({encumbered: half, max: WAD, allocatable: WAD - half})
        });

        allocationManager.setAllocationDelay(defaultOperator, secondDelay);

        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, half + 1));

        cheats.stopPrank();

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({
                currentMagnitude: half,
                pendingDiff: int64(1),
                effectBlock: uint32(block.number + secondDelay)
            }),
            expectedMagnitudes: Magnitudes({encumbered: half + 1, max: WAD, allocatable: WAD - (half + 1)})
        });
    }

    /// @notice Allocates a random magnitude to the default operatorSet.
    /// Validates:
    /// 1. Storage is clear prior to allocation
    /// 2. Events are emitted
    /// 3. Allocation storage/introspection after allocation
    /// 4. Allocation storage/introspection after roll to allocation effect block
    function testFuzz_allocate_singleStrat_singleOperatorSet(Randomness r) public rand(r) {
        // Create allocation
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();

        // Save vars to check against
        uint64 magnitude = allocateParams[0].newMagnitudes[0];
        uint32 effectBlock = _defaultAllocEffectBlock();

        // Check that the operator has no allocated sets/strats before allocation
        OperatorSet[] memory allocatedSets = allocationManager.getAllocatedSets(defaultOperator);
        IStrategy[] memory allocatedStrats = allocationManager.getAllocatedStrategies(defaultOperator, defaultOperatorSet);
        assertEq(allocatedSets.length, 0, "should not have any allocated sets before allocation");
        assertEq(allocatedStrats.length, 0, "should not have any allocated strats before allocation");

        _checkAllocationEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            magnitude: magnitude,
            encumberedMagnitude: magnitude,
            effectBlock: effectBlock
        });

        // Allocate magnitude
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Check storage Prior to Completion

        // 1. Validate allocated sets and strategies
        allocatedSets = allocationManager.getAllocatedSets(defaultOperator);
        allocatedStrats = allocationManager.getAllocatedStrategies(defaultOperator, defaultOperatorSet);
        assertEq(allocatedSets.length, 1, "should have a single allocated set");
        assertEq(allocatedSets[0].key(), defaultOperatorSet.key(), "should be allocated to default set");
        assertEq(allocatedStrats.length, 1, "should have a single allocated strategy to default set");
        assertEq(address(allocatedStrats[0]), address(strategyMock), "should have allocated default strat");

        // 2. Validate allocation + info
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 0, pendingDiff: int128(uint128(magnitude)), effectBlock: effectBlock}),
            expectedMagnitudes: Magnitudes({encumbered: magnitude, max: WAD, allocatable: WAD - magnitude})
        });

        // 3. Check allocation and info after roll to completion
        cheats.roll(effectBlock);
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: magnitude, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: magnitude, max: WAD, allocatable: WAD - magnitude})
        });
    }

    /// @notice Allocates magnitude for a single strategy to multiple operatorSets
    /// Validates:
    /// 1. Events
    /// 2. Allocation storage/introspection after allocation
    /// 3. Allocation storage/introspection after roll to allocation effect block
    function testFuzz_allocate_singleStrat_multipleSets(Randomness r) public rand(r) {
        uint8 numOpSets = uint8(r.Uint256(1, FUZZ_MAX_OP_SETS));

        // Create and register for operator sets, each with a single default strategy
        OperatorSet[] memory operatorSets = r.OperatorSetArray(defaultAVS, numOpSets);
        AllocateParams[] memory allocateParams = _randAllocateParams_SingleMockStrategy(operatorSets);

        _createOperatorSets(operatorSets, defaultStrategies);
        _registerForOperatorSets(defaultOperator, operatorSets);

        // Save vars to check against
        uint32 effectBlock = _defaultAllocEffectBlock();
        uint64 usedMagnitude;
        for (uint i; i < allocateParams.length; ++i) {
            usedMagnitude += allocateParams[i].newMagnitudes[0];
        }

        // Validate events
        for (uint i; i < allocateParams.length; ++i) {
            // There is only one strategy in each allocateParams, so we don't need a nested for loop
            _checkAllocationEvents({
                operator: defaultOperator,
                operatorSet: operatorSets[i],
                strategy: strategyMock,
                magnitude: allocateParams[i].newMagnitudes[0],
                encumberedMagnitude: _encumberedMagnitudes[strategyMock] + allocateParams[i].newMagnitudes[0],
                effectBlock: effectBlock
            });
            _encumberedMagnitudes[strategyMock] += allocateParams[i].newMagnitudes[0];
        }

        // Allocate magnitude
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Check storage

        // 1. Sanity check number of allocated sets
        OperatorSet[] memory allocatedSets = allocationManager.getAllocatedSets(defaultOperator);
        assertEq(allocatedSets.length, numOpSets, "should have multiple allocated sets");

        // 2. Check storage after allocation
        for (uint i; i < allocateParams.length; ++i) {
            _checkAllocationStorage({
                operator: defaultOperator,
                operatorSet: operatorSets[i],
                strategy: strategyMock,
                expectedAllocation: Allocation({
                    currentMagnitude: 0,
                    pendingDiff: int128(uint128(allocateParams[i].newMagnitudes[0])),
                    effectBlock: effectBlock
                }),
                expectedMagnitudes: Magnitudes({
                    encumbered: _encumberedMagnitudes[strategyMock],
                    max: WAD,
                    allocatable: WAD - _encumberedMagnitudes[strategyMock]
                })
            });

            IStrategy[] memory allocatedStrats = allocationManager.getAllocatedStrategies(defaultOperator, operatorSets[i]);
            assertEq(allocatedStrats.length, 1, "should have a single allocated strategy to each set");
            assertEq(address(allocatedStrats[0]), address(strategyMock), "should have allocated default strat");
            assertEq(allocatedSets[i].key(), operatorSets[i].key(), "should be allocated to expected set");
        }

        // 3. Check storage after roll to completion
        cheats.roll(effectBlock);
        for (uint i; i < allocateParams.length; ++i) {
            _checkAllocationStorage({
                operator: defaultOperator,
                operatorSet: operatorSets[i],
                strategy: strategyMock,
                expectedAllocation: Allocation({currentMagnitude: allocateParams[i].newMagnitudes[0], pendingDiff: 0, effectBlock: 0}),
                expectedMagnitudes: Magnitudes({
                    encumbered: _encumberedMagnitudes[strategyMock],
                    max: WAD,
                    allocatable: WAD - _encumberedMagnitudes[strategyMock]
                })
            });
        }
    }

    /// @notice Allocates once, warps to allocation effect block, then allocates again
    /// Validates:
    /// 1. Events for each allocation
    /// 2. Allocation storage/introspection immediately after each allocation
    function testFuzz_allocateMultipleTimes(Randomness r) public rand(r) {
        uint64 firstAlloc = r.Uint64(1, WAD - 1);
        uint64 secondAlloc = r.Uint64(firstAlloc + 1, WAD);

        // Validate events
        _checkAllocationEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            magnitude: firstAlloc,
            encumberedMagnitude: firstAlloc,
            effectBlock: _defaultAllocEffectBlock()
        });

        // Allocate magnitude
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, firstAlloc);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 0, pendingDiff: int64(firstAlloc), effectBlock: _defaultAllocEffectBlock()}),
            expectedMagnitudes: Magnitudes({encumbered: firstAlloc, max: WAD, allocatable: WAD - firstAlloc})
        });

        // Warp to allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Allocate magnitude again
        allocateParams = _newAllocateParams(defaultOperatorSet, secondAlloc);

        _checkAllocationEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            magnitude: secondAlloc,
            encumberedMagnitude: secondAlloc,
            effectBlock: _defaultAllocEffectBlock()
        });

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Check storage
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({
                currentMagnitude: firstAlloc,
                pendingDiff: int64(secondAlloc - firstAlloc),
                effectBlock: _defaultAllocEffectBlock()
            }),
            expectedMagnitudes: Magnitudes({encumbered: secondAlloc, max: WAD, allocatable: WAD - secondAlloc})
        });
    }

    /// Allocates maximum magnitude to multiple strategies for the same operatorSet
    /// Validates that encumbered magnitude is max for each strategy
    function testFuzz_allocateMaxToMultipleStrategies(Randomness r) public rand(r) {
        uint numStrats = r.Uint256(2, FUZZ_MAX_STRATS);

        OperatorSet memory operatorSet = OperatorSet(defaultAVS, r.Uint32());
        IStrategy[] memory strategies = r.StrategyArray(numStrats);

        _createOperatorSet(operatorSet, strategies);
        _registerForOperatorSet(defaultOperator, operatorSet);

        for (uint i; i < numStrats; ++i) {
            _checkAllocationEvents({
                operator: defaultOperator,
                operatorSet: operatorSet,
                strategy: strategies[i],
                magnitude: WAD,
                encumberedMagnitude: WAD,
                effectBlock: _defaultAllocEffectBlock()
            });
        }

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(
            defaultOperator,
            AllocateParams({operatorSet: operatorSet, strategies: strategies, newMagnitudes: WAD.toArrayU64(numStrats)}).toArray()
        );

        for (uint i; i < numStrats; ++i) {
            assertEq(WAD, allocationManager.getEncumberedMagnitude(defaultOperator, strategies[i]), "encumberedMagnitude not max");
        }
    }

    /// Allocates to `firstMod` magnitude and then deallocate to `secondMod` magnitude
    /// Validates:
    /// 1. Events are valid for the allocation and deallocation
    /// 2. Storage after the allocation is made
    /// 3. Storage after the deallocation is made
    /// 4. Storage after the deallocation effect block is hit
    /// 5. Storage after the deallocation queue is cleared (specifically encumbered mag is decreased)
    function testFuzz_allocate_deallocate_whenRegistered(Randomness r) public rand(r) {
        // Bound allocation and deallocation
        uint64 firstMod = r.Uint64(1, WAD);
        uint64 secondMod = r.Uint64(0, firstMod - 1);

        // Allocate magnitude to default registered set
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, firstMod);

        _checkAllocationEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            magnitude: firstMod,
            encumberedMagnitude: firstMod,
            effectBlock: _defaultAllocEffectBlock()
        });

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Warp to allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate
        allocateParams = _newAllocateParams(defaultOperatorSet, secondMod);

        _checkDeallocationEvent({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            magnitude: secondMod,
            effectBlock: uint32(block.number + DEALLOCATION_DELAY + 1)
        });

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Check storage after dealloc
        uint32 effectBlock = uint32(block.number + DEALLOCATION_DELAY + 1);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({
                currentMagnitude: firstMod,
                pendingDiff: -int128(uint128(firstMod - secondMod)),
                effectBlock: effectBlock
            }),
            expectedMagnitudes: Magnitudes({encumbered: firstMod, max: WAD, allocatable: WAD - firstMod})
        });

        // Check storage after roll to completion
        cheats.roll(effectBlock);
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: secondMod, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: secondMod, max: WAD, allocatable: WAD - secondMod})
        });

        // Check storage after clearing deallocation queue
        allocationManager.clearDeallocationQueue(defaultOperator, strategyMock.toArray(), uint16(1).toArrayU16());
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: secondMod, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: secondMod, max: WAD, allocatable: WAD - secondMod})
        });
    }

    /// Allocates to an operatorSet, then fully deallocates after the strategy is removed from the set.
    /// Validates that the deallocation takes effect immediately after the strategy is removed
    function test_allocate_removeStrategyFromSet_fullyDeallocate() public {
        // Allocate
        AllocateParams[] memory allocateParams = _randAllocateParams_SingleMockStrategy(defaultOperatorSet.toArray());
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Remove strategy from operatorSet
        cheats.prank(defaultAVS);
        allocationManager.removeStrategiesFromOperatorSet(defaultAVS, defaultOperatorSet.id, defaultStrategies);

        // Deallocate All Instantly
        AllocateParams[] memory deallocateParams = allocateParams;
        deallocateParams[0].newMagnitudes[0] = 0;

        // We check the allocation event and not the deallocation event since the encumbered mag is updated too!
        _checkAllocationEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            magnitude: 0,
            encumberedMagnitude: 0,
            effectBlock: uint32(block.number)
        });

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 0, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: 0, max: WAD, allocatable: WAD})
        });
    }

    /// Allocates to an operatorSet, deallocates, then removes a strategy from the operatorSet
    /// Validates that:
    /// 1. The deallocation still completes at its expected time
    function testFuzz_allocate_deallocate_removeStrategyFromSet(Randomness r) public {
        // Allocate
        AllocateParams[] memory allocateParams = _randAllocateParams_SingleMockStrategy(defaultOperatorSet.toArray());
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate
        AllocateParams[] memory deallocateParams = r.DeallocateParams(allocateParams);
        uint32 deallocEffectBlock = uint32(block.number + DEALLOCATION_DELAY + 1);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams);

        // Remove strategy from operatorSet
        cheats.prank(defaultAVS);
        allocationManager.removeStrategiesFromOperatorSet(defaultAVS, defaultOperatorSet.id, defaultStrategies);

        // Roll to just before deallocation complete block & clear deallocation queue for sanity
        cheats.roll(deallocEffectBlock - 1);
        allocationManager.clearDeallocationQueue(defaultOperator, strategyMock.toArray(), _maxNumToClear());

        int128 expectedDiff = -int128(uint128(allocateParams[0].newMagnitudes[0] - deallocateParams[0].newMagnitudes[0]));
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({
                currentMagnitude: allocateParams[0].newMagnitudes[0],
                pendingDiff: expectedDiff,
                effectBlock: deallocEffectBlock
            }),
            expectedMagnitudes: Magnitudes({
                encumbered: allocateParams[0].newMagnitudes[0],
                max: WAD,
                allocatable: WAD - allocateParams[0].newMagnitudes[0]
            })
        });

        // Roll to deallocation complete block
        cheats.roll(deallocEffectBlock);

        // Note that the encumbered mag hasn't been updated since we haven't cleared the deallocaction queue!
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: deallocateParams[0].newMagnitudes[0], pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: deallocateParams[0].newMagnitudes[0],
                max: WAD,
                allocatable: WAD - deallocateParams[0].newMagnitudes[0]
            })
        });
    }

    /// Allocates to an operator set, then fully deallocates when not registered to the set.
    /// Validates that:
    /// 1. Events are properly emitted post instantaneous deallocation
    /// 2. The deallocation is instant & can be reallocated immediately
    /// 3. Storage/introspection post combined deallocation/allocation
    function testFuzz_allocate_fullyDeallocate_reallocate_WhenNotRegistered(Randomness r) public rand(r) {
        // Bound allocation and deallocation
        uint64 firstMod = r.Uint64(1, WAD);

        // Create new operator sets that the operator is not registered for
        OperatorSet memory operatorSetA = _createOperatorSet(OperatorSet(defaultAVS, r.Uint32()), defaultStrategies);
        OperatorSet memory operatorSetB = _createOperatorSet(OperatorSet(defaultAVS, r.Uint32()), defaultStrategies);

        // Allocate magnitude to operator set
        AllocateParams[] memory allocateParams = _newAllocateParams(operatorSetA, firstMod);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Warp to allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate instantly and reallocate all magnitude to second operator set
        allocateParams = new AllocateParams[](2);
        allocateParams[0] = _newAllocateParams(operatorSetA, 0)[0];
        allocateParams[1] = _newAllocateParams(operatorSetB, firstMod)[0];

        // We check the allocation event and not the deallocation event since
        // encumbered magnitude is also updated here
        _checkAllocationEvents({
            operator: defaultOperator,
            operatorSet: operatorSetA,
            strategy: strategyMock,
            magnitude: 0,
            encumberedMagnitude: 0,
            effectBlock: uint32(block.number) // Instant deallocation
        });
        _checkAllocationEvents({
            operator: defaultOperator,
            operatorSet: operatorSetB,
            strategy: strategyMock,
            magnitude: firstMod,
            encumberedMagnitude: firstMod,
            effectBlock: _defaultAllocEffectBlock()
        });

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Check storage after deallocation
        // Check operator set A
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: operatorSetA,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 0, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: firstMod, max: WAD, allocatable: WAD - firstMod}) // This is from opsetB
        });

        // Check operator set B
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: operatorSetB,
            strategy: strategyMock,
            expectedAllocation: Allocation({
                currentMagnitude: 0,
                pendingDiff: int128(uint128(firstMod)),
                effectBlock: _defaultAllocEffectBlock()
            }),
            expectedMagnitudes: Magnitudes({encumbered: firstMod, max: WAD, allocatable: WAD - firstMod})
        });
    }

    /// Allocates all magnitude to a single strategy across multiple operatorSets. Deallocates fully, and then reallocates
    /// Validates:
    /// 1. Events are emitted for the allocation, deallocation, and reallocation (including the deallocation queue clear)
    /// 2. Stake is fully allocated & encumbered mag used up
    /// 3. Stake can be reallocated after the deallocation delay
    function testFuzz_allocate_fromClearedDeallocQueue(Randomness r) public rand(r) {
        uint numOpSets = r.Uint256(1, FUZZ_MAX_OP_SETS);

        // Create multiple operator sets, register, and allocate to each. Ensure all magnitude is fully allocated.
        OperatorSet[] memory deallocSets = r.OperatorSetArray(defaultAVS, numOpSets);
        _createOperatorSets(deallocSets, defaultStrategies);
        _registerForOperatorSets(defaultOperator, deallocSets);
        AllocateParams[] memory allocateParams = _randAllocateParams_SingleMockStrategy_AllocAll(deallocSets);

        for (uint i; i < allocateParams.length; ++i) {
            // There is only one strategy each allocateParams, so we don't need a nested for loop
            _checkAllocationEvents({
                operator: defaultOperator,
                operatorSet: allocateParams[i].operatorSet,
                strategy: strategyMock,
                magnitude: allocateParams[i].newMagnitudes[0],
                encumberedMagnitude: _encumberedMagnitudes[strategyMock] + allocateParams[i].newMagnitudes[0],
                effectBlock: _defaultAllocEffectBlock()
            });
            _encumberedMagnitudes[strategyMock] += allocateParams[i].newMagnitudes[0];
        }

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        assertEq(
            allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock),
            0,
            "operator should not have any remaining allocatable magnitude"
        );

        // Move forward to allocation completion
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate fully from each operator set
        AllocateParams[] memory deallocateParams = _newAllocateParams(deallocSets, 0);

        for (uint i; i < numOpSets; ++i) {
            _checkDeallocationEvent({
                operator: defaultOperator,
                operatorSet: deallocSets[i],
                strategy: strategyMock,
                magnitude: 0,
                effectBlock: uint32(block.number + DEALLOCATION_DELAY + 1)
            });
        }

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams);

        assertEq(
            allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock),
            0,
            "operator should still not have any allocatable magnitude"
        );

        // Move forward to deallocation completion
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);

        // Check that we now have sufficient allocatable magnitude
        assertEq(
            allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock), WAD, "operator should have all magnitude allocatable"
        );

        // Create and register for a new operator set with the same default strategy.
        // If we try to allocate to this new set, it should clear the deallocation queue,
        // allowing all magnitude to be allocated
        OperatorSet memory finalOpSet = _createOperatorSet(OperatorSet(defaultAVS, r.Uint32()), defaultStrategies);
        _registerForOperatorSet(defaultOperator, finalOpSet);
        AllocateParams[] memory finalAllocParams = _newAllocateParams(finalOpSet, WAD);

        _checkClearDeallocationQueueEvents({operator: defaultOperator, strategy: strategyMock, encumberedMagnitude: 0});

        _checkAllocationEvents({
            operator: defaultOperator,
            operatorSet: finalOpSet,
            strategy: strategyMock,
            magnitude: WAD,
            encumberedMagnitude: WAD,
            effectBlock: _defaultAllocEffectBlock()
        });

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, finalAllocParams);

        // Check that all magnitude will be allocated to the new set, and each prior set
        // has a zeroed-out allocation
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: finalOpSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({
                currentMagnitude: 0,
                pendingDiff: int128(uint128(WAD)),
                effectBlock: _defaultAllocEffectBlock()
            }),
            expectedMagnitudes: Magnitudes({encumbered: WAD, max: WAD, allocatable: 0})
        });
    }

    /// Allocates all mag and then deallocates all mag
    /// Validates
    /// 1. Events for the deallocation
    /// 2. Storage after deallocation
    /// 3. Storage after clearing the deallocation queue
    function test_deallocate_all() public {
        // Allocate all
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, WAD);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Warp to allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate all
        allocateParams[0].newMagnitudes[0] = 0;

        _checkDeallocationEvent({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            magnitude: 0,
            effectBlock: uint32(block.number + DEALLOCATION_DELAY + 1)
        });

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Warp to completion and clear deallocation queue
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);
        allocationManager.clearDeallocationQueue(defaultOperator, defaultStrategies, uint16(1).toArrayU16());

        // Check storage
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 0, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: 0, max: WAD, allocatable: WAD})
        });
    }

    /// Allocates, deallocates, and then clears the deallocation queue. Multiple strategies & sets in a single operatorSet
    /// Validates:
    /// 1. Events for allocation, deallocation, and deallocation queue clear
    /// 2. Storage after allocation & after allocation effect block
    /// 3. Storage after deallocation & after deallocation effect block
    function testFuzz_lifecycle_allocate_deallocate_MultipleSetsAndStrats(Randomness r) public rand(r) {
        uint numAllocations = r.Uint256(2, FUZZ_MAX_ALLOCATIONS);
        uint numStrats = r.Uint256(2, FUZZ_MAX_STRATS);

        AllocateParams[] memory allocateParams = r.AllocateParams(defaultAVS, numAllocations, numStrats);
        AllocateParams[] memory deallocateParams = r.DeallocateParams(allocateParams);
        CreateSetParams[] memory createSetParams = r.CreateSetParams(allocateParams);

        cheats.prank(defaultAVS);
        allocationManager.createOperatorSets(defaultAVS, createSetParams);

        for (uint i = 0; i < allocateParams.length; i++) {
            _registerForOperatorSet(defaultOperator, allocateParams[i].operatorSet);
        }

        // Allocate
        for (uint i; i < allocateParams.length; ++i) {
            for (uint j; j < allocateParams[i].strategies.length; ++j) {
                _checkAllocationEvents({
                    operator: defaultOperator,
                    operatorSet: allocateParams[i].operatorSet,
                    strategy: allocateParams[i].strategies[j],
                    magnitude: allocateParams[i].newMagnitudes[j],
                    encumberedMagnitude: allocateParams[i].newMagnitudes[j],
                    effectBlock: _defaultAllocEffectBlock()
                });
            }
        }

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Check storage after allocation
        for (uint i; i < allocateParams.length; ++i) {
            for (uint j = 0; j < allocateParams[i].strategies.length; j++) {
                _checkAllocationStorage({
                    operator: defaultOperator,
                    operatorSet: allocateParams[i].operatorSet,
                    strategy: allocateParams[i].strategies[j],
                    expectedAllocation: Allocation({
                        currentMagnitude: 0,
                        pendingDiff: int128(uint128(allocateParams[i].newMagnitudes[j])),
                        effectBlock: _defaultAllocEffectBlock()
                    }),
                    expectedMagnitudes: Magnitudes({
                        encumbered: allocateParams[i].newMagnitudes[j],
                        max: WAD,
                        allocatable: WAD - allocateParams[i].newMagnitudes[j]
                    })
                });
            }
        }

        // Warp to allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Check storage after roll to completion
        for (uint i; i < allocateParams.length; ++i) {
            for (uint j = 0; j < allocateParams[i].strategies.length; j++) {
                _checkAllocationStorage({
                    operator: defaultOperator,
                    operatorSet: allocateParams[i].operatorSet,
                    strategy: allocateParams[i].strategies[j],
                    expectedAllocation: Allocation({currentMagnitude: allocateParams[i].newMagnitudes[j], pendingDiff: 0, effectBlock: 0}),
                    expectedMagnitudes: Magnitudes({
                        encumbered: allocateParams[i].newMagnitudes[j],
                        max: WAD,
                        allocatable: WAD - allocateParams[i].newMagnitudes[j]
                    })
                });
            }
        }

        // Deallocate

        for (uint i; i < deallocateParams.length; ++i) {
            for (uint j = 0; j < deallocateParams[i].strategies.length; j++) {
                _checkDeallocationEvent({
                    operator: defaultOperator,
                    operatorSet: deallocateParams[i].operatorSet,
                    strategy: deallocateParams[i].strategies[j],
                    magnitude: deallocateParams[i].newMagnitudes[j],
                    effectBlock: uint32(block.number + DEALLOCATION_DELAY + 1)
                });
            }
        }

        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams);

        for (uint i; i < allocateParams.length; ++i) {
            for (uint j = 0; j < allocateParams[i].strategies.length; j++) {
                int128 expectedDiff = -int128(uint128(allocateParams[i].newMagnitudes[j] - deallocateParams[i].newMagnitudes[j]));
                _checkAllocationStorage({
                    operator: defaultOperator,
                    operatorSet: deallocateParams[i].operatorSet,
                    strategy: deallocateParams[i].strategies[j],
                    expectedAllocation: Allocation({
                        currentMagnitude: allocateParams[i].newMagnitudes[j],
                        pendingDiff: expectedDiff,
                        effectBlock: uint32(block.number + DEALLOCATION_DELAY + 1)
                    }),
                    expectedMagnitudes: Magnitudes({
                        encumbered: allocateParams[i].newMagnitudes[j],
                        max: WAD,
                        allocatable: WAD - allocateParams[i].newMagnitudes[j]
                    })
                });
            }
        }

        // Warp to deallocation complete block
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);
        for (uint i; i < allocateParams.length; ++i) {
            for (uint j = 0; j < allocateParams[i].strategies.length; j++) {
                _checkAllocationStorage({
                    operator: defaultOperator,
                    operatorSet: deallocateParams[i].operatorSet,
                    strategy: allocateParams[i].strategies[j],
                    expectedAllocation: Allocation({
                        currentMagnitude: deallocateParams[i].newMagnitudes[j],
                        pendingDiff: 0,
                        effectBlock: 0
                    }),
                    expectedMagnitudes: Magnitudes({
                        encumbered: deallocateParams[i].newMagnitudes[j],
                        max: WAD,
                        allocatable: WAD - deallocateParams[i].newMagnitudes[j]
                    })
                });
            }
        }
    }
}

contract AllocationManagerUnitTests_ClearDeallocationQueue is AllocationManagerUnitTests {
    using ArrayLib for *;

    /// -----------------------------------------------------------------------
    /// clearDeallocationQueue()
    /// -----------------------------------------------------------------------

    function test_revert_paused() public {
        allocationManager.pause(2**PAUSED_MODIFY_ALLOCATIONS);
        cheats.expectRevert(IPausable.CurrentlyPaused.selector);
        allocationManager.clearDeallocationQueue(defaultOperator, new IStrategy[](0), new uint16[](0));
    }

    function test_revert_arrayMismatch() public {
        IStrategy[] memory strategies = new IStrategy[](1);
        uint16[] memory numToClear = new uint16[](2);

        cheats.expectRevert(InputArrayLengthMismatch.selector);
        allocationManager.clearDeallocationQueue(defaultOperator, strategies, numToClear);
    }

    /// @notice Allocates magnitude to an operator and then
    /// - Clears deallocation queue when only an allocation exists
    /// - Clears deallocation queue when the alloc can be completed - asserts emit has been emitted
    /// - Validates storage after the second clear
    function testFuzz_allocate(Randomness r) public rand(r) {
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();

        // Allocate magnitude
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Attempt to clear queue, assert no events emitted
        allocationManager.clearDeallocationQueue(defaultOperator, defaultStrategies, _maxNumToClear());
        Vm.Log[] memory entries = vm.getRecordedLogs();
        assertEq(0, entries.length, "should not have emitted any events");

        // Warp to allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Clear queue - this is a noop
        allocationManager.clearDeallocationQueue(defaultOperator, defaultStrategies, _maxNumToClear());
        entries = vm.getRecordedLogs();
        assertEq(0, entries.length, "should not have emitted any events 2");

        // Validate allocation is no longer pending
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: allocateParams[0].newMagnitudes[0], pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: allocateParams[0].newMagnitudes[0],
                max: WAD,
                allocatable: WAD - allocateParams[0].newMagnitudes[0]
            })
        });
    }

    /// @notice Allocates magnitude to an operator registered for some operator sets, and then
    /// - Clears deallocation queue when nothing can be completed
    /// - After the first clear, asserts the allocation info takes into account the deallocation
    /// - Clears deallocation queue when the dealloc can be completed
    /// - Assert events & validates storage after the deallocateParams are completed
    function testFuzz_allocate_deallocate(Randomness r) public rand(r) {
        // Generate a random allocation and subsequent deallocation from the default operator set
        (AllocateParams[] memory allocateParams, AllocateParams[] memory deallocateParams) =
            _randAllocAndDeallocParams_SingleMockStrategy(defaultOperatorSet.toArray());

        // Allocate
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // Roll to allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate
        _checkDeallocationEvent({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            magnitude: deallocateParams[0].newMagnitudes[0],
            effectBlock: uint32(block.number + DEALLOCATION_DELAY + 1)
        });
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, deallocateParams);

        // Clear queue - since we have not rolled forward, this should be a no-op
        allocationManager.clearDeallocationQueue(defaultOperator, defaultStrategies, _maxNumToClear());

        // Validate storage - encumbered magnitude should just be allocateParams (we only have 1 allocation)
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({
                currentMagnitude: allocateParams[0].newMagnitudes[0],
                pendingDiff: -int128(uint128(allocateParams[0].newMagnitudes[0] - deallocateParams[0].newMagnitudes[0])),
                effectBlock: uint32(block.number + DEALLOCATION_DELAY + 1)
            }),
            expectedMagnitudes: Magnitudes({
                encumbered: allocateParams[0].newMagnitudes[0],
                max: WAD,
                allocatable: WAD - allocateParams[0].newMagnitudes[0]
            })
        });

        // Warp to deallocation complete block
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);

        // Clear queue
        _checkClearDeallocationQueueEvents({
            operator: defaultOperator,
            strategy: strategyMock,
            encumberedMagnitude: deallocateParams[0].newMagnitudes[0]
        });
        allocationManager.clearDeallocationQueue(defaultOperator, defaultStrategies, _maxNumToClear());

        // Validate storage - encumbered magnitude should just be deallocateParams (we only have 1 deallocation)
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: deallocateParams[0].newMagnitudes[0], pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: deallocateParams[0].newMagnitudes[0],
                max: WAD,
                allocatable: WAD - deallocateParams[0].newMagnitudes[0]
            })
        });
    }

    /// Allocates, deallocates, and then allocates again. Asserts that
    /// - The deallocation does not block state updates from the second allocation, even though the allocation has an earlier
    ///   effect block
    function test_allocate_deallocate_allocate() public {
        // Allocate half of mag to default operator set
        AllocateParams[] memory firstAllocation = _newAllocateParams(defaultOperatorSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, firstAllocation);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate half from default operator set
        uint32 deallocationEffectBlock = uint32(block.number + DEALLOCATION_DELAY + 1);
        AllocateParams[] memory firstDeallocation = _newAllocateParams(defaultOperatorSet, 25e16);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, firstDeallocation);
        Allocation memory allocation = allocationManager.getAllocation(defaultOperator, defaultOperatorSet, strategyMock);
        assertEq(deallocationEffectBlock, allocation.effectBlock, "effect block not correct");

        // Create and register for a new operator set
        OperatorSet memory newOperatorSet = _createOperatorSet(OperatorSet(defaultAVS, random().Uint32()), defaultStrategies);
        _registerForOperatorSet(defaultOperator, newOperatorSet);

        // Allocate 33e16 mag to new operator set
        uint32 allocationEffectBlock = _defaultAllocEffectBlock();
        AllocateParams[] memory secondAllocation = _newAllocateParams(newOperatorSet, 33e16);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, secondAllocation);
        allocation = allocationManager.getAllocation(defaultOperator, newOperatorSet, strategyMock);
        assertEq(allocationEffectBlock, allocation.effectBlock, "effect block not correct");

        // Warp to allocation effect block & clear the queue - clearing is a noop here
        cheats.roll(allocationEffectBlock);
        allocationManager.clearDeallocationQueue(defaultOperator, defaultStrategies, _maxNumToClear());

        // Validate `getAllocatableMagnitude`. Allocatable magnitude should be the difference between the max magnitude and the encumbered magnitude
        uint64 allocatableMagnitude = allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock);
        assertEq(WAD - 33e16 - 5e17, allocatableMagnitude, "allocatableMagnitude not correct");

        // Validate that we can allocate again for opset2. This should not revert
        AllocateParams[] memory thirdAllocation = _newAllocateParams(newOperatorSet, 10e16);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, thirdAllocation);

        // Warp & validate deallocation
        cheats.roll(deallocationEffectBlock);
        _checkClearDeallocationQueueEvents({operator: defaultOperator, strategy: strategyMock, encumberedMagnitude: 58e16});
        allocationManager.clearDeallocationQueue(defaultOperator, defaultStrategies, _maxNumToClear());
    }

    /// Allocates to opset1, allocates to opset2, deallocates from opset1. Asserts that the allocation, which has a higher
    /// effect block is not blocking the deallocation.
    /// The allocs/deallocs looks like
    /// 1. (allocation, opSet2, mag: 5e17, effectBlock: 50th day)
    /// 2. (deallocation, opSet1, mag: 0, effectBlock: 42.5 day)
    ///
    /// The deallocation queue looks like
    /// 1. (deallocation, opSet1, mag: 0, effectBlock: 42.5 day)
    function test_regression_deallocationNotBlocked() public {
        // Set allocation delay to be longer than the deallocation delay
        uint32 allocationDelay = DEALLOCATION_DELAY * 2;
        cheats.prank(defaultOperator);
        allocationManager.setAllocationDelay(defaultOperator, allocationDelay);
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);
        (, uint32 storedDelay) = allocationManager.getAllocationDelay(defaultOperator);
        assertEq(allocationDelay, storedDelay, "allocation delay not valid");

        // Allocate half of mag to default operator set
        AllocateParams[] memory firstAllocation = _newAllocateParams(defaultOperatorSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, firstAllocation);
        cheats.roll(block.number + allocationDelay);

        // Create and register for a second operator set
        OperatorSet memory newOperatorSet = _createOperatorSet(OperatorSet(defaultAVS, random().Uint32()), defaultStrategies);
        _registerForOperatorSet(defaultOperator, newOperatorSet);

        // Allocate half of mag to opset2
        AllocateParams[] memory secondAllocation = _newAllocateParams(newOperatorSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, secondAllocation);

        uint32 allocationEffectBlock = uint32(block.number + allocationDelay);
        Allocation memory allocation = allocationManager.getAllocation(defaultOperator, newOperatorSet, strategyMock);
        assertEq(allocationEffectBlock, allocation.effectBlock, "effect block not correct");

        // Deallocate all from opSet1
        uint32 deallocationEffectBlock = uint32(block.number + DEALLOCATION_DELAY + 1);
        AllocateParams[] memory firstDeallocation = _newAllocateParams(defaultOperatorSet, 0);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, firstDeallocation);
        allocation = allocationManager.getAllocation(defaultOperator, defaultOperatorSet, strategyMock);
        assertEq(deallocationEffectBlock, allocation.effectBlock, "effect block not correct");

        // Warp to deallocation effect block & clear the queue
        cheats.roll(deallocationEffectBlock);
        allocationManager.clearDeallocationQueue(defaultOperator, defaultStrategies, _maxNumToClear());

        // At this point, we should be able to allocate again to opSet1 AND have only 5e17 encumbered magnitude
        assertEq(5e17, allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock), "encumbered magnitude not correct");
        AllocateParams[] memory thirdAllocation = _newAllocateParams(defaultOperatorSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, thirdAllocation);
    }
}

contract AllocationManagerUnitTests_SetAllocationDelay is AllocationManagerUnitTests {
    /// -----------------------------------------------------------------------
    /// setAllocationDelay() + getAllocationDelay()
    /// -----------------------------------------------------------------------
    /// @dev Thrown when the caller is not allowed to call a function on behalf of an account.
    error InvalidPermissions();

    address operatorToSet = address(0x1);

    function setUp() public override {
        AllocationManagerUnitTests.setUp();
        _registerOperator(operatorToSet);
    }

    function test_revert_callerNotOperator() public {
        delegationManagerMock.setIsOperator(operatorToSet, false);
        cheats.prank(operatorToSet);
        cheats.expectRevert(InvalidOperator.selector);
        allocationManager.setAllocationDelay(operatorToSet, 1);
    }

    function test_revert_callerNotAuthorized() public {
        cheats.expectRevert(InvalidPermissions.selector);
        allocationManager.setAllocationDelay(operatorToSet, 1);
    }

    function test_regression_boundary() public {
        cheats.prank(operatorToSet);
        allocationManager.setAllocationDelay(operatorToSet, 0);

        // Warp to the allocation config delay - we should not be set yet
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY);
        (bool isSet, uint32 delay) = allocationManager.getAllocationDelay(operatorToSet);
        assertFalse(isSet, "isSet should not be set");

        // Warp to the next block - we should be set now
        cheats.roll(block.number + 1);
        (isSet, delay) = allocationManager.getAllocationDelay(operatorToSet);
        assertTrue(isSet, "isSet should be set");
    }

    function testFuzz_setDelay(Randomness r) public rand(r) {
        uint32 delay = r.Uint32(0, type(uint32).max);

        // Set delay
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit AllocationDelaySet(operatorToSet, delay, uint32(block.number + ALLOCATION_CONFIGURATION_DELAY + 1));
        cheats.prank(operatorToSet);
        allocationManager.setAllocationDelay(operatorToSet, delay);

        // Check values after set
        (bool isSet, uint32 returnedDelay) = allocationManager.getAllocationDelay(operatorToSet);
        assertFalse(isSet, "isSet should not be set");
        assertEq(0, returnedDelay, "returned delay should be 0");

        // Warp to effect block
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);

        // Check values after config delay
        (isSet, returnedDelay) = allocationManager.getAllocationDelay(operatorToSet);
        assertTrue(isSet, "isSet should be set");
        assertEq(delay, returnedDelay, "delay not set");
    }

    function test_fuzz_setDelay_multipleTimesWithinConfigurationDelay(Randomness r) public rand(r) {
        uint32 firstDelay = r.Uint32(1, type(uint32).max);
        uint32 secondDelay = r.Uint32(1, type(uint32).max);

        // Set delay
        cheats.prank(operatorToSet);
        allocationManager.setAllocationDelay(operatorToSet, firstDelay);

        // Warp just before effect block
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY);

        // Set delay again
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit AllocationDelaySet(operatorToSet, secondDelay, uint32(block.number + ALLOCATION_CONFIGURATION_DELAY + 1));
        cheats.prank(operatorToSet);
        allocationManager.setAllocationDelay(operatorToSet, secondDelay);

        // Warp to effect block of first delay
        cheats.roll(block.number + 1);

        // Assert that the delay is still not set
        (bool isSet, uint32 returnedDelay) = allocationManager.getAllocationDelay(operatorToSet);
        assertFalse(isSet, "isSet should not be set");
        assertEq(0, returnedDelay, "returned delay should be 0");

        // Warp to effect block of second delay
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);
        (isSet, returnedDelay) = allocationManager.getAllocationDelay(operatorToSet);
        assertTrue(isSet, "isSet should be set");
        assertEq(secondDelay, returnedDelay, "delay not set");
    }

    function testFuzz_multipleDelays(Randomness r) public rand(r) {
        uint32 firstDelay = r.Uint32(1, type(uint32).max);
        uint32 secondDelay = r.Uint32(1, type(uint32).max);

        // Set delay
        cheats.prank(operatorToSet);
        allocationManager.setAllocationDelay(operatorToSet, firstDelay);

        // Warp to effect block of first delay
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);

        // Set delay again
        cheats.prank(operatorToSet);
        allocationManager.setAllocationDelay(operatorToSet, secondDelay);

        // Assert that first delay is set
        (bool isSet, uint32 returnedDelay) = allocationManager.getAllocationDelay(operatorToSet);
        assertTrue(isSet, "isSet should be set");
        assertEq(firstDelay, returnedDelay, "delay not set");

        // Warp to effect block of second delay
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);

        // Check values after second delay
        (isSet, returnedDelay) = allocationManager.getAllocationDelay(operatorToSet);
        assertTrue(isSet, "isSet should be set");
        assertEq(secondDelay, returnedDelay, "delay not set");
    }

    function testFuzz_setDelay_DMCaller(Randomness r) public rand(r) {
        uint32 delay = r.Uint32(1, type(uint32).max);

        cheats.prank(address(delegationManagerMock));
        allocationManager.setAllocationDelay(operatorToSet, delay);

        // The allocation delay is set immediately
        (bool isSet, uint32 returnedDelay) = allocationManager.getAllocationDelay(operatorToSet);
        assertTrue(isSet, "isSet should be set");
        assertEq(delay, returnedDelay, "delay not set");
    }
}

contract AllocationManagerUnitTests_registerForOperatorSets is AllocationManagerUnitTests {
    using ArrayLib for *;

    RegisterParams defaultRegisterParams;

    function setUp() public override {
        AllocationManagerUnitTests.setUp();
        defaultRegisterParams = RegisterParams(defaultAVS, defaultOperatorSet.id.toArrayU32(), "");
    }

    function test_registerForOperatorSets_Paused() public {
        allocationManager.pause(2**PAUSED_OPERATOR_SET_REGISTRATION_AND_DEREGISTRATION);
        cheats.expectRevert(IPausable.CurrentlyPaused.selector);
        allocationManager.registerForOperatorSets(defaultOperator, defaultRegisterParams);
    }

    function testFuzz_registerForOperatorSets_InvalidOperator_x(Randomness r) public rand(r) {
        address operator = r.Address();
        cheats.prank(operator);
        cheats.expectRevert(InvalidOperator.selector);
        allocationManager.registerForOperatorSets(operator, defaultRegisterParams);
    }

    function testFuzz_registerForOperatorSets_InvalidOperatorSet(Randomness r) public rand(r) {
        cheats.prank(defaultOperator);
        cheats.expectRevert(InvalidOperatorSet.selector);
        defaultRegisterParams.operatorSetIds[0] = 1; // invalid id
        allocationManager.registerForOperatorSets(defaultOperator, defaultRegisterParams); // invalid id
    }

    function testFuzz_registerForOperatorSets_AlreadyMemberOfSet(Randomness r) public rand(r) {
        cheats.prank(defaultOperator);
        cheats.expectRevert(AlreadyMemberOfSet.selector);
        allocationManager.registerForOperatorSets(defaultOperator, defaultRegisterParams);
    }

    function testFuzz_registerForOperatorSets_Correctness(Randomness r) public rand(r) {
        address operator = r.Address();
        uint numOpSets = r.Uint256(1, FUZZ_MAX_OP_SETS);
        uint32[] memory operatorSetIds = new uint32[](numOpSets);
        CreateSetParams[] memory createSetParams = new CreateSetParams[](numOpSets);

        _registerOperator(operator);

        for (uint i; i < numOpSets; ++i) {
            operatorSetIds[i] = r.Uint32(1, type(uint32).max);
            createSetParams[i].operatorSetId = operatorSetIds[i];
            createSetParams[i].strategies = defaultStrategies;
        }

        cheats.prank(defaultAVS);
        allocationManager.createOperatorSets(defaultAVS, createSetParams);

        for (uint j; j < numOpSets; ++j) {
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit OperatorAddedToOperatorSet(operator, OperatorSet(defaultAVS, operatorSetIds[j]));
        }

        cheats.expectCall(
            defaultAVS, abi.encodeWithSelector(IAVSRegistrar.registerOperator.selector, operator, defaultAVS, operatorSetIds, "")
        );

        cheats.prank(operator);
        allocationManager.registerForOperatorSets(operator, RegisterParams(defaultAVS, operatorSetIds, ""));

        assertEq(allocationManager.getRegisteredSets(operator).length, numOpSets, "should be registered for all sets");

        for (uint k; k < numOpSets; ++k) {
            OperatorSet memory operatorSet = OperatorSet(defaultAVS, operatorSetIds[k]);
            assertTrue(allocationManager.isMemberOfOperatorSet(operator, operatorSet), "should be member of set");
            assertEq(allocationManager.getMembers(OperatorSet(defaultAVS, operatorSetIds[k]))[0], operator, "should be member of set");
        }
    }

    function testFuzz_registerForOperatorSets_Redistributing_Correctness(Randomness r) public rand(r) {
        address operator = r.Address();
        uint numOpSets = r.Uint256(1, FUZZ_MAX_OP_SETS);
        uint32[] memory operatorSetIds = new uint32[](numOpSets);
        CreateSetParams[] memory createSetParams = new CreateSetParams[](numOpSets);

        _registerOperator(operator);

        for (uint i; i < numOpSets; ++i) {
            operatorSetIds[i] = r.Uint32(1, type(uint32).max);
            createSetParams[i].operatorSetId = operatorSetIds[i];
            createSetParams[i].strategies = defaultStrategies;
        }

        address[] memory redistributionRecipients = new address[](numOpSets);
        for (uint i; i < numOpSets; ++i) {
            redistributionRecipients[i] = defaultAVS;
        }

        cheats.prank(defaultAVS);
        allocationManager.createRedistributingOperatorSets(defaultAVS, createSetParams, redistributionRecipients);

        for (uint j; j < numOpSets; ++j) {
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit OperatorAddedToOperatorSet(operator, OperatorSet(defaultAVS, operatorSetIds[j]));
        }

        cheats.expectCall(
            defaultAVS, abi.encodeWithSelector(IAVSRegistrar.registerOperator.selector, operator, defaultAVS, operatorSetIds, "")
        );

        cheats.prank(operator);
        allocationManager.registerForOperatorSets(operator, RegisterParams(defaultAVS, operatorSetIds, ""));

        assertEq(allocationManager.getRegisteredSets(operator).length, numOpSets, "should be registered for all sets");

        for (uint k; k < numOpSets; ++k) {
            OperatorSet memory operatorSet = OperatorSet(defaultAVS, operatorSetIds[k]);
            assertTrue(allocationManager.isMemberOfOperatorSet(operator, operatorSet), "should be member of set");
            assertEq(allocationManager.getMembers(OperatorSet(defaultAVS, operatorSetIds[k]))[0], operator, "should be member of set");
        }
    }
}

contract AllocationManagerUnitTests_deregisterFromOperatorSets is AllocationManagerUnitTests {
    using ArrayLib for *;

    DeregisterParams defaultDeregisterParams;

    function setUp() public override {
        AllocationManagerUnitTests.setUp();
        defaultDeregisterParams = DeregisterParams(defaultOperator, defaultAVS, defaultOperatorSet.id.toArrayU32());
    }

    function test_deregisterFromOperatorSets_Paused() public {
        allocationManager.pause(2**PAUSED_OPERATOR_SET_REGISTRATION_AND_DEREGISTRATION);
        cheats.expectRevert(IPausable.CurrentlyPaused.selector);
        allocationManager.deregisterFromOperatorSets(defaultDeregisterParams);
    }

    function test_deregisterFromOperatorSets_revert_invalidCaller_notOperator() public {
        address randomOperator = address(0x1);
        defaultDeregisterParams.operator = randomOperator;

        cheats.expectRevert(InvalidCaller.selector);
        allocationManager.deregisterFromOperatorSets(defaultDeregisterParams);
    }

    function test_deregisterFromOperatorSets_revert_invalidCaller_notAVS() public {
        address randomAVS = address(0x1);

        cheats.prank(randomAVS);
        cheats.expectRevert(InvalidCaller.selector);
        allocationManager.deregisterFromOperatorSets(defaultDeregisterParams);
    }

    function testFuzz_deregisterFromOperatorSets_InvalidOperatorSet(Randomness r) public rand(r) {
        defaultDeregisterParams.operatorSetIds = uint32(1).toArrayU32(); // invalid id
        cheats.prank(defaultOperator);
        cheats.expectRevert(InvalidOperatorSet.selector);
        allocationManager.deregisterFromOperatorSets(defaultDeregisterParams);
    }

    function testFuzz_deregisterFromOperatorSets_NotMemberOfSet(Randomness r) public rand(r) {
        defaultDeregisterParams.operator = r.Address();
        cheats.prank(defaultDeregisterParams.operator);
        cheats.expectRevert(NotMemberOfSet.selector);
        allocationManager.deregisterFromOperatorSets(defaultDeregisterParams);
    }

    function testFuzz_deregisterFromOperatorSets_Correctness(Randomness r) public rand(r) {
        uint numOpSets = r.Uint256(1, FUZZ_MAX_OP_SETS);
        uint32[] memory operatorSetIds = new uint32[](numOpSets);
        CreateSetParams[] memory createSetParams = new CreateSetParams[](numOpSets);

        for (uint i; i < numOpSets; ++i) {
            operatorSetIds[i] = r.Uint32(1, type(uint32).max);
            createSetParams[i].operatorSetId = operatorSetIds[i];
            createSetParams[i].strategies = defaultStrategies;
        }

        cheats.prank(defaultAVS);
        allocationManager.createOperatorSets(defaultAVS, createSetParams);

        address operator = r.Address();
        _registerOperator(operator);

        cheats.prank(operator);
        allocationManager.registerForOperatorSets(operator, RegisterParams(defaultAVS, operatorSetIds, ""));

        for (uint j; j < numOpSets; ++j) {
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit OperatorRemovedFromOperatorSet(operator, OperatorSet(defaultAVS, operatorSetIds[j]));
        }

        cheats.expectCall(
            defaultAVS, abi.encodeWithSelector(IAVSRegistrar.deregisterOperator.selector, operator, defaultAVS, operatorSetIds)
        );

        bool callFromAVS = r.Boolean();
        if (callFromAVS) cheats.prank(defaultAVS);
        else cheats.prank(operator);
        allocationManager.deregisterFromOperatorSets(DeregisterParams(operator, defaultAVS, operatorSetIds));

        assertEq(allocationManager.getRegisteredSets(operator).length, 0, "should not be registered for any sets");

        for (uint k; k < numOpSets; ++k) {
            assertFalse(
                allocationManager.isMemberOfOperatorSet(operator, OperatorSet(defaultAVS, operatorSetIds[k])), "should not be member of set"
            );
            assertEq(allocationManager.getMemberCount(OperatorSet(defaultAVS, operatorSetIds[k])), 0, "should not be member of set");
        }
    }

    function testFuzz_deregisterFromOperatorSets_Redistributing_Correctness(Randomness r) public rand(r) {
        uint numOpSets = r.Uint256(1, FUZZ_MAX_OP_SETS);
        uint32[] memory operatorSetIds = new uint32[](numOpSets);
        CreateSetParams[] memory createSetParams = new CreateSetParams[](numOpSets);

        for (uint i; i < numOpSets; ++i) {
            operatorSetIds[i] = r.Uint32(1, type(uint32).max);
            createSetParams[i].operatorSetId = operatorSetIds[i];
            createSetParams[i].strategies = defaultStrategies;
        }

        address[] memory redistributionRecipients = new address[](numOpSets);
        for (uint i; i < numOpSets; ++i) {
            redistributionRecipients[i] = defaultAVS;
        }

        cheats.prank(defaultAVS);
        allocationManager.createRedistributingOperatorSets(defaultAVS, createSetParams, redistributionRecipients);

        address operator = r.Address();
        _registerOperator(operator);

        cheats.prank(operator);
        allocationManager.registerForOperatorSets(operator, RegisterParams(defaultAVS, operatorSetIds, ""));

        for (uint j; j < numOpSets; ++j) {
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit OperatorRemovedFromOperatorSet(operator, OperatorSet(defaultAVS, operatorSetIds[j]));
        }

        cheats.expectCall(
            defaultAVS, abi.encodeWithSelector(IAVSRegistrar.deregisterOperator.selector, operator, defaultAVS, operatorSetIds)
        );

        bool callFromAVS = r.Boolean();
        if (callFromAVS) cheats.prank(defaultAVS);
        else cheats.prank(operator);
        allocationManager.deregisterFromOperatorSets(DeregisterParams(operator, defaultAVS, operatorSetIds));

        assertEq(allocationManager.getRegisteredSets(operator).length, 0, "should not be registered for any sets");

        for (uint k; k < numOpSets; ++k) {
            assertFalse(
                allocationManager.isMemberOfOperatorSet(operator, OperatorSet(defaultAVS, operatorSetIds[k])), "should not be member of set"
            );
            assertEq(allocationManager.getMemberCount(OperatorSet(defaultAVS, operatorSetIds[k])), 0, "should not be member of set");
        }
    }
}

contract AllocationManagerUnitTests_addStrategiesToOperatorSet is AllocationManagerUnitTests {
    using ArrayLib for *;

    function test_addStrategiesToOperatorSet_InvalidOperatorSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidOperatorSet.selector);
        allocationManager.addStrategiesToOperatorSet(defaultAVS, 1, defaultStrategies);
    }

    function test_addStrategiesToOperatorSet_StrategyAlreadyInOperatorSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(StrategyAlreadyInOperatorSet.selector);
        allocationManager.addStrategiesToOperatorSet(defaultAVS, defaultOperatorSet.id, defaultStrategies);
    }

    function test_addStrategiesToOperatorSet_EigenStrategyInRedistributingSet() public {
        OperatorSet memory operatorSet = OperatorSet(defaultAVS, 2);
        _createRedistributingOperatorSet(operatorSet, defaultStrategies, cheats.randomAddress());

        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidStrategy.selector);
        allocationManager.addStrategiesToOperatorSet(defaultAVS, operatorSet.id, IStrategy(address(eigenStrategy)).toArray());
    }

    function test_addStrategiesToOperatorSet_BeaconChainStratInRedistributingSet() public {
        // Create a redistributing operator set
        CreateSetParams[] memory createSetParams = new CreateSetParams[](1);
        createSetParams[0] = CreateSetParams({operatorSetId: 1, strategies: new IStrategy[](0)});
        address[] memory redistributionRecipients = new address[](1);
        redistributionRecipients[0] = address(0x123);

        cheats.prank(defaultAVS);
        allocationManager.createRedistributingOperatorSets(defaultAVS, createSetParams, redistributionRecipients);

        // Try to add beacon chain strategy to redistributing set
        IStrategy[] memory strategies = new IStrategy[](1);
        strategies[0] = IStrategy(0xbeaC0eeEeeeeEEeEeEEEEeeEEeEeeeEeeEEBEaC0);

        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidStrategy.selector);
        allocationManager.addStrategiesToOperatorSet(defaultAVS, 1, strategies);
    }

    function testFuzz_addStrategiesToOperatorSet_Correctness(Randomness r) public rand(r) {
        uint numStrategies = r.Uint256(1, FUZZ_MAX_STRATS);

        IStrategy[] memory strategies = new IStrategy[](numStrategies);

        for (uint i; i < numStrategies; ++i) {
            strategies[i] = IStrategy(r.Address());
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit StrategyAddedToOperatorSet(defaultOperatorSet, strategies[i]);
        }

        cheats.prank(defaultAVS);
        allocationManager.addStrategiesToOperatorSet(defaultAVS, defaultOperatorSet.id, strategies);

        IStrategy[] memory strategiesInSet = allocationManager.getStrategiesInOperatorSet(defaultOperatorSet);

        for (uint j; j < numStrategies; ++j) {
            assertTrue(strategiesInSet[j + 1] == strategies[j], "should be strat of set");
        }
    }
}

contract AllocationManagerUnitTests_removeStrategiesFromOperatorSet is AllocationManagerUnitTests {
    using ArrayLib for *;

    function test_removeStrategiesFromOperatorSet_InvalidOperatorSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidOperatorSet.selector);
        allocationManager.removeStrategiesFromOperatorSet(defaultAVS, 1, defaultStrategies);
    }

    function test_removeStrategiesFromOperatorSet_StrategyNotInOperatorSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(StrategyNotInOperatorSet.selector);
        allocationManager.removeStrategiesFromOperatorSet(defaultAVS, defaultOperatorSet.id, IStrategy(random().Address()).toArray());
    }

    function testFuzz_removeStrategiesFromOperatorSet_Correctness(Randomness r) public rand(r) {
        uint numStrategies = r.Uint256(1, FUZZ_MAX_STRATS);
        IStrategy[] memory strategies = r.StrategyArray(numStrategies);

        cheats.prank(defaultAVS);
        allocationManager.addStrategiesToOperatorSet(defaultAVS, defaultOperatorSet.id, strategies);

        for (uint i; i < numStrategies; ++i) {
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit StrategyRemovedFromOperatorSet(defaultOperatorSet, strategies[i]);
        }

        assertEq(allocationManager.getStrategiesInOperatorSet(defaultOperatorSet).length, numStrategies + 1, "sanity check");

        cheats.prank(defaultAVS);
        allocationManager.removeStrategiesFromOperatorSet(defaultAVS, defaultOperatorSet.id, strategies);

        // The original strategy should still be in the operator set.
        assertEq(allocationManager.getStrategiesInOperatorSet(defaultOperatorSet).length, 1, "should not be strat of set");
    }
}

contract AllocationManagerUnitTests_createOperatorSets is AllocationManagerUnitTests {
    using ArrayLib for *;

    function testRevert_createOperatorSets_InvalidOperatorSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidOperatorSet.selector);
        allocationManager.createOperatorSets(defaultAVS, CreateSetParams(defaultOperatorSet.id, defaultStrategies).toArray());
    }

    function testRevert_createOperatorSets_NonexistentAVSMetadata(Randomness r) public rand(r) {
        address avs = r.Address();
        cheats.expectRevert(NonexistentAVSMetadata.selector);
        cheats.prank(avs);
        allocationManager.createOperatorSets(avs, CreateSetParams(defaultOperatorSet.id, defaultStrategies).toArray());
    }

    function testRevert_createOperatorSets_ZeroSlasherAddress() public {
        address avs = address(0);
        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        cheats.prank(avs);
        cheats.expectRevert(IPausable.InputAddressZero.selector);
        allocationManager.createOperatorSets(avs, CreateSetParams(defaultOperatorSet.id, defaultStrategies).toArray());
    }

    function testFuzz_createOperatorSets_Correctness(Randomness r) public rand(r) {
        address avs = r.Address();
        uint numOpSets = r.Uint256(1, FUZZ_MAX_OP_SETS);
        uint numStrategies = r.Uint256(1, FUZZ_MAX_STRATS);

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        CreateSetParams[] memory createSetParams = new CreateSetParams[](numOpSets);

        for (uint i; i < numOpSets; ++i) {
            createSetParams[i].operatorSetId = r.Uint32(1, type(uint32).max);
            createSetParams[i].strategies = r.StrategyArray(numStrategies);
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit OperatorSetCreated(OperatorSet(avs, createSetParams[i].operatorSetId));
            for (uint j; j < numStrategies; ++j) {
                cheats.expectEmit(true, true, true, true, address(allocationManager));
                emit StrategyAddedToOperatorSet(OperatorSet(avs, createSetParams[i].operatorSetId), createSetParams[i].strategies[j]);
            }
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit SlasherUpdated(OperatorSet(avs, createSetParams[i].operatorSetId), avs, uint32(block.number));
        }

        cheats.prank(avs);
        allocationManager.createOperatorSets(avs, createSetParams);

        for (uint k; k < numOpSets; ++k) {
            OperatorSet memory opSet = OperatorSet(avs, createSetParams[k].operatorSetId);
            assertTrue(allocationManager.isOperatorSet(opSet), "should be operator set");
            IStrategy[] memory strategiesInSet = allocationManager.getStrategiesInOperatorSet(opSet);
            assertEq(strategiesInSet.length, numStrategies, "strategiesInSet length should be numStrategies");
            for (uint l; l < numStrategies; ++l) {
                assertTrue(
                    allocationManager.getStrategiesInOperatorSet(opSet)[l] == createSetParams[k].strategies[l], "should be strat of set"
                );
            }
            assertFalse(allocationManager.isRedistributingOperatorSet(opSet), "should not be redistributing operator set");
            assertEq(allocationManager.getRedistributionRecipient(opSet), DEFAULT_BURN_ADDRESS, "recipient should be default burn address");
            assertEq(allocationManager.getSlasher(opSet), avs, "should be slasher of set");
        }

        assertEq(createSetParams.length, allocationManager.getOperatorSetCount(avs), "should be correct number of sets");
    }
}

contract AllocationManagerUnitTests_createOperatorSets_V2 is AllocationManagerUnitTests {
    using ArrayLib for *;

    function testRevert_createOperatorSets_InvalidOperatorSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidOperatorSet.selector);
        allocationManager.createOperatorSets(defaultAVS, CreateSetParamsV2(defaultOperatorSet.id, defaultStrategies, defaultAVS).toArray());
    }

    function testRevert_createOperatorSets_NonexistentAVSMetadata(Randomness r) public rand(r) {
        address avs = r.Address();
        cheats.expectRevert(NonexistentAVSMetadata.selector);
        cheats.prank(avs);
        allocationManager.createOperatorSets(avs, CreateSetParamsV2(defaultOperatorSet.id, defaultStrategies, defaultAVS).toArray());
    }

    function testRevert_createOperatorSets_ZeroSlasherAddress(Randomness r) public rand(r) {
        address avs = r.Address();
        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        cheats.prank(avs);
        cheats.expectRevert(IPausable.InputAddressZero.selector);
        allocationManager.createOperatorSets(avs, CreateSetParamsV2(defaultOperatorSet.id, defaultStrategies, address(0)).toArray());
    }

    function testFuzz_createOperatorSets_Correctness(Randomness r) public rand(r) {
        address avs = r.Address();
        uint numOpSets = r.Uint256(1, FUZZ_MAX_OP_SETS);
        uint numStrategies = r.Uint256(1, FUZZ_MAX_STRATS);

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        CreateSetParamsV2[] memory createSetParams = new CreateSetParamsV2[](numOpSets);

        for (uint i; i < numOpSets; ++i) {
            createSetParams[i].operatorSetId = r.Uint32(1, type(uint32).max);
            createSetParams[i].strategies = r.StrategyArray(numStrategies);
            createSetParams[i].slasher = r.Address();
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit OperatorSetCreated(OperatorSet(avs, createSetParams[i].operatorSetId));
            for (uint j; j < numStrategies; ++j) {
                cheats.expectEmit(true, true, true, true, address(allocationManager));
                emit StrategyAddedToOperatorSet(OperatorSet(avs, createSetParams[i].operatorSetId), createSetParams[i].strategies[j]);
            }
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit SlasherUpdated(OperatorSet(avs, createSetParams[i].operatorSetId), createSetParams[i].slasher, uint32(block.number));
        }

        cheats.prank(avs);
        allocationManager.createOperatorSets(avs, createSetParams);

        for (uint k; k < numOpSets; ++k) {
            OperatorSet memory opSet = OperatorSet(avs, createSetParams[k].operatorSetId);
            assertTrue(allocationManager.isOperatorSet(opSet), "should be operator set");
            IStrategy[] memory strategiesInSet = allocationManager.getStrategiesInOperatorSet(opSet);
            assertEq(strategiesInSet.length, numStrategies, "strategiesInSet length should be numStrategies");
            for (uint l; l < numStrategies; ++l) {
                assertTrue(
                    allocationManager.getStrategiesInOperatorSet(opSet)[l] == createSetParams[k].strategies[l], "should be strat of set"
                );
            }
            assertFalse(allocationManager.isRedistributingOperatorSet(opSet), "should not be redistributing operator set");
            assertEq(allocationManager.getRedistributionRecipient(opSet), DEFAULT_BURN_ADDRESS, "recipient should be default burn address");
            assertEq(allocationManager.getSlasher(opSet), createSetParams[k].slasher, "should be slasher of set");
        }

        assertEq(createSetParams.length, allocationManager.getOperatorSetCount(avs), "should be correct number of sets");
    }
}

contract AllocationManagerUnitTests_createRedistributingOperatorSets is AllocationManagerUnitTests {
    using ArrayLib for *;

    function testRevert_createRedistributingOperatorSets_InvalidOperatorSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidOperatorSet.selector);
        allocationManager.createRedistributingOperatorSets(
            defaultAVS, CreateSetParams(defaultOperatorSet.id, defaultStrategies).toArray(), address(this).toArray()
        );
    }

    function testRevert_createRedistributingOperatorSets_EigenStrategyInRedistributingSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidStrategy.selector);
        allocationManager.createRedistributingOperatorSets(
            defaultAVS,
            CreateSetParams(defaultOperatorSet.id + 1, IStrategy(address(eigenStrategy)).toArray()).toArray(),
            address(this).toArray()
        );
    }

    function testRevert_createRedistributingOperatorSets_NonexistentAVSMetadata(Randomness r) public rand(r) {
        address avs = r.Address();
        address redistributionRecipient = r.Address();
        cheats.expectRevert(NonexistentAVSMetadata.selector);
        cheats.prank(avs);
        allocationManager.createRedistributingOperatorSets(
            avs, CreateSetParams(defaultOperatorSet.id, defaultStrategies).toArray(), redistributionRecipient.toArray()
        );
    }

    function testRevert_createRedistributingOperatorSets_ZeroRedistributionAddress(Randomness r) public rand(r) {
        address avs = address(0x12345);
        address[] memory redistributionRecipients = new address[](1);
        redistributionRecipients[0] = address(0);

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        cheats.prank(avs);
        cheats.expectRevert(IPausable.InputAddressZero.selector);
        allocationManager.createRedistributingOperatorSets(
            avs, CreateSetParams(defaultOperatorSet.id, defaultStrategies).toArray(), redistributionRecipients
        );
    }

    function testRevert_createRedistributingOperatorSets_InvalidRedistributionRecipient(Randomness r) public rand(r) {
        address avs = r.Address();
        address[] memory redistributionRecipients = new address[](1);
        redistributionRecipients[0] = DEFAULT_BURN_ADDRESS;

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        cheats.prank(avs);
        cheats.expectRevert(InvalidRedistributionRecipient.selector);
        allocationManager.createRedistributingOperatorSets(
            avs, CreateSetParams(defaultOperatorSet.id, defaultStrategies).toArray(), redistributionRecipients
        );
    }

    /// @dev We prank address(0) as the avs to test the zero slasher address
    function testRevert_createRedistributingOperatorSets_ZeroSlasherAddress() public {
        address avs = address(0);
        address[] memory redistributionRecipients = new address[](1);
        redistributionRecipients[0] = address(0);

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        cheats.prank(avs);
        cheats.expectRevert(IPausable.InputAddressZero.selector);
        allocationManager.createRedistributingOperatorSets(
            avs, CreateSetParams(defaultOperatorSet.id, defaultStrategies).toArray(), redistributionRecipients
        );
    }

    function testFuzz_createRedistributingOperatorSets_Correctness(Randomness r) public rand(r) {
        address avs = r.Address();
        uint numOpSets = r.Uint256(1, FUZZ_MAX_OP_SETS);
        uint numStrategies = r.Uint256(1, FUZZ_MAX_STRATS);

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        CreateSetParams[] memory createSetParams = new CreateSetParams[](numOpSets);
        address[] memory redistributionRecipients = new address[](numOpSets);

        for (uint i; i < numOpSets; ++i) {
            createSetParams[i].operatorSetId = r.Uint32(1, type(uint32).max);
            createSetParams[i].strategies = r.StrategyArray(numStrategies);
            redistributionRecipients[i] = r.Address();

            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit OperatorSetCreated(OperatorSet(avs, createSetParams[i].operatorSetId));
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit RedistributionAddressSet(OperatorSet(avs, createSetParams[i].operatorSetId), redistributionRecipients[i]);
            for (uint j; j < numStrategies; ++j) {
                cheats.expectEmit(true, true, true, true, address(allocationManager));
                emit StrategyAddedToOperatorSet(OperatorSet(avs, createSetParams[i].operatorSetId), createSetParams[i].strategies[j]);
            }
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit SlasherUpdated(OperatorSet(avs, createSetParams[i].operatorSetId), avs, uint32(block.number));
        }

        cheats.prank(avs);
        allocationManager.createRedistributingOperatorSets(avs, createSetParams, redistributionRecipients);

        for (uint k; k < numOpSets; ++k) {
            OperatorSet memory opSet = OperatorSet(avs, createSetParams[k].operatorSetId);
            assertTrue(allocationManager.isOperatorSet(opSet), "should be operator set");
            assertTrue(allocationManager.isRedistributingOperatorSet(opSet), "should be redistributing operator set");
            assertEq(
                allocationManager.getRedistributionRecipient(opSet),
                redistributionRecipients[k],
                "should have correct redistribution recipient"
            );

            IStrategy[] memory strategiesInSet = allocationManager.getStrategiesInOperatorSet(opSet);
            assertEq(strategiesInSet.length, numStrategies, "strategiesInSet length should be numStrategies");
            for (uint l; l < numStrategies; ++l) {
                assertTrue(
                    allocationManager.getStrategiesInOperatorSet(opSet)[l] == createSetParams[k].strategies[l], "should be strat of set"
                );
            }

            assertEq(allocationManager.getSlasher(opSet), avs, "should be slasher of set");
        }

        assertEq(createSetParams.length, allocationManager.getOperatorSetCount(avs), "should be correct number of sets");
    }
}

contract AllocationManagerUnitTests_createRedistributingOperatorSetsV2 is AllocationManagerUnitTests {
    using ArrayLib for *;

    function testRevert_createRedistributingOperatorSets_InvalidOperatorSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidOperatorSet.selector);
        allocationManager.createRedistributingOperatorSets(
            defaultAVS, CreateSetParamsV2(defaultOperatorSet.id, defaultStrategies, defaultAVS).toArray(), address(this).toArray()
        );
    }

    function testRevert_createRedistributingOperatorSets_EigenStrategyInRedistributingSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidStrategy.selector);
        allocationManager.createRedistributingOperatorSets(
            defaultAVS,
            CreateSetParamsV2(defaultOperatorSet.id + 1, IStrategy(address(eigenStrategy)).toArray(), defaultAVS).toArray(),
            address(this).toArray()
        );
    }

    function testRevert_createRedistributingOperatorSets_NonexistentAVSMetadata(Randomness r) public rand(r) {
        address avs = r.Address();
        address redistributionRecipient = r.Address();
        cheats.expectRevert(NonexistentAVSMetadata.selector);
        cheats.prank(avs);
        allocationManager.createRedistributingOperatorSets(
            avs, CreateSetParamsV2(defaultOperatorSet.id, defaultStrategies, defaultAVS).toArray(), redistributionRecipient.toArray()
        );
    }

    function testRevert_createRedistributingOperatorSets_ZeroRedistributionAddress(Randomness r) public rand(r) {
        address avs = address(0x12345);
        address[] memory redistributionRecipients = new address[](1);
        redistributionRecipients[0] = address(0);

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        cheats.prank(avs);
        cheats.expectRevert(IPausable.InputAddressZero.selector);
        allocationManager.createRedistributingOperatorSets(
            avs, CreateSetParamsV2(defaultOperatorSet.id, defaultStrategies, defaultAVS).toArray(), redistributionRecipients
        );
    }

    function testRevert_createRedistributingOperatorSets_InvalidRedistributionRecipient(Randomness r) public rand(r) {
        address avs = r.Address();
        address[] memory redistributionRecipients = new address[](1);
        redistributionRecipients[0] = DEFAULT_BURN_ADDRESS;

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        cheats.prank(avs);
        cheats.expectRevert(InvalidRedistributionRecipient.selector);
        allocationManager.createRedistributingOperatorSets(
            avs, CreateSetParams(defaultOperatorSet.id, defaultStrategies).toArray(), redistributionRecipients
        );
    }

    /// @dev We prank address(0) as the avs to test the zero slasher address
    function testRevert_createRedistributingOperatorSets_ZeroSlasherAddress() public {
        address avs = address(0);
        address[] memory redistributionRecipients = new address[](1);
        redistributionRecipients[0] = address(0);

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        cheats.prank(avs);
        cheats.expectRevert(IPausable.InputAddressZero.selector);
        allocationManager.createRedistributingOperatorSets(
            avs, CreateSetParamsV2(defaultOperatorSet.id, defaultStrategies, address(0)).toArray(), redistributionRecipients
        );
    }

    function testFuzz_createRedistributingOperatorSets_Correctness(Randomness r) public rand(r) {
        address avs = r.Address();
        uint numOpSets = r.Uint256(1, FUZZ_MAX_OP_SETS);
        uint numStrategies = r.Uint256(1, FUZZ_MAX_STRATS);

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        CreateSetParamsV2[] memory createSetParams = new CreateSetParamsV2[](numOpSets);
        address[] memory redistributionRecipients = new address[](numOpSets);

        for (uint i; i < numOpSets; ++i) {
            createSetParams[i].operatorSetId = r.Uint32(1, type(uint32).max);
            createSetParams[i].strategies = r.StrategyArray(numStrategies);
            createSetParams[i].slasher = r.Address();
            redistributionRecipients[i] = r.Address();

            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit OperatorSetCreated(OperatorSet(avs, createSetParams[i].operatorSetId));
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit RedistributionAddressSet(OperatorSet(avs, createSetParams[i].operatorSetId), redistributionRecipients[i]);
            for (uint j; j < numStrategies; ++j) {
                cheats.expectEmit(true, true, true, true, address(allocationManager));
                emit StrategyAddedToOperatorSet(OperatorSet(avs, createSetParams[i].operatorSetId), createSetParams[i].strategies[j]);
            }
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit SlasherUpdated(OperatorSet(avs, createSetParams[i].operatorSetId), createSetParams[i].slasher, uint32(block.number));
        }

        cheats.prank(avs);
        allocationManager.createRedistributingOperatorSets(avs, createSetParams, redistributionRecipients);

        for (uint k; k < numOpSets; ++k) {
            OperatorSet memory opSet = OperatorSet(avs, createSetParams[k].operatorSetId);
            assertTrue(allocationManager.isOperatorSet(opSet), "should be operator set");
            assertTrue(allocationManager.isRedistributingOperatorSet(opSet), "should be redistributing operator set");
            assertEq(
                allocationManager.getRedistributionRecipient(opSet),
                redistributionRecipients[k],
                "should have correct redistribution recipient"
            );

            IStrategy[] memory strategiesInSet = allocationManager.getStrategiesInOperatorSet(opSet);
            assertEq(strategiesInSet.length, numStrategies, "strategiesInSet length should be numStrategies");
            for (uint l; l < numStrategies; ++l) {
                assertTrue(
                    allocationManager.getStrategiesInOperatorSet(opSet)[l] == createSetParams[k].strategies[l], "should be strat of set"
                );
            }

            assertEq(allocationManager.getSlasher(opSet), createSetParams[k].slasher, "should be slasher of set");
        }

        assertEq(createSetParams.length, allocationManager.getOperatorSetCount(avs), "should be correct number of sets");
    }
}

contract AllocationManagerUnitTests_updateSlasher is AllocationManagerUnitTests, IPermissionControllerErrors {
    using ArrayLib for *;

    /// -----------------------------------------------------------------------
    /// updateSlasher() + getSlasher() + getPendingSlasher()
    /// -----------------------------------------------------------------------
    /// @dev Thrown when the caller is not allowed to call a function on behalf of an account.
    error InvalidPermissions();

    function setUp() public override {
        AllocationManagerUnitTests.setUp();
    }

    function test_revert_callerNotAuthorized(Randomness r) public rand(r) {
        address caller = r.Address();
        cheats.assume(caller != defaultAVS);

        cheats.prank(caller);
        cheats.expectRevert(InvalidPermissions.selector);
        allocationManager.updateSlasher(defaultOperatorSet, r.Address());
    }

    function test_revert_invalidOperatorSet() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidOperatorSet.selector);
        allocationManager.updateSlasher(OperatorSet(defaultAVS, 1), defaultAVS);
    }

    function test_revert_slasherNotSet() public {
        cheats.prank(defaultAVS);

        // Zero out the slasher address
        AllocationManagerHarness(address(allocationManager)).setSlasherToZero(defaultOperatorSet);

        cheats.prank(defaultAVS);
        cheats.expectRevert(SlasherNotSet.selector);
        allocationManager.updateSlasher(defaultOperatorSet, defaultAVS);
    }

    function test_revert_slasherZeroAddress() public {
        cheats.prank(defaultAVS);
        cheats.expectRevert(IPausable.InputAddressZero.selector);
        allocationManager.updateSlasher(defaultOperatorSet, address(0));
    }

    function test_slasher_boundary(Randomness r) public rand(r) {
        address slasher = r.Address();
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, slasher);
        uint32 effectBlock = uint32(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);

        // Warp to the allocation config delay - the slasher should still be the defaultAVS and the pending slasher should be the new slasher
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY);
        assertEq(allocationManager.getSlasher(defaultOperatorSet), defaultAVS, "slasher should still be the defaultAVS");
        (address returnedPendingSlasher, uint32 returnedEffectBlock) = allocationManager.getPendingSlasher(defaultOperatorSet);
        assertEq(returnedPendingSlasher, slasher, "pending slasher should be the new slasher");
        assertEq(returnedEffectBlock, effectBlock, "effect block should be the allocation config delay");

        // Warp to the next block - the slasher should be the new slasher and the pending slasher should be the 0 address
        cheats.roll(block.number + 1);
        assertEq(allocationManager.getSlasher(defaultOperatorSet), slasher, "slasher should be the new slasher");
        (returnedPendingSlasher, returnedEffectBlock) = allocationManager.getPendingSlasher(defaultOperatorSet);
        assertEq(returnedPendingSlasher, address(0), "pending slasher should be the 0 address");
        assertEq(returnedEffectBlock, 0, "effect block should be 0");
    }

    function testFuzz_updateSlasher(Randomness r) public rand(r) {
        address slasher = r.Address();

        // Set slasher
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        uint32 effectBlock = uint32(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);
        emit SlasherUpdated(defaultOperatorSet, slasher, effectBlock);
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, slasher);

        // Check values after set
        (address returnedSlasher) = allocationManager.getSlasher(defaultOperatorSet);
        assertEq(returnedSlasher, defaultAVS, "slasher should still be the defaultAVS");
        (address returnedPendingSlasher, uint32 returnedEffectBlock) = allocationManager.getPendingSlasher(defaultOperatorSet);
        assertEq(returnedPendingSlasher, slasher, "pending slasher should be the new slasher");
        assertEq(returnedEffectBlock, effectBlock, "effect block should be the allocation config delay");

        // Warp to effect block
        cheats.roll(effectBlock);

        // Check values after config delay
        (returnedSlasher) = allocationManager.getSlasher(defaultOperatorSet);
        assertEq(returnedSlasher, slasher, "slasher should be the new slasher");
        (returnedPendingSlasher, returnedEffectBlock) = allocationManager.getPendingSlasher(defaultOperatorSet);
        assertEq(returnedPendingSlasher, address(0), "pending slasher should be the 0 address");
        assertEq(returnedEffectBlock, 0, "effect block should be 0");
    }

    function test_fuzz_updateSlasher_multipleTimesWithinConfigurationDelay(Randomness r) public rand(r) {
        address firstSlasher = r.Address();
        address secondSlasher = r.Address();

        // Set slasher
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, firstSlasher);
        (address pendingSlasher,) = allocationManager.getPendingSlasher(defaultOperatorSet);
        assertEq(pendingSlasher, firstSlasher, "pending slasher should be the first slasher");

        // Warp just before effect block
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY);

        // Set slasher again
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        uint32 secondSlasherEffectBlock = uint32(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);
        emit SlasherUpdated(defaultOperatorSet, secondSlasher, secondSlasherEffectBlock);
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, secondSlasher);

        // Warp to effect block of first slasher
        cheats.roll(block.number + 1);

        // Assert that the slasher is still not set
        (address returnedSlasher) = allocationManager.getSlasher(defaultOperatorSet);
        assertEq(returnedSlasher, defaultAVS, "returned slasher should still be the defaultAVS");
        (address returnedPendingSlasher, uint32 returnedEffectBlock) = allocationManager.getPendingSlasher(defaultOperatorSet);
        assertEq(returnedPendingSlasher, secondSlasher, "pending slasher should be the second slasher");
        assertEq(returnedEffectBlock, secondSlasherEffectBlock, "effect block should be the allocation config delay");

        // Warp to effect block of second slasher
        cheats.roll(secondSlasherEffectBlock);
        (returnedSlasher) = allocationManager.getSlasher(defaultOperatorSet);
        assertEq(returnedSlasher, secondSlasher, "slasher not set");
    }

    function testFuzz_multipleDelays(Randomness r) public rand(r) {
        address firstSlasher = r.Address();
        address secondSlasher = r.Address();

        // Set Slasher
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, firstSlasher);

        // Warp to effect block of first slasher
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);

        // Set slasher again
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, secondSlasher);

        // Assert that first slasher is the current slasher
        (address returnedSlasher) = allocationManager.getSlasher(defaultOperatorSet);
        assertEq(returnedSlasher, firstSlasher, "slasher not set");

        // Warp to effect block of second slasher
        cheats.roll(block.number + ALLOCATION_CONFIGURATION_DELAY + 1);
        (returnedSlasher) = allocationManager.getSlasher(defaultOperatorSet);
        assertEq(returnedSlasher, secondSlasher, "slasher not set");
    }

    /// @notice Tests that createOperatorSets with instantEffectBlock=true sets the slasher field in raw storage
    function test_createOperatorSets_instantEffectBlock_setsSlasherFieldInStorage() public {
        address avs = address(0x123);
        address slasher = address(0x456);

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        // Create operator set with slasher (uses instantEffectBlock=true)
        cheats.prank(avs);
        allocationManager.createOperatorSets(
            avs, CreateSetParamsV2({operatorSetId: 0, strategies: defaultStrategies, slasher: slasher}).toArray()
        );

        OperatorSet memory operatorSet = OperatorSet(avs, 0);

        // Verify raw storage: slasher field should be set, not just pendingSlasher
        SlasherParams memory params = AllocationManagerHarness(address(allocationManager)).getSlasherParams(operatorSet);
        assertEq(params.slasher, slasher, "slasher field should be set immediately in storage");
        assertEq(params.pendingSlasher, slasher, "pendingSlasher should also be set");
        assertEq(params.effectBlock, uint32(block.number), "effectBlock should be current block");
    }

    /// -----------------------------------------------------------------------
    /// Fix 3: Re-proposing same slasher is a no-op
    /// -----------------------------------------------------------------------

    /// @notice Test that re-proposing the same pending slasher is a no-op (effectBlock doesn't restart)
    function test_updateSlasher_reProposeSamePendingSlasher_isNoOp(Randomness r) public rand(r) {
        address slasher = r.Address();

        // First proposal
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, slasher);

        (, uint32 originalEffectBlock) = allocationManager.getPendingSlasher(defaultOperatorSet);

        // Roll forward but stay before effectBlock
        cheats.roll(block.number + 10);

        // Re-propose the same slasher - should be a no-op
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, slasher);

        // effectBlock should NOT have changed
        (, uint32 newEffectBlock) = allocationManager.getPendingSlasher(defaultOperatorSet);
        assertEq(newEffectBlock, originalEffectBlock, "effectBlock should not restart when re-proposing same slasher");
    }

    /// @notice Test that proposing a different slasher does restart the delay
    function test_updateSlasher_proposeDifferentSlasher_restartsDelay(Randomness r) public rand(r) {
        address firstSlasher = r.Address();
        address secondSlasher = r.Address();
        cheats.assume(firstSlasher != secondSlasher);

        // First proposal
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, firstSlasher);

        (, uint32 originalEffectBlock) = allocationManager.getPendingSlasher(defaultOperatorSet);

        // Roll forward but stay before effectBlock
        cheats.roll(block.number + 10);

        // Propose a different slasher - should restart the delay
        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, secondSlasher);

        // effectBlock should have changed
        (, uint32 newEffectBlock) = allocationManager.getPendingSlasher(defaultOperatorSet);
        assertTrue(newEffectBlock > originalEffectBlock, "effectBlock should restart when proposing different slasher");
    }

    /// -----------------------------------------------------------------------
    /// Fix 4: getSlasher/getPendingSlasher return zero for non-existent operator sets
    /// -----------------------------------------------------------------------

    /// @notice Test that getSlasher returns address(0) for non-existent operator set
    function test_getSlasher_nonExistentOperatorSet_returnsZero() public {
        OperatorSet memory nonExistent = OperatorSet({avs: address(0x999), id: 999});
        address slasher = allocationManager.getSlasher(nonExistent);
        assertEq(slasher, address(0), "should return address(0) for non-existent operator set");
    }

    /// @notice Test that getPendingSlasher returns (address(0), 0) for non-existent operator set
    function test_getPendingSlasher_nonExistentOperatorSet_returnsZero() public {
        OperatorSet memory nonExistent = OperatorSet({avs: address(0x999), id: 999});
        (address pendingSlasher, uint32 effectBlock) = allocationManager.getPendingSlasher(nonExistent);
        assertEq(pendingSlasher, address(0), "should return address(0) for non-existent operator set");
        assertEq(effectBlock, 0, "should return 0 for non-existent operator set");
    }

    /// -----------------------------------------------------------------------
    /// Fix 5: SLASHER_CONFIGURATION_DELAY constant
    /// -----------------------------------------------------------------------

    /// @notice Test that SLASHER_CONFIGURATION_DELAY constant exists and equals ALLOCATION_CONFIGURATION_DELAY
    function test_SLASHER_CONFIGURATION_DELAY_exists() public view {
        uint32 slasherDelay = allocationManager.SLASHER_CONFIGURATION_DELAY();
        uint32 allocationDelay = allocationManager.ALLOCATION_CONFIGURATION_DELAY();
        assertEq(slasherDelay, allocationDelay, "SLASHER_CONFIGURATION_DELAY should equal ALLOCATION_CONFIGURATION_DELAY initially");
    }

    /// @notice Test that updateSlasher uses SLASHER_CONFIGURATION_DELAY for effectBlock calculation
    function test_updateSlasher_usesSlasherConfigurationDelay(Randomness r) public rand(r) {
        address slasher = r.Address();

        cheats.prank(defaultAVS);
        allocationManager.updateSlasher(defaultOperatorSet, slasher);

        (, uint32 effectBlock) = allocationManager.getPendingSlasher(defaultOperatorSet);
        uint32 expected = uint32(block.number) + allocationManager.SLASHER_CONFIGURATION_DELAY() + 1;
        assertEq(effectBlock, expected, "should use SLASHER_CONFIGURATION_DELAY for effectBlock calculation");
    }
}

contract AllocationManagerUnitTests_migrateSlashers is AllocationManagerUnitTests {
    using ArrayLib for *;

    // Test appointees
    address appointee1 = address(0x1);
    address appointee2 = address(0x2);

    function _assertNothingPending(OperatorSet memory operatorSet) internal view {
        (address returnedPendingSlasher, uint32 returnedEffectBlock) = allocationManager.getPendingSlasher(operatorSet);
        assertEq(returnedPendingSlasher, address(0), "pending slasher should be the 0 address");
        assertEq(returnedEffectBlock, 0, "effect block should be 0");
    }

    function setUp() public override {
        AllocationManagerUnitTests.setUp();

        // Manually set the slasher of the defaultAVS to be address(0)
        // Given that the slasher is already set to the defaultAVS, we need to manually update so that the `migrateSlashers` function will not noop
        AllocationManagerHarness(address(allocationManager)).setSlasherToZero(defaultOperatorSet);
    }

    function test_noop_invalidOperatorSet() public {
        OperatorSet memory operatorSet = OperatorSet(defaultAVS, 1);

        // Start recording
        vm.record();
        allocationManager.migrateSlashers(operatorSet.toArray());

        (bytes32[] memory reads,) = vm.accesses(address(allocationManager));
        assertEq(reads.length, 3, "should have 3 reads");
    }

    /// @dev This test is ignored by coverage due to an extra vm.access call
    function test_noCoverage_noop_slasherAlreadySet() public {
        // Register the operatorSet
        OperatorSet memory operatorSet = OperatorSet(defaultAVS, 1);
        CreateSetParams[] memory createSetParams = new CreateSetParams[](1);
        createSetParams[0] = CreateSetParams(operatorSet.id, new IStrategy[](0));
        cheats.prank(defaultAVS);
        allocationManager.createOperatorSets(defaultAVS, createSetParams);

        // Start recording - in this case the slasher is already set, so we noop after
        vm.record();
        allocationManager.migrateSlashers(operatorSet.toArray());

        (bytes32[] memory reads,) = vm.accesses(address(allocationManager));
        assertEq(reads.length, 5, "should have 5 reads");
    }

    function test_noSlasherInPC() public {
        // Migrate the slasher
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit SlasherUpdated(defaultOperatorSet, defaultAVS, uint32(block.number));
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit SlasherMigrated(defaultOperatorSet, defaultAVS);
        vm.record();
        allocationManager.migrateSlashers(defaultOperatorSet.toArray());

        // Sanity check on number of reads (greater than previous test)
        (bytes32[] memory reads,) = vm.accesses(address(allocationManager));
        assertGt(reads.length, 5, "should have greater than 5 reads");

        // Check that the slasher is set to the defaultAVS
        assertEq(allocationManager.getSlasher(defaultOperatorSet), defaultAVS, "slasher should be the defaultAVS");
        _assertNothingPending(defaultOperatorSet);
    }

    function test_zeroAddressInPC() public {
        // Add an appointee for the zero address
        cheats.prank(defaultAVS);
        permissionController.setAppointee(defaultAVS, address(0), address(allocationManager), allocationManager.slashOperator.selector);

        // Migrate the slasher
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit SlasherUpdated(defaultOperatorSet, defaultAVS, uint32(block.number));
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit SlasherMigrated(defaultOperatorSet, defaultAVS);
        allocationManager.migrateSlashers(defaultOperatorSet.toArray());

        // Check that the slasher is set to the defaultAVS
        assertEq(allocationManager.getSlasher(defaultOperatorSet), defaultAVS, "slasher should be the defaultAVS");
        _assertNothingPending(defaultOperatorSet);
    }

    function test_multipleAppointees() public {
        // Add two appointees
        cheats.startPrank(defaultAVS);
        permissionController.setAppointee(defaultAVS, appointee1, address(allocationManager), allocationManager.slashOperator.selector);
        permissionController.setAppointee(defaultAVS, appointee2, address(allocationManager), allocationManager.slashOperator.selector);
        cheats.stopPrank();

        // Migrate the slasher - only the first appointee should be set
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit SlasherUpdated(defaultOperatorSet, appointee1, uint32(block.number));
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit SlasherMigrated(defaultOperatorSet, appointee1);
        allocationManager.migrateSlashers(defaultOperatorSet.toArray());

        // Check that the slasher is set to the first appointee
        assertEq(allocationManager.getSlasher(defaultOperatorSet), appointee1, "slasher should be the first appointee");
        _assertNothingPending(defaultOperatorSet);
    }

    /// @notice Same as previous test, bus since appointee2 is added first, the slasher should be the second appointee
    function test_multipleAppointees_differentOrder() public {
        // Add two appointees
        cheats.startPrank(defaultAVS);
        permissionController.setAppointee(defaultAVS, appointee2, address(allocationManager), allocationManager.slashOperator.selector);
        permissionController.setAppointee(defaultAVS, appointee1, address(allocationManager), allocationManager.slashOperator.selector);
        cheats.stopPrank();

        // Migrate the slasher - only the second appointee should be set
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit SlasherUpdated(defaultOperatorSet, appointee2, uint32(block.number));
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit SlasherMigrated(defaultOperatorSet, appointee2);
        allocationManager.migrateSlashers(defaultOperatorSet.toArray());

        // Check that the slasher is set to the second appointee
        assertEq(allocationManager.getSlasher(defaultOperatorSet), appointee2, "slasher should be the second appointee");
        _assertNothingPending(defaultOperatorSet);
    }

    /// @dev This test is ignored by coverage due to an extra vm.access call
    function test_noCoverage_cannotMigrateMultipleTimes() public {
        // Migrate the slasher
        allocationManager.migrateSlashers(defaultOperatorSet.toArray());
        assertEq(allocationManager.getSlasher(defaultOperatorSet), defaultAVS, "slasher should be the defaultAVS");

        // Set an appointee for the slasher
        cheats.prank(defaultAVS);
        permissionController.setAppointee(defaultAVS, appointee1, address(allocationManager), allocationManager.slashOperator.selector);

        // Migrate the slasher again - should noop
        vm.record();
        allocationManager.migrateSlashers(defaultOperatorSet.toArray());

        // Sanity check on number of reads (should be 5)
        (bytes32[] memory reads,) = vm.accesses(address(allocationManager));
        assertEq(reads.length, 5, "should have 5 reads");

        // Check that the slasher is still set to the defaultAVS
        assertEq(allocationManager.getSlasher(defaultOperatorSet), defaultAVS, "slasher should be the defaultAVS");
        _assertNothingPending(defaultOperatorSet);
    }

    function testFuzz_migrateSlashers_Correctness(Randomness r) public rand(r) {
        address avs = r.Address();
        uint numOpSets = r.Uint256(1, FUZZ_MAX_OP_SETS);

        cheats.prank(avs);
        allocationManager.updateAVSMetadataURI(avs, "https://example.com");

        CreateSetParamsV2[] memory createSetParams = new CreateSetParamsV2[](numOpSets);
        OperatorSet[] memory operatorSets = new OperatorSet[](numOpSets);

        for (uint i = 0; i < numOpSets; ++i) {
            createSetParams[i].operatorSetId = r.Uint32(1, type(uint32).max);
            createSetParams[i].strategies = r.StrategyArray(0);
            createSetParams[i].slasher = r.Address();
            operatorSets[i] = OperatorSet(avs, createSetParams[i].operatorSetId);
        }

        cheats.prank(avs);
        allocationManager.createOperatorSets(avs, createSetParams);

        // Set slashers to zero address on all previously create opSets so we can migrate them
        for (uint i = 0; i < numOpSets; ++i) {
            AllocationManagerHarness(address(allocationManager)).setSlasherToZero(operatorSets[i]);
        }

        // Expect event emits
        for (uint i = 0; i < numOpSets; ++i) {
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit SlasherUpdated(operatorSets[i], avs, uint32(block.number));
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit SlasherMigrated(operatorSets[i], avs);
        }

        // Migrate the slashers
        allocationManager.migrateSlashers(operatorSets);

        // Check that the slashers are set to the AVS
        for (uint i = 0; i < numOpSets; ++i) {
            assertEq(allocationManager.getSlasher(operatorSets[i]), avs, "slasher should be the AVS");
            _assertNothingPending(operatorSets[i]);
        }
    }

    /// @notice Tests that migrateSlashers sets the slasher field immediately in raw storage
    function test_migrateSlashers_setsSlasherFieldImmediatelyInStorage() public {
        // Zero out the slasher (simulating a legacy operator set)
        AllocationManagerHarness(address(allocationManager)).setSlasherToZero(defaultOperatorSet);

        // Verify slasher is zeroed in raw storage
        SlasherParams memory paramsBefore = AllocationManagerHarness(address(allocationManager)).getSlasherParams(defaultOperatorSet);
        assertEq(paramsBefore.slasher, address(0), "slasher should be zeroed before migration");

        // Migrate the slasher
        allocationManager.migrateSlashers(defaultOperatorSet.toArray());

        // Verify raw storage: slasher field should be set, not just pendingSlasher
        SlasherParams memory paramsAfter = AllocationManagerHarness(address(allocationManager)).getSlasherParams(defaultOperatorSet);
        assertEq(paramsAfter.slasher, defaultAVS, "slasher field should be set immediately in storage");
        assertEq(paramsAfter.pendingSlasher, defaultAVS, "pendingSlasher should also be set");
        assertEq(paramsAfter.effectBlock, uint32(block.number), "effectBlock should be current block");
    }
}

contract AllocationManagerUnitTests_setAVSRegistrar is AllocationManagerUnitTests {
    function test_getAVSRegistrar() public {
        address randomAVS = random().Address();
        IAVSRegistrar avsRegistrar = allocationManager.getAVSRegistrar(randomAVS);
        assertEq(address(avsRegistrar), address(randomAVS), "AVS registrar should return default");
    }

    function testFuzz_setAVSRegistrar_Correctness(Randomness r) public rand(r) {
        address avs = r.Address();
        IAVSRegistrar avsRegistrar = IAVSRegistrar(defaultAVS);

        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit AVSRegistrarSet(avs, avsRegistrar);

        cheats.prank(avs);
        allocationManager.setAVSRegistrar(avs, avsRegistrar);
        assertTrue(avsRegistrar == allocationManager.getAVSRegistrar(avs), "should be set");
    }
}

contract AllocationManagerUnitTests_updateAVSMetadataURI is AllocationManagerUnitTests {
    function test_updateAVSMetadataURI_Correctness() public {
        string memory newURI = "test";
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit AVSMetadataURIUpdated(defaultAVS, newURI);
        cheats.prank(defaultAVS);
        allocationManager.updateAVSMetadataURI(defaultAVS, newURI);
    }
}

contract AllocationManagerUnitTests_getStrategyAllocations is AllocationManagerUnitTests {
    using ArrayLib for *;

    function testFuzz_getStrategyAllocations_Correctness(Randomness r) public rand(r) {
        AllocateParams[] memory allocateParams = r.AllocateParams(defaultAVS, 1, 1);
        CreateSetParams[] memory createSetParams = r.CreateSetParams(allocateParams);

        cheats.prank(defaultAVS);
        allocationManager.createOperatorSets(defaultAVS, createSetParams);

        cheats.startPrank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.stopPrank();

        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        (OperatorSet[] memory operatorSets,) = allocationManager.getStrategyAllocations(defaultOperator, allocateParams[0].strategies[0]);

        assertEq(operatorSets[0].avs, allocateParams[0].operatorSet.avs, "should be defaultAVS");
        assertEq(operatorSets[0].id, allocateParams[0].operatorSet.id, "should be defaultOperatorSet");

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: operatorSets[0],
            strategy: createSetParams[0].strategies[0],
            expectedAllocation: Allocation({currentMagnitude: allocateParams[0].newMagnitudes[0], pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: allocateParams[0].newMagnitudes[0],
                max: WAD,
                allocatable: WAD - allocateParams[0].newMagnitudes[0]
            })
        });
    }
}

contract AllocationManagerUnitTests_getSlashableStake is AllocationManagerUnitTests {
    using SlashingLib for *;
    using ArrayLib for *;

    /// Allocates half of magnitude for a single strategy to an operatorSet. Then allocates again. Slashes 50%
    /// of the first allocation. Validates slashable stake at each step.
    function test_allocate_onePendingAllocation(Randomness r) public rand(r) {
        // Generate allocation for `strategyMock`, we allocate half
        {
            AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, 5e17);
            cheats.prank(defaultOperator);
            allocationManager.modifyAllocations(defaultOperator, allocateParams);
            cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
        }

        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: DEFAULT_OPERATOR_SHARES.mulWad(5e17)
        });

        // Allocate the other half
        AllocateParams[] memory allocateParams2 = _newAllocateParams(defaultOperatorSet, WAD);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams2);
        uint32 secondAllocEffectBlock = _defaultAllocEffectBlock();

        // Check minimum slashable stake remains the same
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: DEFAULT_OPERATOR_SHARES.mulWad(5e17)
        });

        // Check minimum slashable stake would not change even after the second allocation becomes effective
        // This is because the allocation is not effective yet & we're getting a MINIMUM
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: DEFAULT_OPERATOR_SHARES.mulWad(5e17),
            futureBlock: secondAllocEffectBlock + 1
        });

        // Check minimum slashable stake after the second allocation becomes effective
        cheats.roll(secondAllocEffectBlock);
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: DEFAULT_OPERATOR_SHARES
        });
    }

    /// Allocates to `firstMod` magnitude and then deallocate to `secondMod` magnitude
    /// Validates slashable stake at each step after allocation and deallocation
    function testFuzz_allocate_deallocate_validateSlashableStake(Randomness r) public rand(r) {
        // Bound allocation and deallocation
        uint64 firstMod = r.Uint64(1, WAD);
        uint64 secondMod = r.Uint64(0, firstMod - 1);

        // Allocate magnitude to default registered set
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, firstMod);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // 1. Validate slashable stake.
        // This value should be 0 even at the effectBlock since its minimal slashable stake
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: 0,
            futureBlock: _defaultAllocEffectBlock()
        });

        // Warp to allocation complete block
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // 2. Check slashable stake after allocation effect block
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: DEFAULT_OPERATOR_SHARES.mulWad(firstMod)
        });

        // Deallocate
        allocateParams = _newAllocateParams(defaultOperatorSet, secondMod);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        // 3. Check slashable stake after deallocation - should be same at current block
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: DEFAULT_OPERATOR_SHARES.mulWad(firstMod),
            futureBlock: uint32(block.number)
        });

        // 4. Check slashable stake at the deallocation effect block
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: DEFAULT_OPERATOR_SHARES.mulWad(secondMod),
            futureBlock: uint32(block.number + DEALLOCATION_DELAY + 1)
        });

        // Warp to deallocation effect block
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);

        // 5. Check slashable stake at the deallocation effect block
        _checkSlashableStake({
            operatorSet: defaultOperatorSet,
            operator: defaultOperator,
            strategies: defaultStrategies,
            expectedSlashableStake: DEFAULT_OPERATOR_SHARES.mulWad(secondMod)
        });
    }

    /// Allocates all of magnitude to a single strategy to an operatorSet.
    /// Deallocate some portion. Finally, slash while deallocation is pending
    function testFuzz_SlashWhileDeallocationPending(Randomness r) public rand(r) {
        // Initialize state
        AllocateParams[] memory allocateParams = r.AllocateParams(defaultAVS, 1, 1);
        AllocateParams[] memory deallocateParams = r.DeallocateParams(allocateParams);
        CreateSetParams[] memory createSetParams = r.CreateSetParams(allocateParams);
        RegisterParams memory registerParams = r.RegisterParams(allocateParams);
        SlashingParams memory slashingParams = r.SlashingParams(defaultOperator, allocateParams[0]);

        delegationManagerMock.setOperatorShares(defaultOperator, allocateParams[0].strategies[0], DEFAULT_OPERATOR_SHARES);

        cheats.prank(defaultAVS);
        allocationManager.createOperatorSets(defaultAVS, createSetParams);
        cheats.startPrank(defaultOperator);
        allocationManager.registerForOperatorSets(defaultOperator, registerParams);

        // Allocate
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Deallocate
        allocationManager.modifyAllocations(defaultOperator, deallocateParams);
        uint32 deallocationEffectBlock = uint32(block.number + DEALLOCATION_DELAY + 1);
        cheats.stopPrank();

        // Check slashable stake after deallocation (still pending; no change)
        _checkSlashableStake({
            operatorSet: allocateParams[0].operatorSet,
            operator: defaultOperator,
            strategies: allocateParams[0].strategies,
            expectedSlashableStake: allocateParams[0].newMagnitudes[0]
        });

        // Check slashable stake after deallocation takes effect, before slashing
        _checkSlashableStake({
            operatorSet: allocateParams[0].operatorSet,
            operator: defaultOperator,
            strategies: allocateParams[0].strategies,
            expectedSlashableStake: deallocateParams[0].newMagnitudes[0],
            futureBlock: deallocationEffectBlock
        });

        uint magnitudeAllocated = allocateParams[0].newMagnitudes[0];
        uint magnitudeDeallocated = magnitudeAllocated - deallocateParams[0].newMagnitudes[0];
        uint magnitudeSlashed = magnitudeAllocated.mulWad(slashingParams.wadsToSlash[0]);
        uint expectedCurrentMagnitude = magnitudeAllocated - magnitudeSlashed;
        int128 expectedPendingDiff =
            -int128(uint128(magnitudeDeallocated - magnitudeDeallocated.mulWadRoundUp(slashingParams.wadsToSlash[0])));

        // Slash
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashingParams);

        // Check slashable stake after slash
        _checkSlashableStake({
            operatorSet: allocateParams[0].operatorSet,
            operator: defaultOperator,
            strategies: allocateParams[0].strategies,
            expectedSlashableStake: expectedCurrentMagnitude
        });

        // Check slashable stake after deallocation takes effect
        // Add 1 slippage for rounding down slashable stake
        _checkSlashableStake({
            operatorSet: allocateParams[0].operatorSet,
            operator: defaultOperator,
            strategies: allocateParams[0].strategies,
            expectedSlashableStake: expectedCurrentMagnitude - uint128(-expectedPendingDiff) - 1,
            futureBlock: deallocationEffectBlock
        });

        cheats.roll(deallocationEffectBlock);
        allocationManager.clearDeallocationQueue(defaultOperator, allocateParams[0].strategies, _maxNumToClear());

        // Check slashable stake after slash and deallocation
        // Add 1 slippage for rounding down slashable stake
        _checkSlashableStake({
            operatorSet: allocateParams[0].operatorSet,
            operator: defaultOperator,
            strategies: allocateParams[0].strategies,
            expectedSlashableStake: expectedCurrentMagnitude - uint128(-expectedPendingDiff) - 1
        });
    }

    function testFuzz_allocate_deregister(Randomness r) public rand(r) {
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        cheats.prank(defaultOperator);
        allocationManager.deregisterFromOperatorSets(
            DeregisterParams(defaultOperator, defaultOperatorSet.avs, defaultOperatorSet.id.toArrayU32())
        );

        // Check slashable stake right after deregistration
        _checkSlashableStake({
            operatorSet: allocateParams[0].operatorSet,
            operator: defaultOperator,
            strategies: allocateParams[0].strategies,
            expectedSlashableStake: DEFAULT_OPERATOR_SHARES.mulWad(5e17)
        });

        // Assert slashable stake after deregistration delay is 0
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);
        _checkSlashableStake({
            operatorSet: allocateParams[0].operatorSet,
            operator: defaultOperator,
            strategies: allocateParams[0].strategies,
            expectedSlashableStake: 0
        });
    }
}

contract AllocationManagerUnitTests_isOperatorSlashable is AllocationManagerUnitTests {
    using SlashingLib for *;
    using ArrayLib for *;

    function test_registeredOperator() public view {
        assertEq(
            allocationManager.isOperatorSlashable(defaultOperator, defaultOperatorSet), true, "registered operator should be slashable"
        );
        assertEq(allocationManager.isMemberOfOperatorSet(defaultOperator, defaultOperatorSet), true, "operator should be member of set");
    }

    function test_deregisteredOperatorAndSlashable() public {
        // 1. deregister defaultOperator from defaultOperator set
        uint32 deregisterBlock = uint32(block.number);
        cheats.prank(defaultOperator);
        allocationManager.deregisterFromOperatorSets(
            DeregisterParams(defaultOperator, defaultOperatorSet.avs, defaultOperatorSet.id.toArrayU32())
        );
        assertEq(
            allocationManager.isMemberOfOperatorSet(defaultOperator, defaultOperatorSet), false, "operator should not be member of set"
        );

        // 2. assert operator is still slashable
        assertEq(
            allocationManager.isOperatorSlashable(defaultOperator, defaultOperatorSet), true, "deregistered operator should be slashable"
        );

        // 3. roll blocks forward to slashableUntil block assert still slashable
        cheats.roll(deregisterBlock + DEALLOCATION_DELAY);
        assertEq(
            allocationManager.isOperatorSlashable(defaultOperator, defaultOperatorSet), true, "deregistered operator should be slashable"
        );

        // 4. roll 1 block forward and assert not slashable
        cheats.roll(deregisterBlock + DEALLOCATION_DELAY + 1);
        assertEq(
            allocationManager.isOperatorSlashable(defaultOperator, defaultOperatorSet),
            false,
            "deregistered operator should not be slashable"
        );
    }
}

contract AllocationManagerUnitTests_getMaxMagnitudesAtBlock is AllocationManagerUnitTests {
    using ArrayLib for *;

    function testFuzz_correctness(Randomness r) public rand(r) {
        // Randomly allocate
        AllocateParams[] memory allocateParams = _randAllocateParams_DefaultOpSet();
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Slash first time
        SlashingParams memory slashParams = SlashingParams({
            operator: defaultOperator,
            operatorSetId: defaultOperatorSet.id,
            strategies: defaultStrategies,
            wadsToSlash: r.Uint256(0.1 ether, 0.99 ether).toArrayU256(),
            description: "test"
        });
        uint32 firstSlashBlock = uint32(block.number);
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashParams);
        uint64 maxMagnitudeAfterFirstSlash = allocationManager.getMaxMagnitude(defaultOperator, strategyMock);

        // Warp to random block (avoid uint32 wrap/underflow)
        uint32 maxDelta = type(uint32).max - uint32(block.number);
        uint32 delta = maxDelta == 0 ? 0 : r.Uint32(1, maxDelta);
        uint32 secondSlashBlock = uint32(block.number) + delta;
        cheats.roll(secondSlashBlock);

        // Slash second time
        slashParams.wadsToSlash = (r.Uint64(0.1 ether, 0.99 ether)).toArrayU256();
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(defaultAVS, slashParams);
        uint64 maxMagnitudeAfterSecondSlash = allocationManager.getMaxMagnitude(defaultOperator, strategyMock);

        // Warp to a block after the second slash (avoid uint32 wrap/underflow)
        uint32 maxPostDelta = type(uint32).max - uint32(block.number);
        uint32 postDelta = maxPostDelta == 0 ? 0 : r.Uint32(1, maxPostDelta);
        cheats.roll(uint32(block.number) + postDelta);

        // Validate get max magnitudes at block
        assertEq(
            allocationManager.getMaxMagnitudesAtBlock(defaultOperator, defaultStrategies, firstSlashBlock)[0],
            maxMagnitudeAfterFirstSlash,
            "max magnitude after first slash not correct"
        );

        assertEq(
            allocationManager.getMaxMagnitudesAtBlock(defaultOperator, defaultStrategies, secondSlashBlock)[0],
            maxMagnitudeAfterSecondSlash,
            "max magnitude after second slash not correct"
        );
    }
}

contract AllocationManagerUnitTests_getAllocatedStake is AllocationManagerUnitTests {
    using ArrayLib for *;
    using SlashingLib for *;

    /// Allocates to `firstMod` magnitude and validates allocated stake is correct
    function testFuzz_allocate(Randomness r) public rand(r) {
        // Generate allocation for `strategyMock`, we allocate half
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        uint[][] memory allocatedStake =
            allocationManager.getAllocatedStake(defaultOperatorSet, defaultOperator.toArray(), defaultStrategies);

        assertEq(allocatedStake[0][0], DEFAULT_OPERATOR_SHARES.mulWad(5e17), "allocated stake not correct");
    }

    /// Allocates to `firstMod` magnitude and then deallocate to `secondMod` magnitude
    /// Validates allocated stake is updated even after deallocation is cleared in storage
    function testFuzz_allocate_deallocate(Randomness r) public rand(r) {
        // Bound allocation and deallocation
        uint64 firstMod = r.Uint64(1, WAD);
        uint64 secondMod = r.Uint64(0, firstMod - 1);

        // 1. Allocate magnitude to default registered set & warp to allocation complete block
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, firstMod);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // 2. Deallocate
        allocateParams = _newAllocateParams(defaultOperatorSet, secondMod);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);

        // 3. Check allocated stake right after deallocation - shouldn't be updated
        uint[][] memory allocatedStake =
            allocationManager.getAllocatedStake(defaultOperatorSet, defaultOperator.toArray(), defaultStrategies);
        assertEq(allocatedStake[0][0], DEFAULT_OPERATOR_SHARES.mulWad(firstMod), "allocated stake not correct");

        // 4. Check slashable stake at the deallocation effect block
        // Warp to deallocation effect block
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);

        allocatedStake = allocationManager.getAllocatedStake(defaultOperatorSet, defaultOperator.toArray(), defaultStrategies);
        assertEq(allocatedStake[0][0], DEFAULT_OPERATOR_SHARES.mulWad(secondMod), "allocated stake not correct");
    }

    /// Allocates to `firstMod` magnitude and then deregisters the operator.
    /// Validates allocated stake is nonzero even after deregistration delay
    function testFuzz_allocate_deregister(Randomness r) public rand(r) {
        // 1. Generate allocation for `strategyMock`, we allocate half
        AllocateParams[] memory allocateParams = _newAllocateParams(defaultOperatorSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // 2. Deregister from operator set & warp to deregistration effect block
        cheats.prank(defaultOperator);
        allocationManager.deregisterFromOperatorSets(
            DeregisterParams(defaultOperator, defaultOperatorSet.avs, defaultOperatorSet.id.toArrayU32())
        );
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);

        // 3. Check allocated stake
        uint[][] memory allocatedStake =
            allocationManager.getAllocatedStake(defaultOperatorSet, defaultOperator.toArray(), defaultStrategies);
        assertEq(allocatedStake[0][0], DEFAULT_OPERATOR_SHARES.mulWad(5e17), "allocated stake should remain same after deregistration");
    }
}

contract AllocationManagerUnitTests_isRedistributingOperatorSet is AllocationManagerUnitTests {
    function testFuzz_isRedistributingOperatorSet(Randomness r) public rand(r) {
        assertEq(allocationManager.isRedistributingOperatorSet(defaultOperatorSet), false, "operator set should not be redistributing");

        OperatorSet memory redistributingOpSet = OperatorSet(defaultAVS, defaultOperatorSet.id + 1);
        address redistributionRecipient = r.Address();
        _createRedistributingOperatorSet(redistributingOpSet, defaultStrategies, redistributionRecipient);
        assertEq(allocationManager.isRedistributingOperatorSet(redistributingOpSet), true, "operator set should be redistributing");
        assertEq(
            allocationManager.getRedistributionRecipient(redistributingOpSet),
            redistributionRecipient,
            "redistribution recipient should be correct"
        );
    }
}

contract AllocationManagerUnitTests_isOperatorRedistributable is AllocationManagerUnitTests {
    using SlashingLib for *;
    using ArrayLib for *;

    function testFuzz_nonRedistributableSet(Randomness r) public rand(r) {
        // Assert defaultOperator is not redistributable
        assertFalse(allocationManager.isOperatorRedistributable(defaultOperator), "operator should not be redistributable");
    }

    function testFuzz_registered_notAllocated(Randomness r) public rand(r) {
        // Create redistributing operatorSet
        OperatorSet memory redistributingOpSet = OperatorSet(defaultAVS, defaultOperatorSet.id + 1);
        address redistributionRecipient = r.Address();
        _createRedistributingOperatorSet(redistributingOpSet, defaultStrategies, redistributionRecipient);

        // Register operator to redistributing operatorSet
        _registerOperator(defaultOperator);
        cheats.prank(defaultOperator);
        uint32[] memory operatorSetIds = new uint32[](1);
        operatorSetIds[0] = redistributingOpSet.id;
        allocationManager.registerForOperatorSets(defaultOperator, RegisterParams(defaultAVS, operatorSetIds, ""));

        // Operator should not be redistributable since it's not allocated
        assertTrue(allocationManager.isOperatorRedistributable(defaultOperator), "operator should be redistributable");
    }

    function testFuzz_redistributableSet_allocated_notRegistered(Randomness r) public rand(r) {
        // Create redistributing operatorSet
        OperatorSet memory redistributingOpSet = OperatorSet(defaultAVS, defaultOperatorSet.id + 1);
        address redistributionRecipient = r.Address();
        _createRedistributingOperatorSet(redistributingOpSet, defaultStrategies, redistributionRecipient);

        // Allocate to redistributing operatorSet
        AllocateParams[] memory allocateParams = _newAllocateParams(redistributingOpSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Operator should not be redistributable since it's not slashable
        assertFalse(allocationManager.isOperatorRedistributable(defaultOperator), "operator should not be redistributable");
    }

    function testFuzz_allocate_register_deregister(Randomness r) public rand(r) {
        // Create redistributing operatorSet
        OperatorSet memory redistributingOpSet = OperatorSet(defaultAVS, defaultOperatorSet.id + 1);
        address redistributionRecipient = r.Address();
        _createRedistributingOperatorSet(redistributingOpSet, defaultStrategies, redistributionRecipient);

        // Allocate to redistributing operatorSet
        AllocateParams[] memory allocateParams = _newAllocateParams(redistributingOpSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Register operator to redistributing operatorSet
        _registerOperator(defaultOperator);
        cheats.prank(defaultOperator);
        uint32[] memory operatorSetIds = new uint32[](1);
        operatorSetIds[0] = redistributingOpSet.id;
        allocationManager.registerForOperatorSets(defaultOperator, RegisterParams(defaultAVS, operatorSetIds, ""));

        // Deregister operator from redistributing operatorSet
        cheats.prank(defaultOperator);
        allocationManager.deregisterFromOperatorSets(DeregisterParams(defaultOperator, defaultAVS, operatorSetIds));

        // Operator should be redistributable
        assertTrue(allocationManager.isOperatorRedistributable(defaultOperator), "operator should be redistributable");

        // Warp past deallocation delay
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);

        // Operator should not be redistributable
        assertFalse(allocationManager.isOperatorRedistributable(defaultOperator), "operator should not be redistributable");
    }

    function testFuzz_allocate_register_deallocate(Randomness r) public rand(r) {
        // Create redistributing operatorSet
        OperatorSet memory redistributingOpSet = OperatorSet(defaultAVS, defaultOperatorSet.id + 1);
        address redistributionRecipient = r.Address();
        _createRedistributingOperatorSet(redistributingOpSet, defaultStrategies, redistributionRecipient);

        // Allocate to redistributing operatorSet
        AllocateParams[] memory allocateParams = _newAllocateParams(redistributingOpSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, allocateParams);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        // Register operator to redistributing operatorSet
        _registerOperator(defaultOperator);
        cheats.prank(defaultOperator);
        uint32[] memory operatorSetIds = new uint32[](1);
        operatorSetIds[0] = redistributingOpSet.id;
        allocationManager.registerForOperatorSets(defaultOperator, RegisterParams(defaultAVS, operatorSetIds, ""));

        // Deallocate from redistributing operatorSet
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(redistributingOpSet, 0));

        // Operator should be redistributable
        assertTrue(allocationManager.isOperatorRedistributable(defaultOperator), "operator should be redistributable");

        // Warp past deallocation delay
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);

        // Operator should be redistributable (still registered)
        assertTrue(allocationManager.isOperatorRedistributable(defaultOperator), "operator should be redistributable");
    }
}

contract AllocationManagerUnitTests_setAllocationDelay is AllocationManagerUnitTests {
    /// @notice Tests that newly registered operator has delay and isSet fields set immediately in raw storage
    function test_setAllocationDelay_newlyRegistered_setsDelayAndIsSetImmediately() public {
        address operator = address(0x456);
        uint32 delay = 100;

        // Register operator
        delegationManagerMock.setIsOperator(operator, true);

        // Call setAllocationDelay as DelegationManager (triggers newlyRegistered=true path)
        cheats.prank(address(delegationManagerMock));
        allocationManager.setAllocationDelay(operator, delay);

        // Verify raw storage: delay and isSet should be set immediately, not just pendingDelay
        AllocationDelayInfo memory info = AllocationManagerHarness(address(allocationManager)).getAllocationDelayInfoRaw(operator);
        assertEq(info.delay, delay, "delay field should be set immediately");
        assertTrue(info.isSet, "isSet should be true immediately");
        assertEq(info.pendingDelay, delay, "pendingDelay should also be set");
        assertEq(info.effectBlock, uint32(block.number), "effectBlock should be current block");
    }

    /// @notice Tests that existing operator update does NOT set delay/isSet immediately
    function test_setAllocationDelay_existingOperator_delayNotSetImmediately() public {
        address operator = address(0x456);
        uint32 initialDelay = 100;
        uint32 newDelay = 200;

        // Register operator and set initial delay
        delegationManagerMock.setIsOperator(operator, true);
        cheats.prank(address(delegationManagerMock));
        allocationManager.setAllocationDelay(operator, initialDelay);

        // Update delay as the operator (not newly registered)
        cheats.prank(operator);
        allocationManager.setAllocationDelay(operator, newDelay);

        // Verify raw storage: delay should still be initialDelay until effectBlock
        AllocationDelayInfo memory info = AllocationManagerHarness(address(allocationManager)).getAllocationDelayInfoRaw(operator);
        assertEq(info.delay, initialDelay, "delay should not change until effectBlock");
        assertEq(info.pendingDelay, newDelay, "pendingDelay should be updated");
        assertTrue(info.isSet, "isSet should still be true");
    }
}

/// @title AllocationManagerUnitTests_pauseStrategy
/// @notice Unit tests for the per-strategy `pause(IStrategy,uint8)`, `unpause(IStrategy,uint8)`
///         and `paused(IStrategy,PauseAction)` overloads.
contract AllocationManagerUnitTests_pauseStrategy is AllocationManagerUnitTests {
    using ArrayLib for *;

    uint8 internal constant FLAG_NONE = 0;
    uint8 internal constant FLAG_ALLOCATION = 1;
    uint8 internal constant FLAG_SLASHING = 2;
    uint8 internal constant FLAG_ALL = 3;

    /// @dev Storage slot of `_strategyPaused` (see `forge inspect AllocationManager storageLayout`).
    uint internal constant STRATEGY_PAUSED_SLOT = 168;

    function _rawFlag(IStrategy strategy) internal view returns (uint) {
        return uint(cheats.load(address(allocationManager), keccak256(abi.encode(address(strategy), STRATEGY_PAUSED_SLOT))));
    }

    function _assertFlag(IStrategy strategy, uint8 flag) internal view {
        assertEq(
            allocationManager.paused(strategy, PauseAction.ALLOCATION), flag & FLAG_ALLOCATION != 0, "ALLOCATION paused status mismatch"
        );
        assertEq(allocationManager.paused(strategy, PauseAction.SLASHING), flag & FLAG_SLASHING != 0, "SLASHING paused status mismatch");
        assertEq(_rawFlag(strategy), flag, "raw flag mismatch");
    }

    /// -----------------------------------------------------------------------
    /// pause(IStrategy, uint8)
    /// -----------------------------------------------------------------------

    function testFuzz_Revert_pause_NotPauser(address caller, uint8 flag) public filterFuzzedAddressInputs(caller) {
        cheats.assume(caller != pauser && caller != address(this));
        cheats.prank(caller);
        cheats.expectRevert(IPausable.OnlyPauser.selector);
        allocationManager.pause(strategyMock, flag);
    }

    function test_Revert_pause_UnpauserIsNotPauser() public {
        cheats.prank(unpauser);
        cheats.expectRevert(IPausable.OnlyPauser.selector);
        allocationManager.pause(strategyMock, FLAG_ALLOCATION);
    }

    function testFuzz_Revert_pause_FlagGreaterThanThree(uint8 flag) public {
        flag = uint8(bound(flag, 4, type(uint8).max));
        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.pause(strategyMock, flag);
        _assertFlag(strategyMock, FLAG_NONE);
    }

    function testFuzz_Revert_pause_FlagGreaterThanThree_WhenAllPaused(uint8 flag) public {
        flag = uint8(bound(flag, 4, type(uint8).max));
        _pauseStrategy(strategyMock, FLAG_ALL);
        // Even a superset of the current flag (e.g. 7, 0xff) is rejected.
        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.pause(strategyMock, flag);
        _assertFlag(strategyMock, FLAG_ALL);
    }

    function test_Revert_pause_CannotClearBits() public {
        _pauseStrategy(strategyMock, FLAG_ALLOCATION);
        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.pause(strategyMock, FLAG_SLASHING);

        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.pause(strategyMock, FLAG_NONE);

        _assertFlag(strategyMock, FLAG_ALLOCATION);
    }

    /// @notice Exhaustively checks every (current, new) combination with current in [0,3] and new in [0,7].
    function test_pause_SetOnlySemantics_Exhaustive() public {
        for (uint8 current = 0; current <= 3; ++current) {
            for (uint8 next = 0; next <= 7; ++next) {
                IStrategy strategy = IStrategy(address(uint160(0x1000 + uint(current) * 16 + next)));
                _pauseStrategy(strategy, current);
                _assertFlag(strategy, current);

                bool valid = next <= 3 && (next & current) == current;
                if (valid) {
                    cheats.expectEmit(true, true, true, true, address(allocationManager));
                    emit StrategyPauseStatusSet(address(this), strategy, next);
                    allocationManager.pause(strategy, next);
                    _assertFlag(strategy, next);
                } else {
                    cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
                    allocationManager.pause(strategy, next);
                    _assertFlag(strategy, current);
                }
            }
        }
    }

    function testFuzz_pause_SetOnlySemantics(uint8 current, uint8 next) public {
        current = uint8(bound(current, 0, 3));
        _pauseStrategy(strategyMock, current);

        if (next <= 3 && (next & current) == current) {
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit StrategyPauseStatusSet(address(this), strategyMock, next);
            allocationManager.pause(strategyMock, next);
            _assertFlag(strategyMock, next);
        } else {
            cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
            allocationManager.pause(strategyMock, next);
            _assertFlag(strategyMock, current);
        }
    }

    function testFuzz_pause_Idempotent(uint8 flag) public {
        flag = uint8(bound(flag, 0, 3));
        _pauseStrategy(strategyMock, flag);

        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit StrategyPauseStatusSet(address(this), strategyMock, flag);
        allocationManager.pause(strategyMock, flag);

        _assertFlag(strategyMock, flag);
    }

    function test_pause_EmitsEvent_FromSecondPauser() public {
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit StrategyPauseStatusSet(pauser, strategyMock, FLAG_SLASHING);
        cheats.prank(pauser);
        allocationManager.pause(strategyMock, FLAG_SLASHING);
        _assertFlag(strategyMock, FLAG_SLASHING);
    }

    function test_pause_Success_Incremental() public {
        _pauseStrategy(strategyMock, FLAG_ALLOCATION);
        _assertFlag(strategyMock, FLAG_ALLOCATION);
        _pauseStrategy(strategyMock, FLAG_ALL);
        _assertFlag(strategyMock, FLAG_ALL);
    }

    /// @notice A strategy need not be in any operator set (or even be a contract) to be paused.
    function testFuzz_pause_AnyStrategyAddress(address strategy, uint8 flag) public {
        flag = uint8(bound(flag, 0, 3));
        _pauseStrategy(IStrategy(strategy), flag);
        _assertFlag(IStrategy(strategy), flag);
    }

    function testFuzz_pause_IndependentPerStrategy(Randomness r) public rand(r) {
        IStrategy a = IStrategy(r.Address());
        IStrategy b = IStrategy(r.Address());
        cheats.assume(a != b);
        uint8 flagA = uint8(r.Uint256(0, 4));
        uint8 flagB = uint8(r.Uint256(0, 4));

        _pauseStrategy(a, flagA);
        _assertFlag(a, flagA);
        _assertFlag(b, FLAG_NONE);

        _pauseStrategy(b, flagB);
        _assertFlag(a, flagA);
        _assertFlag(b, flagB);

        _unpauseStrategy(a, FLAG_NONE);
        _assertFlag(a, FLAG_NONE);
        _assertFlag(b, flagB);
    }

    /// -----------------------------------------------------------------------
    /// unpause(IStrategy, uint8)
    /// -----------------------------------------------------------------------

    function testFuzz_Revert_unpause_NotUnpauser(address caller, uint8 flag) public filterFuzzedAddressInputs(caller) {
        cheats.assume(caller != unpauser);
        _pauseStrategy(strategyMock, FLAG_ALL);
        cheats.prank(caller);
        cheats.expectRevert(IPausable.OnlyUnpauser.selector);
        allocationManager.unpause(strategyMock, flag);
    }

    function test_Revert_unpause_PauserIsNotUnpauser() public {
        _pauseStrategy(strategyMock, FLAG_ALL);
        cheats.expectRevert(IPausable.OnlyUnpauser.selector);
        allocationManager.unpause(strategyMock, FLAG_NONE);
        cheats.prank(pauser);
        cheats.expectRevert(IPausable.OnlyUnpauser.selector);
        allocationManager.unpause(strategyMock, FLAG_NONE);
    }

    function test_Revert_unpause_CannotSetNewBits() public {
        // Nothing paused: any non-zero flag tries to set a bit.
        for (uint8 flag = 1; flag <= 3; ++flag) {
            cheats.prank(unpauser);
            cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
            allocationManager.unpause(strategyMock, flag);
        }

        _pauseStrategy(strategyMock, FLAG_ALLOCATION);
        cheats.prank(unpauser);
        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.unpause(strategyMock, FLAG_SLASHING);
        cheats.prank(unpauser);
        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.unpause(strategyMock, FLAG_ALL);

        _assertFlag(strategyMock, FLAG_ALLOCATION);
    }

    function testFuzz_Revert_unpause_FlagGreaterThanThree(uint8 flag) public {
        flag = uint8(bound(flag, 4, type(uint8).max));
        _pauseStrategy(strategyMock, FLAG_ALL);
        cheats.prank(unpauser);
        cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
        allocationManager.unpause(strategyMock, flag);
        _assertFlag(strategyMock, FLAG_ALL);
    }

    /// @notice Exhaustively checks every (current, new) combination with current in [0,3] and new in [0,7].
    function test_unpause_ClearOnlySemantics_Exhaustive() public {
        for (uint8 current = 0; current <= 3; ++current) {
            for (uint8 next = 0; next <= 7; ++next) {
                IStrategy strategy = IStrategy(address(uint160(0x2000 + uint(current) * 16 + next)));
                _pauseStrategy(strategy, current);

                bool valid = (next & ~current) == 0;
                cheats.prank(unpauser);
                if (valid) {
                    cheats.expectEmit(true, true, true, true, address(allocationManager));
                    emit StrategyPauseStatusSet(unpauser, strategy, next);
                    allocationManager.unpause(strategy, next);
                    _assertFlag(strategy, next);
                } else {
                    cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
                    allocationManager.unpause(strategy, next);
                    _assertFlag(strategy, current);
                }
            }
        }
    }

    function testFuzz_unpause_ClearOnlySemantics(uint8 current, uint8 next) public {
        current = uint8(bound(current, 0, 3));
        _pauseStrategy(strategyMock, current);

        cheats.prank(unpauser);
        if ((next & ~current) == 0) {
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit StrategyPauseStatusSet(unpauser, strategyMock, next);
            allocationManager.unpause(strategyMock, next);
            _assertFlag(strategyMock, next);
        } else {
            cheats.expectRevert(IPausable.InvalidNewPausedStatus.selector);
            allocationManager.unpause(strategyMock, next);
            _assertFlag(strategyMock, current);
        }
    }

    function testFuzz_unpause_Idempotent(uint8 flag) public {
        flag = uint8(bound(flag, 0, 3));
        _pauseStrategy(strategyMock, flag);

        // Unpausing to the current value is a no-op that still emits.
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit StrategyPauseStatusSet(unpauser, strategyMock, flag);
        _unpauseStrategy(strategyMock, flag);
        _assertFlag(strategyMock, flag);
    }

    function test_unpause_Success_Incremental() public {
        _pauseStrategy(strategyMock, FLAG_ALL);

        _unpauseStrategy(strategyMock, FLAG_SLASHING);
        _assertFlag(strategyMock, FLAG_SLASHING);

        _unpauseStrategy(strategyMock, FLAG_NONE);
        _assertFlag(strategyMock, FLAG_NONE);

        // Can be re-paused after a full unpause.
        _pauseStrategy(strategyMock, FLAG_ALLOCATION);
        _assertFlag(strategyMock, FLAG_ALLOCATION);
    }

    /// -----------------------------------------------------------------------
    /// paused(IStrategy, PauseAction)
    /// -----------------------------------------------------------------------

    function test_paused_DefaultsToFalse() public view {
        assertFalse(allocationManager.paused(strategyMock, PauseAction.ALLOCATION), "ALLOCATION should not be paused");
        assertFalse(allocationManager.paused(strategyMock, PauseAction.SLASHING), "SLASHING should not be paused");
    }

    function test_paused_AllFlags() public {
        for (uint8 flag = 0; flag <= 3; ++flag) {
            IStrategy strategy = IStrategy(address(uint160(0x3000 + flag)));
            _pauseStrategy(strategy, flag);
            assertEq(allocationManager.paused(strategy, PauseAction.ALLOCATION), flag == 1 || flag == 3, "ALLOCATION mismatch");
            assertEq(allocationManager.paused(strategy, PauseAction.SLASHING), flag == 2 || flag == 3, "SLASHING mismatch");
        }
    }

    /// @notice The view is served by the AllocationManagerView via `_delegateView`; reading it directly
    ///         from the view implementation against the proxy's storage must give the same answer.
    function testFuzz_paused_ReadsSameSlotAsView(uint8 flag) public {
        flag = uint8(bound(flag, 0, 3));
        // Write the raw slot directly and read it back through the delegated view.
        cheats.store(address(allocationManager), keccak256(abi.encode(address(strategyMock), STRATEGY_PAUSED_SLOT)), bytes32(uint(flag)));
        assertEq(allocationManager.paused(strategyMock, PauseAction.ALLOCATION), flag & FLAG_ALLOCATION != 0, "ALLOCATION mismatch");
        assertEq(allocationManager.paused(strategyMock, PauseAction.SLASHING), flag & FLAG_SLASHING != 0, "SLASHING mismatch");
    }

    /// @notice Per-strategy pause and the global pause bitmap are fully independent.
    function test_paused_IndependentOfGlobalPause() public {
        _pauseStrategy(strategyMock, FLAG_ALL);
        assertEq(allocationManager.paused(), 0, "global paused bitmap changed");
        assertFalse(allocationManager.paused(PAUSED_MODIFY_ALLOCATIONS), "global PAUSED_MODIFY_ALLOCATIONS set");
        assertFalse(allocationManager.paused(PAUSED_OPERATOR_SLASHING), "global PAUSED_OPERATOR_SLASHING set");

        _unpauseStrategy(strategyMock, FLAG_NONE);
        allocationManager.pauseAll();
        assertFalse(allocationManager.paused(strategyMock, PauseAction.ALLOCATION), "ALLOCATION paused by global pauseAll");
        assertFalse(allocationManager.paused(strategyMock, PauseAction.SLASHING), "SLASHING paused by global pauseAll");

        // Per-strategy pausing is not gated by the global pause.
        _pauseStrategy(strategyMock, FLAG_ALL);
        _assertFlag(strategyMock, FLAG_ALL);
        _unpauseStrategy(strategyMock, FLAG_NONE);
        _assertFlag(strategyMock, FLAG_NONE);
    }

    /// -----------------------------------------------------------------------
    /// Storage
    /// -----------------------------------------------------------------------

    /// @notice Pausing must not alter any other state read through the public getters.
    function test_pause_NoStorageCollision() public {
        // Build up some state first.
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, 5e17));
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
        cheats.prank(defaultAVS);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: uint(1e17).toArrayU256(),
                description: "test"
            })
        );

        Allocation memory allocBefore = allocationManager.getAllocation(defaultOperator, defaultOperatorSet, strategyMock);
        uint64 encumberedBefore = allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock);
        uint64 maxBefore = allocationManager.getMaxMagnitude(defaultOperator, strategyMock);
        uint64 allocatableBefore = allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock);
        uint slashCountBefore = allocationManager.getSlashCount(defaultOperatorSet);
        (bool isSetBefore, uint32 delayBefore) = allocationManager.getAllocationDelay(defaultOperator);
        address slasherBefore = allocationManager.getSlasher(defaultOperatorSet);
        address recipientBefore = allocationManager.getRedistributionRecipient(defaultOperatorSet);
        uint pausedBefore = allocationManager.paused();

        _pauseStrategy(strategyMock, FLAG_ALL);
        _pauseStrategy(IStrategy(address(0)), FLAG_ALL);
        _pauseStrategy(eigenStrategy, FLAG_ALL);

        Allocation memory allocAfter = allocationManager.getAllocation(defaultOperator, defaultOperatorSet, strategyMock);
        assertEq(allocAfter.currentMagnitude, allocBefore.currentMagnitude, "currentMagnitude changed");
        assertEq(allocAfter.pendingDiff, allocBefore.pendingDiff, "pendingDiff changed");
        assertEq(allocAfter.effectBlock, allocBefore.effectBlock, "effectBlock changed");
        assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock), encumberedBefore, "encumbered changed");
        assertEq(allocationManager.getMaxMagnitude(defaultOperator, strategyMock), maxBefore, "max changed");
        assertEq(allocationManager.getAllocatableMagnitude(defaultOperator, strategyMock), allocatableBefore, "allocatable changed");
        assertEq(allocationManager.getSlashCount(defaultOperatorSet), slashCountBefore, "slash count changed");
        (bool isSetAfter, uint32 delayAfter) = allocationManager.getAllocationDelay(defaultOperator);
        assertEq(isSetAfter, isSetBefore, "delay isSet changed");
        assertEq(delayAfter, delayBefore, "delay changed");
        assertEq(allocationManager.getSlasher(defaultOperatorSet), slasherBefore, "slasher changed");
        assertEq(allocationManager.getRedistributionRecipient(defaultOperatorSet), recipientBefore, "recipient changed");
        assertEq(allocationManager.paused(), pausedBefore, "global paused changed");
        assertTrue(allocationManager.isOperatorSet(defaultOperatorSet), "operator set disappeared");
        assertTrue(allocationManager.isMemberOfOperatorSet(defaultOperator, defaultOperatorSet), "membership changed");
        assertEq(allocationManager.getStrategiesInOperatorSet(defaultOperatorSet).length, 1, "strategies changed");

        // Flag lives exactly at keccak(strategy, 168).
        assertEq(_rawFlag(strategyMock), FLAG_ALL, "flag not at expected slot");
        assertEq(_rawFlag(IStrategy(address(0))), FLAG_ALL, "zero-address flag not at expected slot");
    }
}

/// @title AllocationManagerUnitTests_ModifyAllocations_StrategyPaused
/// @notice Unit tests for `modifyAllocations` when a strategy's ALLOCATION/SLASHING action is paused.
contract AllocationManagerUnitTests_ModifyAllocations_StrategyPaused is AllocationManagerUnitTests {
    using ArrayLib for *;

    uint8 internal constant FLAG_ALLOCATION = 1;
    uint8 internal constant FLAG_SLASHING = 2;
    uint8 internal constant FLAG_ALL = 3;

    IStrategy internal stratA = IStrategy(address(0xA11));
    IStrategy internal stratB = IStrategy(address(0xB22));
    OperatorSet internal twoStratSet;

    function setUp() public override {
        super.setUp();
        IStrategy[] memory strategies = new IStrategy[](2);
        strategies[0] = stratA;
        strategies[1] = stratB;
        twoStratSet = _createOperatorSet(OperatorSet(defaultAVS, 1), strategies);
        _registerForOperatorSet(defaultOperator, twoStratSet);
        _grantDelegatedStake(defaultOperator, twoStratSet, DEFAULT_OPERATOR_SHARES);
    }

    function _allocate(OperatorSet memory operatorSet, IStrategy strategy, uint64 magnitude) internal {
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(
            defaultOperator,
            AllocateParams({operatorSet: operatorSet, strategies: strategy.toArray(), newMagnitudes: magnitude.toArrayU64()}).toArray()
        );
    }

    function _expectAllocateRevert(OperatorSet memory operatorSet, IStrategy strategy, uint64 magnitude, bytes4 err) internal {
        AllocateParams[] memory params =
            AllocateParams({operatorSet: operatorSet, strategies: strategy.toArray(), newMagnitudes: magnitude.toArrayU64()}).toArray();
        cheats.prank(defaultOperator);
        cheats.expectRevert(err);
        allocationManager.modifyAllocations(defaultOperator, params);
    }

    /// -----------------------------------------------------------------------
    /// Reverts
    /// -----------------------------------------------------------------------

    function test_Revert_StrategyAllocationsPaused_FromZero() public {
        _pauseStrategy(strategyMock, FLAG_ALLOCATION);
        _expectAllocateRevert(defaultOperatorSet, strategyMock, 1, StrategyAllocationsPaused.selector);
    }

    function test_Revert_StrategyAllocationsPaused_BothFlags() public {
        _pauseStrategy(strategyMock, FLAG_ALL);
        _expectAllocateRevert(defaultOperatorSet, strategyMock, 5e17, StrategyAllocationsPaused.selector);
    }

    function testFuzz_Revert_StrategyAllocationsPaused_IncreaseExisting(Randomness r) public rand(r) {
        uint64 initial = r.Uint64(1, WAD - 1);
        uint64 increased = r.Uint64(initial + 1, WAD + 1);

        _allocate(defaultOperatorSet, strategyMock, initial);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        _pauseStrategy(strategyMock, FLAG_ALLOCATION);
        _expectAllocateRevert(defaultOperatorSet, strategyMock, increased, StrategyAllocationsPaused.selector);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: initial, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: initial, max: WAD, allocatable: WAD - initial})
        });
    }

    /// @notice The pause check runs before the InsufficientMagnitude check.
    function test_Revert_StrategyAllocationsPaused_PrecedesInsufficientMagnitude() public {
        _allocate(defaultOperatorSet, strategyMock, WAD);
        OperatorSet memory otherSet = _createOperatorSet(OperatorSet(defaultAVS, 2), defaultStrategies);

        _expectAllocateRevert(otherSet, strategyMock, 1, InsufficientMagnitude.selector);

        _pauseStrategy(strategyMock, FLAG_ALLOCATION);
        _expectAllocateRevert(otherSet, strategyMock, 1, StrategyAllocationsPaused.selector);
    }

    /// @notice Pre-existing checks (pending modification, same magnitude) still run before the pause check.
    function test_Revert_ExistingChecksPrecedePause() public {
        _allocate(defaultOperatorSet, strategyMock, 5e17);
        _pauseStrategy(strategyMock, FLAG_ALLOCATION);

        // Allocation still pending
        _expectAllocateRevert(defaultOperatorSet, strategyMock, 6e17, ModificationAlreadyPending.selector);

        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
        _expectAllocateRevert(defaultOperatorSet, strategyMock, 5e17, SameMagnitude.selector);
    }

    /// @notice Global PAUSED_MODIFY_ALLOCATIONS still takes precedence over the per-strategy pause.
    function testFuzz_Revert_GlobalPauseTakesPrecedence(uint8 flag) public {
        flag = uint8(bound(flag, 0, 3));
        _pauseStrategy(strategyMock, flag);
        allocationManager.pause(2**PAUSED_MODIFY_ALLOCATIONS);
        _expectAllocateRevert(defaultOperatorSet, strategyMock, 5e17, IPausable.CurrentlyPaused.selector);
    }

    /// @notice A batched call that increases a paused strategy reverts atomically, including the
    ///         allocations to unpaused strategies earlier in the batch.
    function test_Revert_BatchContainingPausedStrategy_IsAtomic() public {
        _pauseStrategy(stratB, FLAG_ALLOCATION);

        uint64[] memory mags = new uint64[](2);
        mags[0] = 5e17;
        mags[1] = 5e17;
        IStrategy[] memory strategies = new IStrategy[](2);
        strategies[0] = stratA;
        strategies[1] = stratB;

        cheats.prank(defaultOperator);
        cheats.expectRevert(StrategyAllocationsPaused.selector);
        allocationManager.modifyAllocations(
            defaultOperator, AllocateParams({operatorSet: twoStratSet, strategies: strategies, newMagnitudes: mags}).toArray()
        );

        assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, stratA), 0, "stratA should not be allocated");
        assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, stratB), 0, "stratB should not be allocated");
    }

    /// -----------------------------------------------------------------------
    /// Success
    /// -----------------------------------------------------------------------

    /// @notice Only bit 0 blocks allocation increases; SLASHING alone does not.
    function testFuzz_modifyAllocations_OnlyAllocationBitBlocks(uint8 flag, uint64 magnitude) public {
        flag = uint8(bound(flag, 0, 3));
        magnitude = uint64(bound(magnitude, 1, WAD));
        _pauseStrategy(strategyMock, flag);

        if (flag & FLAG_ALLOCATION != 0) {
            _expectAllocateRevert(defaultOperatorSet, strategyMock, magnitude, StrategyAllocationsPaused.selector);
        } else {
            _checkAllocationEvents(defaultOperator, defaultOperatorSet, strategyMock, magnitude, magnitude, _defaultAllocEffectBlock());
            _allocate(defaultOperatorSet, strategyMock, magnitude);
            assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock), magnitude, "encumbered mismatch");
        }
    }

    function test_modifyAllocations_SlashingPausedDoesNotBlockAllocation() public {
        _pauseStrategy(strategyMock, FLAG_SLASHING);
        _allocate(defaultOperatorSet, strategyMock, WAD);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: WAD, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: WAD, max: WAD, allocatable: 0})
        });
    }

    /// @notice Slashable deallocations of a paused strategy are queued and complete normally.
    function testFuzz_modifyAllocations_SlashableDeallocationWhilePaused(Randomness r) public rand(r) {
        uint64 initial = r.Uint64(1, WAD + 1);
        uint64 decreased = r.Uint64(0, initial);
        uint8 flag = uint8(r.Uint256(1, 4));

        _allocate(defaultOperatorSet, strategyMock, initial);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
        _pauseStrategy(strategyMock, flag);

        uint32 effectBlock = uint32(block.number + DEALLOCATION_DELAY + 1);
        _checkDeallocationEvent(defaultOperator, defaultOperatorSet, strategyMock, decreased, effectBlock);
        _allocate(defaultOperatorSet, strategyMock, decreased);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({
                currentMagnitude: initial,
                pendingDiff: -int128(uint128(initial - decreased)),
                effectBlock: effectBlock
            }),
            expectedMagnitudes: Magnitudes({encumbered: initial, max: WAD, allocatable: WAD - initial})
        });

        cheats.roll(effectBlock);
        allocationManager.clearDeallocationQueue(defaultOperator, strategyMock.toArray(), _maxNumToClear());

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: decreased, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: decreased, max: WAD, allocatable: WAD - decreased})
        });
    }

    /// @notice Non-slashable deallocations (operator not registered) of a paused strategy are instant.
    function testFuzz_modifyAllocations_NonSlashableDeallocationWhilePaused(Randomness r) public rand(r) {
        uint64 initial = r.Uint64(1, WAD + 1);
        uint64 decreased = r.Uint64(0, initial);

        // Operator is not registered for this set, so allocations to it are never slashable.
        OperatorSet memory unregisteredSet = _createOperatorSet(OperatorSet(defaultAVS, 3), defaultStrategies);
        _allocate(unregisteredSet, strategyMock, initial);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        _pauseStrategy(strategyMock, FLAG_ALL);
        _checkAllocationEvents(defaultOperator, unregisteredSet, strategyMock, decreased, decreased, uint32(block.number));
        _allocate(unregisteredSet, strategyMock, decreased);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: unregisteredSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: decreased, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: decreased, max: WAD, allocatable: WAD - decreased})
        });
    }

    /// @notice A full deallocation to 0 succeeds, after which re-allocating is blocked.
    function test_modifyAllocations_DeallocateToZeroThenReallocateBlocked() public {
        _allocate(defaultOperatorSet, strategyMock, WAD);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
        _pauseStrategy(strategyMock, FLAG_ALLOCATION);

        _allocate(defaultOperatorSet, strategyMock, 0);
        cheats.roll(block.number + DEALLOCATION_DELAY + 1);

        _expectAllocateRevert(defaultOperatorSet, strategyMock, 1, StrategyAllocationsPaused.selector);
        assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock), 0, "deallocation was not freed");
    }

    /// @notice Pausing one strategy leaves the others in the same operator set allocatable.
    function test_modifyAllocations_OtherStrategiesUnaffected() public {
        _pauseStrategy(stratB, FLAG_ALLOCATION);

        _allocate(twoStratSet, stratA, 5e17);
        _expectAllocateRevert(twoStratSet, stratB, 5e17, StrategyAllocationsPaused.selector);

        // The default set's strategy is also unaffected.
        _allocate(defaultOperatorSet, strategyMock, 5e17);

        assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, stratA), 5e17, "stratA not allocated");
        assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, stratB), 0, "stratB allocated");
        assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock), 5e17, "strategyMock not allocated");
    }

    /// @notice In a single call, decreasing a paused strategy while increasing an unpaused one works.
    function test_modifyAllocations_MixedBatch_DecreasePausedIncreaseOther() public {
        _allocate(twoStratSet, stratB, 5e17);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
        _pauseStrategy(stratB, FLAG_ALLOCATION);

        uint64[] memory mags = new uint64[](2);
        mags[0] = 4e17; // increase stratA from 0
        mags[1] = 1e17; // decrease stratB from 5e17
        IStrategy[] memory strategies = new IStrategy[](2);
        strategies[0] = stratA;
        strategies[1] = stratB;
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(
            defaultOperator, AllocateParams({operatorSet: twoStratSet, strategies: strategies, newMagnitudes: mags}).toArray()
        );

        assertEq(allocationManager.getAllocation(defaultOperator, twoStratSet, stratA).pendingDiff, 4e17, "stratA pending increase");
        assertEq(allocationManager.getAllocation(defaultOperator, twoStratSet, stratB).pendingDiff, -4e17, "stratB pending decrease");
    }

    function test_modifyAllocations_UnpauseRestoresAllocation() public {
        _pauseStrategy(strategyMock, FLAG_ALL);
        _expectAllocateRevert(defaultOperatorSet, strategyMock, 5e17, StrategyAllocationsPaused.selector);

        // Clearing only SLASHING keeps allocations blocked.
        _unpauseStrategy(strategyMock, FLAG_ALLOCATION);
        _expectAllocateRevert(defaultOperatorSet, strategyMock, 5e17, StrategyAllocationsPaused.selector);

        _unpauseStrategy(strategyMock, 0);
        _checkAllocationEvents(defaultOperator, defaultOperatorSet, strategyMock, 5e17, 5e17, _defaultAllocEffectBlock());
        _allocate(defaultOperatorSet, strategyMock, 5e17);
    }

    /// @notice An allocation increase queued before the pause still becomes active after the allocation delay.
    ///         The pause only blocks *new* increases.
    function test_modifyAllocations_PendingIncreaseCompletesAfterPause() public {
        _allocate(defaultOperatorSet, strategyMock, 5e17);
        _pauseStrategy(strategyMock, FLAG_ALLOCATION);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 5e17, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: 5e17, max: WAD, allocatable: 5e17})
        });
    }

    /// @notice clearDeallocationQueue is unaffected by the per-strategy pause.
    function test_clearDeallocationQueue_WorksWhilePaused() public {
        _allocate(defaultOperatorSet, strategyMock, WAD);
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
        _allocate(defaultOperatorSet, strategyMock, 25e16);
        _pauseStrategy(strategyMock, FLAG_ALL);

        cheats.roll(block.number + DEALLOCATION_DELAY + 1);
        _checkClearDeallocationQueueEvents(defaultOperator, strategyMock, 25e16);
        allocationManager.clearDeallocationQueue(defaultOperator, strategyMock.toArray(), _maxNumToClear());
        assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock), 25e16, "encumbered mismatch");
    }
}

/// @title AllocationManagerUnitTests_SlashOperator_StrategyPaused
/// @notice Unit tests for `slashOperator` when a strategy's SLASHING action is paused.
contract AllocationManagerUnitTests_SlashOperator_StrategyPaused is AllocationManagerUnitTests {
    using ArrayLib for *;
    using SlashingLib for *;

    uint8 internal constant FLAG_ALLOCATION = 1;
    uint8 internal constant FLAG_SLASHING = 2;
    uint8 internal constant FLAG_ALL = 3;

    IStrategy internal stratA = IStrategy(address(0xA11));
    IStrategy internal stratB = IStrategy(address(0xB22));
    OperatorSet internal twoStratSet;

    function setUp() public override {
        super.setUp();
        IStrategy[] memory strategies = new IStrategy[](2);
        strategies[0] = stratA;
        strategies[1] = stratB;
        twoStratSet = _createOperatorSet(OperatorSet(defaultAVS, 1), strategies);
        _registerForOperatorSet(defaultOperator, twoStratSet);
        _grantDelegatedStake(defaultOperator, twoStratSet, DEFAULT_OPERATOR_SHARES);
    }

    function _allocateAndActivate(OperatorSet memory operatorSet, uint64 magnitude) internal {
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(operatorSet, magnitude));
        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
    }

    function _slash(OperatorSet memory operatorSet, IStrategy[] memory strategies, uint[] memory wads)
        internal
        returns (uint slashId, uint[] memory shares)
    {
        cheats.prank(operatorSet.avs);
        return allocationManager.slashOperator(
            operatorSet.avs,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: operatorSet.id,
                strategies: strategies,
                wadsToSlash: wads,
                description: "test"
            })
        );
    }

    function _slashDefault(uint wad) internal returns (uint slashId, uint[] memory shares) {
        return _slash(defaultOperatorSet, defaultStrategies, wad.toArrayU256());
    }

    function _expectNoDelegationSlash() internal {
        cheats.expectCall(address(delegationManagerMock), abi.encodeWithSelector(IDelegationManager.slashOperatorShares.selector), 0);
    }

    /// -----------------------------------------------------------------------
    /// Reverts
    /// -----------------------------------------------------------------------

    /// @notice The global PAUSED_OPERATOR_SLASHING still reverts, regardless of the per-strategy flag.
    function testFuzz_Revert_GlobalSlashingPauseTakesPrecedence(uint8 flag) public {
        flag = uint8(bound(flag, 0, 3));
        _allocateAndActivate(defaultOperatorSet, WAD);
        _pauseStrategy(strategyMock, flag);
        allocationManager.pause(2**PAUSED_OPERATOR_SLASHING);

        cheats.prank(defaultAVS);
        cheats.expectRevert(IPausable.CurrentlyPaused.selector);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: uint(5e17).toArrayU256(),
                description: "test"
            })
        );
    }

    function test_Revert_InvalidWadToSlash_StillCheckedForPausedStrategy() public {
        _allocateAndActivate(defaultOperatorSet, WAD);
        _pauseStrategy(strategyMock, FLAG_SLASHING);

        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidWadToSlash.selector);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: uint(0).toArrayU256(),
                description: "test"
            })
        );

        cheats.prank(defaultAVS);
        cheats.expectRevert(InvalidWadToSlash.selector);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: defaultStrategies,
                wadsToSlash: uint(WAD + 1).toArrayU256(),
                description: "test"
            })
        );
    }

    function test_Revert_StrategiesMustBeInAscendingOrder_StillCheckedForPausedStrategy() public {
        _allocateAndActivate(twoStratSet, 5e17);
        _pauseStrategy(stratA, FLAG_SLASHING);
        _pauseStrategy(stratB, FLAG_SLASHING);

        IStrategy[] memory strategies = new IStrategy[](2);
        strategies[0] = stratB;
        strategies[1] = stratA;

        cheats.prank(defaultAVS);
        cheats.expectRevert(StrategiesMustBeInAscendingOrder.selector);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: twoStratSet.id,
                strategies: strategies,
                wadsToSlash: uint(5e17).toArrayU256(2),
                description: "test"
            })
        );
    }

    function test_Revert_StrategyNotInOperatorSet_StillCheckedForPausedStrategy() public {
        _allocateAndActivate(defaultOperatorSet, WAD);
        _pauseStrategy(stratA, FLAG_SLASHING);

        cheats.prank(defaultAVS);
        cheats.expectRevert(StrategyNotInOperatorSet.selector);
        allocationManager.slashOperator(
            defaultAVS,
            SlashingParams({
                operator: defaultOperator,
                operatorSetId: defaultOperatorSet.id,
                strategies: stratA.toArray(),
                wadsToSlash: uint(5e17).toArrayU256(),
                description: "test"
            })
        );
    }

    /// -----------------------------------------------------------------------
    /// Skip behavior
    /// -----------------------------------------------------------------------

    /// @notice A SLASHING-paused strategy is skipped: event emitted, no state mutated, 0 returned,
    ///         no DelegationManager slash, but the slashId still increments.
    function testFuzz_slashOperator_SlashingPaused_SkipsStrategy(Randomness r) public rand(r) {
        uint64 magnitude = r.Uint64(1, WAD + 1);
        uint wad = r.Uint256(1, WAD + 1);
        uint8 flag = r.Boolean() ? FLAG_SLASHING : FLAG_ALL;

        _allocateAndActivate(defaultOperatorSet, magnitude);
        _pauseStrategy(strategyMock, flag);

        uint operatorSharesBefore = delegationManagerMock.operatorShares(defaultOperator, strategyMock);
        uint slashCountBefore = allocationManager.getSlashCount(defaultOperatorSet);

        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit StrategySlashingSkipped(defaultOperator, defaultOperatorSet, strategyMock);
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit OperatorSlashed(defaultOperator, defaultOperatorSet, defaultStrategies, uint(0).toArrayU256(), "test");
        _expectNoDelegationSlash();

        cheats.recordLogs();
        (uint slashId, uint[] memory shares) = _slashDefault(wad);
        Vm.Log[] memory logs = cheats.getRecordedLogs();

        // Only StrategySlashingSkipped + OperatorSlashed
        assertEq(logs.length, 2, "unexpected number of logs");
        assertEq(logs[0].topics[0], StrategySlashingSkipped.selector, "first log should be StrategySlashingSkipped");
        assertEq(logs[1].topics[0], OperatorSlashed.selector, "second log should be OperatorSlashed");

        assertEq(slashId, slashCountBefore + 1, "slashId should still increment");
        assertEq(allocationManager.getSlashCount(defaultOperatorSet), slashCountBefore + 1, "slash count should increment");
        assertEq(shares.length, 1, "shares length");
        assertEq(shares[0], 0, "shares should be 0 for skipped strategy");
        assertEq(delegationManagerMock.operatorShares(defaultOperator, strategyMock), operatorSharesBefore, "operator shares slashed");

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: magnitude, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: magnitude, max: WAD, allocatable: WAD - magnitude})
        });
        _checkSlashableStake(defaultOperatorSet, defaultOperator, defaultStrategies, DEFAULT_OPERATOR_SHARES.mulWad(magnitude));
    }

    /// @notice ALLOCATION-only pause does not skip slashing.
    function test_slashOperator_AllocationPausedStillSlashes() public {
        _allocateAndActivate(defaultOperatorSet, WAD);
        _pauseStrategy(strategyMock, FLAG_ALLOCATION);

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            wadToSlash: uint(25e16),
            description: "test",
            currentMag: uint64(75e16),
            maxMag: uint64(75e16),
            encumberedMag: uint64(75e16)
        });
        (, uint[] memory shares) = _slashDefault(25e16);

        assertEq(shares[0], SlashingLib.calcSlashedAmount(DEFAULT_OPERATOR_SHARES, WAD, 75e16), "shares slashed mismatch");
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 75e16, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: 75e16, max: 75e16, allocatable: 0})
        });
    }

    struct MultiSlashCtx {
        uint64 magnitude;
        uint wad;
        bool pauseA;
        IStrategy paused;
        IStrategy active;
        uint pausedIdx;
        uint activeIdx;
        uint wadSlashed;
        uint64 newCurrentMag;
        uint64 newMaxMag;
        uint64 newEncumberedMag;
    }

    function _expectMultiSlashEvents(MultiSlashCtx memory c, IStrategy[] memory strategies) internal {
        uint[] memory expectedWadSlashed = new uint[](2);
        expectedWadSlashed[c.activeIdx] = c.wadSlashed;

        // Event ordering follows strategy order: the skipped event is emitted in stratA/stratB's slot.
        if (c.pauseA) {
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit StrategySlashingSkipped(defaultOperator, twoStratSet, stratA);
        }
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit EncumberedMagnitudeUpdated(defaultOperator, c.active, c.newEncumberedMag);
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit AllocationUpdated(defaultOperator, twoStratSet, c.active, c.newCurrentMag, uint32(block.number));
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit MaxMagnitudeUpdated(defaultOperator, c.active, c.newMaxMag);
        if (!c.pauseA) {
            cheats.expectEmit(true, true, true, true, address(allocationManager));
            emit StrategySlashingSkipped(defaultOperator, twoStratSet, stratB);
        }
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit OperatorSlashed(defaultOperator, twoStratSet, strategies, expectedWadSlashed, "test");

        // Exactly one DelegationManager slash, for the active strategy only.
        cheats.expectCall(
            address(delegationManagerMock),
            abi.encodeCall(IDelegationManager.slashOperatorShares, (defaultOperator, twoStratSet, 1, c.active, WAD, c.newMaxMag)),
            1
        );
        cheats.expectCall(
            address(delegationManagerMock),
            abi.encodeWithSelector(IDelegationManager.slashOperatorShares.selector, defaultOperator, twoStratSet, 1, c.paused),
            0
        );
    }

    /// @notice In a multi-strategy slash, only the paused strategy is skipped; the others are slashed.
    function testFuzz_slashOperator_MultiStrategy_OnlyPausedSkipped(Randomness r) public rand(r) {
        MultiSlashCtx memory c;
        c.magnitude = r.Uint64(1, WAD + 1);
        c.wad = r.Uint256(1, WAD + 1);
        c.pauseA = r.Boolean();
        c.paused = c.pauseA ? stratA : stratB;
        c.active = c.pauseA ? stratB : stratA;
        c.pausedIdx = c.pauseA ? 0 : 1;
        c.activeIdx = c.pauseA ? 1 : 0;
        (c.wadSlashed, c.newCurrentMag, c.newMaxMag, c.newEncumberedMag) =
            _getExpectedSlashVals({wadToSlash: c.wad, magBeforeSlash: c.magnitude});

        _allocateAndActivate(twoStratSet, c.magnitude);
        _pauseStrategy(c.paused, FLAG_SLASHING);

        IStrategy[] memory strategies = new IStrategy[](2);
        strategies[0] = stratA;
        strategies[1] = stratB;

        _expectMultiSlashEvents(c, strategies);
        (uint slashId, uint[] memory shares) = _slash(twoStratSet, strategies, c.wad.toArrayU256(2));

        assertEq(slashId, 1, "slashId");
        assertEq(shares[c.pausedIdx], 0, "paused strategy shares should be 0");
        assertEq(
            shares[c.activeIdx],
            SlashingLib.calcSlashedAmount({operatorShares: DEFAULT_OPERATOR_SHARES, prevMaxMagnitude: WAD, newMaxMagnitude: c.newMaxMag}),
            "active strategy shares mismatch"
        );
        assertEq(delegationManagerMock.operatorShares(defaultOperator, c.paused), DEFAULT_OPERATOR_SHARES, "paused shares changed");

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: twoStratSet,
            strategy: c.paused,
            expectedAllocation: Allocation({currentMagnitude: c.magnitude, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: c.magnitude, max: WAD, allocatable: WAD - c.magnitude})
        });
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: twoStratSet,
            strategy: c.active,
            expectedAllocation: Allocation({currentMagnitude: c.newCurrentMag, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({
                encumbered: c.newEncumberedMag,
                max: c.newMaxMag,
                allocatable: c.newMaxMag - c.newEncumberedMag
            })
        });
    }

    /// @notice All strategies paused: nothing slashed, but the call succeeds and the slash count increments.
    function test_slashOperator_AllStrategiesPaused() public {
        _allocateAndActivate(twoStratSet, 5e17);
        _pauseStrategy(stratA, FLAG_SLASHING);
        _pauseStrategy(stratB, FLAG_ALL);

        IStrategy[] memory strategies = new IStrategy[](2);
        strategies[0] = stratA;
        strategies[1] = stratB;

        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit StrategySlashingSkipped(defaultOperator, twoStratSet, stratA);
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit StrategySlashingSkipped(defaultOperator, twoStratSet, stratB);
        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit OperatorSlashed(defaultOperator, twoStratSet, strategies, new uint[](2), "test");
        _expectNoDelegationSlash();

        (uint slashId, uint[] memory shares) = _slash(twoStratSet, strategies, WAD.toArrayU256(2));
        assertEq(slashId, 1, "slashId");
        assertEq(shares[0], 0, "shares[0]");
        assertEq(shares[1], 0, "shares[1]");
        assertEq(allocationManager.getMaxMagnitude(defaultOperator, stratA), WAD, "stratA max changed");
        assertEq(allocationManager.getMaxMagnitude(defaultOperator, stratB), WAD, "stratB max changed");
    }

    /// @notice The zero-magnitude skip runs before the pause skip, so no StrategySlashingSkipped is emitted
    ///         when there is nothing to slash.
    function test_slashOperator_ZeroMagnitude_NoSkipEvent() public {
        _pauseStrategy(strategyMock, FLAG_SLASHING);

        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit OperatorSlashed(defaultOperator, defaultOperatorSet, defaultStrategies, uint(0).toArrayU256(), "test");
        cheats.recordLogs();
        _slashDefault(5e17);
        Vm.Log[] memory logs = cheats.getRecordedLogs();
        assertEq(logs.length, 1, "only OperatorSlashed expected");
    }

    /// @notice A pending (not yet active) allocation to a paused strategy has currentMagnitude 0 and is
    ///         therefore skipped without an event; it still becomes active later.
    function test_slashOperator_PendingAllocation_NoSkipEvent() public {
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, WAD));
        _pauseStrategy(strategyMock, FLAG_SLASHING);

        cheats.recordLogs();
        _slashDefault(WAD);
        Vm.Log[] memory logs = cheats.getRecordedLogs();
        assertEq(logs.length, 1, "only OperatorSlashed expected");

        cheats.roll(block.number + DEFAULT_OPERATOR_ALLOCATION_DELAY);
        assertEq(allocationManager.getAllocation(defaultOperator, defaultOperatorSet, strategyMock).currentMagnitude, WAD, "allocation");
    }

    /// @notice An active allocation with a further pending increase is skipped and both remain intact.
    function test_slashOperator_ActiveWithPendingIncrease_Skipped() public {
        _allocateAndActivate(defaultOperatorSet, 5e17);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, 8e17));
        uint32 effectBlock = _defaultAllocEffectBlock();
        _pauseStrategy(strategyMock, FLAG_SLASHING);

        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit StrategySlashingSkipped(defaultOperator, defaultOperatorSet, strategyMock);
        _slashDefault(WAD);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 5e17, pendingDiff: 3e17, effectBlock: effectBlock}),
            expectedMagnitudes: Magnitudes({encumbered: 8e17, max: WAD, allocatable: 2e17})
        });
    }

    /// @notice A pending deallocation of a paused strategy is not reduced by a slash.
    function testFuzz_slashOperator_PendingDeallocationUntouched(Randomness r) public rand(r) {
        uint64 decreased = r.Uint64(0, WAD);
        uint wad = r.Uint256(1, WAD + 1);

        _allocateAndActivate(defaultOperatorSet, WAD);
        cheats.prank(defaultOperator);
        allocationManager.modifyAllocations(defaultOperator, _newAllocateParams(defaultOperatorSet, decreased));
        uint32 deallocEffectBlock = uint32(block.number + DEALLOCATION_DELAY + 1);
        _pauseStrategy(strategyMock, FLAG_SLASHING);

        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit StrategySlashingSkipped(defaultOperator, defaultOperatorSet, strategyMock);
        _expectNoDelegationSlash();
        _slashDefault(wad);

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({
                currentMagnitude: WAD,
                pendingDiff: -int128(uint128(WAD - decreased)),
                effectBlock: deallocEffectBlock
            }),
            expectedMagnitudes: Magnitudes({encumbered: WAD, max: WAD, allocatable: 0})
        });

        cheats.roll(deallocEffectBlock);
        allocationManager.clearDeallocationQueue(defaultOperator, strategyMock.toArray(), _maxNumToClear());
        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: decreased, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: decreased, max: WAD, allocatable: WAD - decreased})
        });
    }

    /// @notice Every skipped slash still consumes a slashId.
    function test_slashOperator_SlashIdIncrementsOnEverySkippedSlash() public {
        _allocateAndActivate(defaultOperatorSet, WAD);
        _pauseStrategy(strategyMock, FLAG_SLASHING);

        for (uint i = 1; i <= 3; ++i) {
            (uint slashId,) = _slashDefault(5e17);
            assertEq(slashId, i, "slashId mismatch");
            assertEq(allocationManager.getSlashCount(defaultOperatorSet), i, "slash count mismatch");
        }
        // The other operator set's counter is unaffected.
        assertEq(allocationManager.getSlashCount(twoStratSet), 0, "other set slash count changed");

        // The next real slash uses the next id.
        _unpauseStrategy(strategyMock, 0);
        cheats.expectCall(
            address(delegationManagerMock),
            abi.encodeCall(IDelegationManager.slashOperatorShares, (defaultOperator, defaultOperatorSet, 4, strategyMock, WAD, 5e17))
        );
        (uint nextSlashId,) = _slashDefault(5e17);
        assertEq(nextSlashId, 4, "next slashId mismatch");
    }

    /// @notice Unpausing restores slashing.
    function test_slashOperator_UnpauseRestoresSlashing() public {
        _allocateAndActivate(defaultOperatorSet, WAD);
        _pauseStrategy(strategyMock, FLAG_ALL);
        _slashDefault(5e17);
        assertEq(allocationManager.getMaxMagnitude(defaultOperator, strategyMock), WAD, "slashed while paused");

        // Clearing SLASHING (keeping ALLOCATION) restores slashing.
        _unpauseStrategy(strategyMock, FLAG_ALLOCATION);

        _checkSlashEvents({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            wadToSlash: uint(5e17),
            description: "test",
            currentMag: uint64(5e17),
            maxMag: uint64(5e17),
            encumberedMag: uint64(5e17)
        });
        (, uint[] memory shares) = _slashDefault(5e17);
        assertEq(shares[0], DEFAULT_OPERATOR_SHARES / 2, "shares slashed mismatch");

        _checkAllocationStorage({
            operator: defaultOperator,
            operatorSet: defaultOperatorSet,
            strategy: strategyMock,
            expectedAllocation: Allocation({currentMagnitude: 5e17, pendingDiff: 0, effectBlock: 0}),
            expectedMagnitudes: Magnitudes({encumbered: 5e17, max: 5e17, allocatable: 0})
        });
    }

    /// @notice A paused strategy shared across operator sets is skipped for every set, while another
    ///         strategy in one of those sets is still slashed.
    function test_slashOperator_PausedStrategyAcrossOperatorSets() public {
        _allocateAndActivate(defaultOperatorSet, 5e17);
        OperatorSet memory otherSet = _createOperatorSet(OperatorSet(defaultAVS, 2), defaultStrategies);
        _registerForOperatorSet(defaultOperator, otherSet);
        _allocateAndActivate(otherSet, 5e17);
        _pauseStrategy(strategyMock, FLAG_SLASHING);

        _slash(defaultOperatorSet, defaultStrategies, WAD.toArrayU256());
        _slash(otherSet, defaultStrategies, WAD.toArrayU256());

        assertEq(allocationManager.getMaxMagnitude(defaultOperator, strategyMock), WAD, "max magnitude changed");
        assertEq(allocationManager.getEncumberedMagnitude(defaultOperator, strategyMock), WAD, "encumbered changed");
        assertEq(allocationManager.getSlashCount(defaultOperatorSet), 1, "default set slash count");
        assertEq(allocationManager.getSlashCount(otherSet), 1, "other set slash count");
    }

    /// @notice Skipping works for redistributing operator sets too: no shares are slashed.
    function test_slashOperator_RedistributingSet_Skipped() public {
        OperatorSet memory redistSet = _createRedistributingOperatorSet(OperatorSet(defaultAVS, 5), defaultStrategies, address(0xBEEF));
        _registerForOperatorSet(defaultOperator, redistSet);
        _allocateAndActivate(redistSet, WAD);
        _pauseStrategy(strategyMock, FLAG_SLASHING);

        cheats.expectEmit(true, true, true, true, address(allocationManager));
        emit StrategySlashingSkipped(defaultOperator, redistSet, strategyMock);
        _expectNoDelegationSlash();
        (uint slashId, uint[] memory shares) = _slash(redistSet, defaultStrategies, WAD.toArrayU256());

        assertEq(slashId, 1, "slashId");
        assertEq(shares[0], 0, "shares");
        assertEq(allocationManager.getAllocation(defaultOperator, redistSet, strategyMock).currentMagnitude, WAD, "magnitude changed");
    }
}
