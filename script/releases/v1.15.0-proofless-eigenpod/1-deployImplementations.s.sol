// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.12;

import "../Env.sol";
import "../TestUtils.sol";
import {CoreContractsDeployer} from "../CoreContractsDeployer.sol";

/// Purpose: Deploy implementations for the v1.15.0 release.
/// Contracts deployed:
/// - EigenPod (proofless checkpoints and balance-based withdrawals)
contract DeployImplementations is CoreContractsDeployer {
    using Env for *;

    function _runAsEOA() internal virtual override {
        vm.startBroadcast();

        deployEigenPod();

        vm.stopBroadcast();
    }

    function testScript() public virtual onlyIfUpgradeRequired("1.15.0") {
        runAsEOA();

        TestUtils.validateEigenPodImmutables(Env.impl.eigenPod());
    }
}
