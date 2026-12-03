// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.12;

import {QueueUpgrade} from "./2-queueUpgrade.s.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {AllocationManager} from "src/contracts/core/AllocationManager.sol";
import {DelegationManager} from "src/contracts/core/DelegationManager.sol";
import {EmissionsController} from "src/contracts/core/EmissionsController.sol";
import {IAllocationManagerEvents, IAllocationManagerTypes} from "src/contracts/interfaces/IAllocationManager.sol";
import {IStrategy} from "src/contracts/interfaces/IStrategy.sol";
import {EigenPod} from "src/contracts/pods/EigenPod.sol";
import {EigenPodManager} from "src/contracts/pods/EigenPodManager.sol";
import {BackingEigen} from "src/contracts/token/BackingEigen.sol";
import "../Env.sol";
import "../TestUtils.sol";

/// Purpose: Execute the v1.14.1 upgrade queued in step 2 after the timelock delay, and validate it.
/// After execution the beacon chain ETH strategy is paused for allocations and slashing in the AllocationManager.
contract ExecuteUpgrade is QueueUpgrade {
    using Env for *;

    /// @dev Number of sequential AllocationManager proxy storage slots compared before and after the upgrade.
    /// Slots 0-250 cover the whole layout (Initializable, Deprecated_OwnableUpgradeable, Pausable,
    /// AllocationManagerStorage, ReentrancyGuardUpgradeable) including gaps. Slot 168 is the new
    /// `_strategyPaused` mapping, carved out of the former gap. Pausing the beacon chain ETH strategy writes
    /// `keccak256(abi.encode(strategy, 168))`, not slot 168 itself, so slots 0-250 must all be unchanged.
    uint256 internal constant AM_STORAGE_SLOTS_TO_CHECK = 251;

    /// @dev `EigenPodPausingConstants.PAUSED_DISABLE_POD`.
    uint8 internal constant PAUSED_DISABLE_POD = 11;

    struct PreUpgradeState {
        uint256 allocationManagerPaused;
        bytes32[] allocationManagerSlots;
        uint256 delegationManagerPaused;
        uint32 minWithdrawalDelayBlocks;
        address eigenPodManagerOwner;
        uint256 eigenPodManagerPaused;
        address proofTimestampSetter;
        uint64 pectraForkTimestamp;
        address emissionsControllerOwner;
        address incentiveCouncil;
        uint256 emissionsControllerPaused;
        uint16 totalWeight;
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

    function testScript() public virtual override onlyIfUpgradeRequired("1.14.1") {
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

        vm.expectEmit(true, true, true, true, address(Env.proxy.allocationManager()));
        emit IAllocationManagerEvents.StrategyPauseStatusSet(
            Env.executorMultisig(),
            BEACON_CHAIN_ETH_STRATEGY,
            PAUSE_ALL_STRATEGY_ACTIONS
        );
        execute();

        assertTrue(timelock.isOperationDone(txHash), "Transaction should be complete.");
        _validateAllocationManagerUpgrade(state);
        _validateDelegationManagerUpgrade(state);
        _validateEigenPodManagerUpgrade(state);
        _validateEigenPodUpgrade();
        _validateEmissionsControllerUpgrade(state);
        _validateBackingEigenPermissions();

        TestUtils.validateProxyAdmins();
        if (_strategyManagerHasSlashResolutionDelayApi()) {
            TestUtils.validateProxyConstructors();
        }
        TestUtils.validateImplAddressesMatchProxy();

        // Run last since it calls pauseAll().
        TestUtils.validateProtocolRegistry();
    }

    function _capturePreUpgradeState() internal view returns (PreUpgradeState memory state) {
        address allocationManager = address(Env.proxy.allocationManager());
        state.allocationManagerPaused = Env.proxy.allocationManager().paused();
        state.allocationManagerSlots = new bytes32[](AM_STORAGE_SLOTS_TO_CHECK);
        for (uint256 i = 0; i < AM_STORAGE_SLOTS_TO_CHECK; ++i) {
            state.allocationManagerSlots[i] = vm.load(allocationManager, bytes32(i));
        }

        DelegationManager delegationManager = Env.proxy.delegationManager();
        state.delegationManagerPaused = delegationManager.paused();
        state.minWithdrawalDelayBlocks = delegationManager.minWithdrawalDelayBlocks();

        EigenPodManager eigenPodManager = Env.proxy.eigenPodManager();
        state.eigenPodManagerOwner = eigenPodManager.owner();
        state.eigenPodManagerPaused = eigenPodManager.paused();
        state.proofTimestampSetter = eigenPodManager.proofTimestampSetter();
        state.pectraForkTimestamp = eigenPodManager.pectraForkTimestamp();

        EmissionsController emissionsController = Env.proxy.emissionsController();
        state.emissionsControllerOwner = emissionsController.owner();
        state.incentiveCouncil = emissionsController.incentiveCouncil();
        state.emissionsControllerPaused = emissionsController.paused();
        state.totalWeight = emissionsController.totalWeight();
    }

    function _validateAllocationManagerUpgrade(
        PreUpgradeState memory state
    ) internal view {
        AllocationManager allocationManager = Env.proxy.allocationManager();
        address actualImpl = ProxyAdmin(Env.proxyAdmin())
            .getProxyImplementation(ITransparentUpgradeableProxy(payable(address(allocationManager))));

        assertEq(actualImpl, address(Env.impl.allocationManager()), "AllocationManager implementation incorrect");
        assertEq(allocationManager.paused(), state.allocationManagerPaused, "AllocationManager paused status changed");
        TestUtils.validateAllocationManagerImmutables(allocationManager);

        // Neither the upgrade nor the strategy pause may write any of the sequential slots.
        for (uint256 i = 0; i < AM_STORAGE_SLOTS_TO_CHECK; ++i) {
            assertEq(
                vm.load(address(allocationManager), bytes32(i)),
                state.allocationManagerSlots[i],
                "AllocationManager storage slot changed"
            );
        }

        // The batch pauses allocations and slashing for the beacon chain ETH strategy only.
        assertEq(
            address(Env.proxy.delegationManager().beaconChainETHStrategy()),
            address(BEACON_CHAIN_ETH_STRATEGY),
            "beaconChainETHStrategy address mismatch"
        );
        assertTrue(
            allocationManager.paused(BEACON_CHAIN_ETH_STRATEGY, IAllocationManagerTypes.PauseAction.ALLOCATION),
            "beacon chain ETH strategy allocations should be paused"
        );
        assertTrue(
            allocationManager.paused(BEACON_CHAIN_ETH_STRATEGY, IAllocationManagerTypes.PauseAction.SLASHING),
            "beacon chain ETH strategy slashing should be paused"
        );
        _assertStrategyNotPaused(allocationManager, IStrategy(address(Env.proxy.eigenStrategy())));
    }

    function _assertStrategyNotPaused(
        AllocationManager allocationManager,
        IStrategy strategy
    ) internal view {
        assertFalse(
            allocationManager.paused(strategy, IAllocationManagerTypes.PauseAction.ALLOCATION),
            "strategy allocations should not be paused"
        );
        assertFalse(
            allocationManager.paused(strategy, IAllocationManagerTypes.PauseAction.SLASHING),
            "strategy slashing should not be paused"
        );
    }

    function _validateDelegationManagerUpgrade(
        PreUpgradeState memory state
    ) internal view {
        DelegationManager delegationManager = Env.proxy.delegationManager();
        address actualImpl = ProxyAdmin(Env.proxyAdmin())
            .getProxyImplementation(ITransparentUpgradeableProxy(payable(address(delegationManager))));

        assertEq(actualImpl, address(Env.impl.delegationManager()), "DelegationManager implementation incorrect");
        assertEq(delegationManager.version(), Env.deployVersion(), "DelegationManager version incorrect");
        assertEq(delegationManager.paused(), state.delegationManagerPaused, "DelegationManager paused status changed");
        assertEq(
            delegationManager.minWithdrawalDelayBlocks(),
            state.minWithdrawalDelayBlocks,
            "DelegationManager withdrawal delay changed"
        );
        TestUtils.validateDelegationManagerImmutables(delegationManager);
    }

    function _validateEigenPodManagerUpgrade(
        PreUpgradeState memory state
    ) internal view {
        EigenPodManager eigenPodManager = Env.proxy.eigenPodManager();
        address actualImpl = ProxyAdmin(Env.proxyAdmin())
            .getProxyImplementation(ITransparentUpgradeableProxy(payable(address(eigenPodManager))));

        assertEq(actualImpl, address(Env.impl.eigenPodManager()), "EigenPodManager implementation incorrect");
        assertEq(eigenPodManager.owner(), state.eigenPodManagerOwner, "EigenPodManager owner changed");
        assertEq(eigenPodManager.paused(), state.eigenPodManagerPaused, "EigenPodManager paused status changed");
        // `disablePod` is live as soon as the batch executes, in the same transaction as the beacon strategy pause.
        assertFalse(eigenPodManager.paused(PAUSED_DISABLE_POD), "disablePod should not be paused");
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
        TestUtils.validateEigenPodManagerImmutables(eigenPodManager);
    }

    function _validateEigenPodUpgrade() internal view {
        assertEq(
            Env.beacon.eigenPod().implementation(),
            address(Env.impl.eigenPod()),
            "EigenPod beacon implementation incorrect"
        );
        TestUtils.validateEigenPodImmutables(EigenPod(payable(address(Env.impl.eigenPod()))));
    }

    function _validateEmissionsControllerUpgrade(
        PreUpgradeState memory state
    ) internal view {
        EmissionsController ec = Env.proxy.emissionsController();
        ProxyAdmin proxyAdmin = ProxyAdmin(Env.proxyAdmin());
        ITransparentUpgradeableProxy proxy = ITransparentUpgradeableProxy(payable(address(ec)));
        address actualImpl = proxyAdmin.getProxyImplementation(proxy);

        assertEq(actualImpl, address(Env.impl.emissionsController()), "EC implementation incorrect");
        assertEq(ec.owner(), state.emissionsControllerOwner, "EC owner changed");
        assertEq(ec.incentiveCouncil(), state.incentiveCouncil, "EC incentive council changed");
        assertEq(ec.paused(), state.emissionsControllerPaused, "EC paused status changed");
        assertEq(ec.totalWeight(), state.totalWeight, "EC total weight changed");
        TestUtils.validateEmissionsControllerImmutables(ec);
    }

    function _validateBackingEigenPermissions() internal view {
        EmissionsController ec = Env.proxy.emissionsController();
        BackingEigen backingEigen = BackingEigen(address(Env.proxy.beigen()));

        assertTrue(backingEigen.isMinter(address(ec)), "EC should be a bEIGEN minter");
        assertTrue(backingEigen.allowedFrom(address(ec)), "EC should be allowed to burn bEIGEN");
    }

    function _strategyManagerHasSlashResolutionDelayApi() internal view returns (bool) {
        (bool ok,) =
            address(Env.proxy.strategyManager()).staticcall(abi.encodeWithSignature("SLASH_RESOLUTION_DELAY_BLOCKS()"));
        return ok;
    }
}
