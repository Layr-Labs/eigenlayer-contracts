// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.27;

import "src/test/integration/IntegrationChecks.t.sol";
import "src/test/integration/users/User.t.sol";

contract Integration_VerifyWC is IntegrationCheckUtils {
    function _init() internal override {
        _configAssetTypes(HOLDS_ETH);
        _configUserTypes(DEFAULT);
    }

    ///
    ///                    VERIFY WITHDRAWAL CREDENTIALS
    ///

    /// 1. Verify validators' withdrawal credentials
    /// 2. Verify validators' withdrawal credentials again
    /// => This should fail
    function test_VerifyWC_VerifyWC_Fails(uint24 _rand) public rand(_rand) {
        (User staker,,) = _newRandomStaker();

        (uint40[] memory validators, uint64 beaconBalanceGwei,) = staker.startValidators();
        beaconChain.advanceEpoch_NoRewards();

        staker.verifyWithdrawalCredentials(validators);
        check_VerifyWC_State(staker, validators, beaconBalanceGwei);

        cheats.expectRevert(IEigenPodErrors.CredentialsAlreadyVerified.selector);
        staker.verifyWithdrawalCredentials(validators);
    }

    ///
    ///                    VERIFY -> START -> COMPLETE CHECKPOINT
    ///                          (EXIT TO POD VARIANTS)
    ///

    /// -- Fully exit validators before verifying withdrawal credentials
    /// 1. Verify validators' withdrawal credentials
    /// => This should fail
    function test_ExitValidators_VerifyWC_Fails(uint24 _rand) public rand(_rand) {
        (User staker,,) = _newRandomStaker();

        (uint40[] memory validators,,) = staker.startValidators();

        // We use the beacon chain mock directly instead of the user contract since the
        // user contract uses the precompile to exit validators. The pod expects validators
        // to be proven to use the precompile.
        for (uint i = 0; i < validators.length; i++) {
            beaconChain.exitValidator(validators[i]);
        }
        beaconChain.advanceEpoch_NoRewards();

        cheats.expectRevert(IEigenPodErrors.ValidatorIsExitingBeaconChain.selector);
        staker.verifyWithdrawalCredentials(validators);
    }

    ///
    ///                    VERIFY -> START -> COMPLETE CHECKPOINT
    ///                          (SLASH TO POD VARIANTS)
    ///

    /// -- get slashed on beacon chain
    /// 1. Try to verify validators' withdrawal credentials
    /// => this should fail
    function test_SlashToPod_VerifyWC_Fails(uint24 _rand) public rand(_rand) {
        (User staker,,) = _newRandomStaker();

        (uint40[] memory validators,,) = staker.startValidators();
        beaconChain.slashValidators(validators, BeaconChainMock.SlashType.Minor);
        // Advance epoch, withdrawing slashed validators to pod
        beaconChain.advanceEpoch_NoRewards();

        cheats.expectRevert(IEigenPodErrors.ValidatorIsExitingBeaconChain.selector);
        staker.verifyWithdrawalCredentials(validators);
    }

    ///
    ///                    VERIFY -> PROVE STALE BALANCE -> COMPLETE CHECKPOINT
    ///

    ///
    ///                    VERIFY -> START -> COMPLETE CHECKPOINT
    ///                          (EARN ON CL VARIANTS)
    ///

    ///
    ///                    VERIFY -> START -> COMPLETE CHECKPOINT
    ///                          (EARN TO POD VARIANTS)
    ///

    ///
    ///                    VERIFY -> START -> COMPLETE CHECKPOINT
    ///                          (NATIVE ETH VARIANTS)
    ///

}
