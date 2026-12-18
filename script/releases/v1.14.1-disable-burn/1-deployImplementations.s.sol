// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.12;

import "../Env.sol";
import "../TestUtils.sol";
import {CoreContractsDeployer} from "../CoreContractsDeployer.sol";

/// Purpose: Deploy implementations for the v1.14.1 release.
/// Contracts deployed:
/// - AllocationManagerView (adds `paused(IStrategy, PauseAction)`; dependency of AllocationManager)
/// - AllocationManager (adds per-strategy `pause`/`unpause`)
/// - DelegationManager (disabled-pod queued withdrawal cleanup)
/// - EigenPodManager and EigenPod (permanent pod disable)
/// - EmissionsController (burn distributions)
contract DeployImplementations is CoreContractsDeployer {
    using Env for *;

    function _runAsEOA() internal virtual override {
        vm.startBroadcast();

        // The view must be deployed first: the AllocationManager constructor reads `Env.impl.allocationManagerView()`.
        deployAllocationManagerView();
        deployAllocationManager();
        deployDelegationManager();
        deployEigenPodManager();
        deployEigenPod();
        deployEmissionsController();

        vm.stopBroadcast();
    }

    function testScript() public virtual onlyIfUpgradeRequired("1.14.1") {
        // what to test : check that immutables are the expected values .
        runAsEOA();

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
    }
}
