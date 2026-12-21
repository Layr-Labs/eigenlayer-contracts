// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.27;

import "src/test/integration/IntegrationChecks.t.sol";

contract Integration_Pectra_Features_Base is IntegrationCheckUtils {
    using ArrayLib for *;

    function _init() internal virtual override {
        _configAssetTypes(HOLDS_ETH);
    }

    function testFuzz_consolidate(uint24 _r) public rand(_r) {
        User staker = _newEmptyStaker();

        // Deal ETH and start 0x01 validators
        (uint40[] memory validators, uint64 totalBalanceGwei) = staker.startETH1Validators(uint8(_randUint({min: 2, max: 65})));

        staker.verifyWithdrawalCredentials(validators);
        check_Deposit_State(staker, beaconChainETHStrategy.toArray(), (totalBalanceGwei * GWEI_TO_WEI).toArrayU256());

        // Consolidate into as few validators as possible. Consolidation moves balance between the pod's own
        // validators on the beacon chain, so nothing arrives in the pod.
        staker.maxConsolidation(validators);

        // Checkpoints are proofless: the consolidation is not reflected in shares or validator state.
        staker.startCheckpoint();
        check_StartCheckpoint_State(staker);

        beaconChain.advanceEpoch_NoWithdraw();

        // Rewards earned on the beacon chain are not credited either.
        staker.startCheckpoint();
        check_StartCheckpoint_State(staker);
    }

    function testFuzz_partialWithdrawals(uint24 _r) public rand(_r) {
        User staker = _newEmptyStaker();

        // Deal ETH and start 0x02 validators
        (uint40[] memory validators, uint64 totalBalanceGwei) = staker.startCompoundingValidators(uint8(_randUint({min: 2, max: 10})));

        staker.verifyWithdrawalCredentials(validators);
        check_Deposit_State(staker, beaconChainETHStrategy.toArray(), (totalBalanceGwei * GWEI_TO_WEI).toArrayU256());

        // Create partial withdrawal requests for each validator, down to 32 ETH
        uint64 amountWithdrawnGwei = staker.withdrawExcess(validators);

        // The withdrawn ETH is in the pod. A proofless checkpoint records it as checkpointed ETH without
        // crediting shares for it.
        staker.startCheckpoint();
        check_StartCheckpoint_State(staker);
        assertEq(
            staker.pod().withdrawableRestakedExecutionLayerGwei(),
            amountWithdrawnGwei,
            "withdrawn ETH should be recorded as checkpointed"
        );
    }
}
