// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.27;

import "@openzeppelin-upgrades/contracts/proxy/utils/Initializable.sol";
import "@openzeppelin-upgrades/contracts/security/ReentrancyGuardUpgradeable.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import "../libraries/BeaconChainProofs.sol";

import "../interfaces/IETHPOSDeposit.sol";
import "../interfaces/IEigenPodManager.sol";
import "../interfaces/IPausable.sol";

import "./EigenPodPausingConstants.sol";
import "./EigenPodStorage.sol";

/// @title The implementation contract used for restaking beacon chain ETH on EigenLayer
/// @author Layr Labs, Inc.
/// @notice Terms of Service: https://docs.eigenlayer.xyz/overview/terms-of-service
/// @notice This EigenPod Beacon Proxy implementation adheres to the current Deneb consensus specs
/// @dev Note that all beacon chain balances are stored as gwei within the beacon chain datastructures. We choose
///   to account balances in terms of gwei in the EigenPod contract and convert to wei when making calls to other contracts
contract EigenPod is Initializable, ReentrancyGuardUpgradeable, EigenPodPausingConstants, EigenPodStorage {
    using SafeERC20 for IERC20;
    using BeaconChainProofs for *;

    ///
    ///                            CONSTANTS / IMMUTABLES
    ///

    /// @notice The beacon chain stores balances in Gwei, rather than wei. This value is used to convert between the two
    uint256 internal constant GWEI_TO_WEI = 1e9;

    /// @notice The address of the EIP-4788 beacon block root oracle
    /// (See https://eips.ethereum.org/EIPS/eip-4788)
    address internal constant BEACON_ROOTS_ADDRESS = 0x000F3df6D732807Ef1319fB7B8bB8522d0Beac02;

    /// @notice The address of the EIP-7002 withdrawal request predeploy
    /// (See https://eips.ethereum.org/EIPS/eip-7002)
    address internal constant WITHDRAWAL_REQUEST_ADDRESS = 0x00000961Ef480Eb55e80D19ad83579A64c007002;

    /// @notice The address of the EIP-7251 consolidation request predeploy
    /// (See https://eips.ethereum.org/EIPS/eip-7251)
    address internal constant CONSOLIDATION_REQUEST_ADDRESS = 0x0000BBdDc7CE488642fb579F8B00f3a590007251;

    /// @notice The length of the EIP-4788 beacon block root ring buffer
    uint256 internal constant BEACON_ROOTS_HISTORY_BUFFER_LENGTH = 8191;

    /// @notice The beacon chain deposit contract
    IETHPOSDeposit public immutable ethPOS;

    /// @notice The single EigenPodManager for EigenLayer
    IEigenPodManager public immutable eigenPodManager;

    ///
    ///                                  MODIFIERS
    ///

    /// @notice Callable only by the EigenPodManager
    modifier onlyEigenPodManager() {
        require(msg.sender == address(eigenPodManager), OnlyEigenPodManager());
        _;
    }

    /// @notice Callable only by the pod's owner
    modifier onlyEigenPodOwner() {
        require(msg.sender == podOwner, OnlyEigenPodOwner());
        _;
    }

    /// @notice Callable only by the pod's owner or proof submitter
    modifier onlyOwnerOrProofSubmitter() {
        require(msg.sender == podOwner || msg.sender == proofSubmitter, OnlyEigenPodOwnerOrProofSubmitter());
        _;
    }

    /// @notice Based on 'Pausable' code, but uses the storage of the EigenPodManager instead of this contract. This construction
    /// is necessary for enabling pausing all EigenPods at the same time (due to EigenPods being Beacon Proxies).
    /// Modifier throws if the `indexed`th bit of `_paused` in the EigenPodManager is 1, i.e. if the `index`th pause switch is flipped.
    modifier onlyWhenNotPaused(
        uint8 index
    ) {
        require(!IPausable(address(eigenPodManager)).paused(index), CurrentlyPaused());
        _;
    }

    ///
    ///                               CONSTRUCTOR / INIT
    ///
    constructor(
        IETHPOSDeposit _ethPOS,
        IEigenPodManager _eigenPodManager
    ) {
        ethPOS = _ethPOS;
        eigenPodManager = _eigenPodManager;
        _disableInitializers();
    }

    /// @inheritdoc IEigenPod
    function initialize(
        address _podOwner
    ) external initializer {
        require(_podOwner != address(0), InputAddressZero());
        podOwner = _podOwner;
    }

    ///
    ///                                 EXTERNAL METHODS
    ///

    /// @notice payable fallback function used to receive ETH sent directly to the pod
    receive() external payable {
        emit NonBeaconChainETHReceived(msg.value);
    }

    /// @inheritdoc IEigenPod
    function startCheckpoint(
        bool revertIfNoBalance
    ) external onlyOwnerOrProofSubmitter onlyWhenNotPaused(PAUSED_START_CHECKPOINT) {
        _startCheckpoint(revertIfNoBalance);
    }

    /// @inheritdoc IEigenPod
    function verifyCheckpointProofs(
        BeaconChainProofs.BalanceContainerProof calldata balanceContainerProof,
        BeaconChainProofs.BalanceProof[] calldata proofs
    ) external onlyWhenNotPaused(PAUSED_EIGENPODS_VERIFY_CHECKPOINT_PROOFS) {
        // Checkpoints no longer apply beacon chain proofs. A checkpoint left open from before they became proofless
        // cannot be finished: its proofs can no longer be verified, and the pod balance it recorded may since have
        // been withdrawn, so applying it could credit shares for ETH that has left the pod. It is abandoned instead.
        balanceContainerProof;
        proofs;
        require(!restakingDisabled, RestakingDisabled());
        require(currentCheckpointTimestamp != 0, NoActiveCheckpoint());
        _abandonCheckpoint();
    }

    /// @inheritdoc IEigenPod
    function verifyWithdrawalCredentials(
        uint64 beaconTimestamp,
        BeaconChainProofs.StateRootProof calldata stateRootProof,
        uint40[] calldata validatorIndices,
        bytes[] calldata validatorFieldsProofs,
        bytes32[][] calldata validatorFields
    ) external onlyOwnerOrProofSubmitter onlyWhenNotPaused(PAUSED_EIGENPODS_VERIFY_CREDENTIALS) {
        require(!restakingDisabled, RestakingDisabled());
        require(
            (validatorIndices.length == validatorFieldsProofs.length)
                && (validatorFieldsProofs.length == validatorFields.length),
            InputArrayLengthMismatch()
        );

        // Calling this method using a `beaconTimestamp` <= `currentCheckpointTimestamp` would allow
        // a newly-verified validator to be submitted to `verifyCheckpointProofs`, making progress
        // on an existing checkpoint.
        require(beaconTimestamp > currentCheckpointTimestamp, BeaconTimestampTooFarInPast());

        // For sanity, we want to ensure that a newly-verified validator cannot be proven against state
        // that has already been checkpointed. This check makes the state transitions easier to reason about.
        require(beaconTimestamp > lastCheckpointTimestamp, BeaconTimestampBeforeLatestCheckpoint());

        // Verify passed-in `beaconStateRoot` against the beacon block root
        // forgefmt: disable-next-item
        BeaconChainProofs.verifyStateRoot({
            beaconBlockRoot: getParentBlockRoot(beaconTimestamp),
            proof: stateRootProof
        });

        uint256 totalAmountToBeRestakedWei;
        for (uint256 i = 0; i < validatorIndices.length; i++) {
            // forgefmt: disable-next-item
            totalAmountToBeRestakedWei += _verifyWithdrawalCredentials(
                beaconTimestamp,
                stateRootProof.beaconStateRoot,
                validatorIndices[i],
                validatorFieldsProofs[i],
                validatorFields[i]
            );
        }

        // Update the EigenPodManager on this pod's new balance
        eigenPodManager.recordBeaconChainETHBalanceUpdate({
            podOwner: podOwner,
            prevRestakedBalanceWei: 0, // only used for checkpoint balance updates
            balanceDeltaWei: int256(totalAmountToBeRestakedWei)
        });
    }

    /// @inheritdoc IEigenPod
    function verifyStaleBalance(
        uint64 beaconTimestamp,
        BeaconChainProofs.StateRootProof calldata stateRootProof,
        BeaconChainProofs.ValidatorProof calldata proof
    ) external onlyWhenNotPaused(PAUSED_START_CHECKPOINT) onlyWhenNotPaused(PAUSED_VERIFY_STALE_BALANCE) {
        bytes32 validatorPubkey = proof.validatorFields.getPubkeyHash();
        ValidatorInfo memory validatorInfo = _validatorPubkeyHashToInfo[validatorPubkey];

        // Validator must be eligible for a staleness proof. Generally, this condition
        // ensures that the staleness proof is newer than the last time we got an update
        // on this validator.
        //
        // Note: It is possible for `validatorInfo.lastCheckpointedAt` to be 0 if
        // a validator's withdrawal credentials are verified when no checkpoint has
        // ever been completed in this pod. Technically, this would mean that `beaconTimestamp`
        // can be any valid EIP-4788 timestamp - because any nonzero value satisfies the
        // require below.
        //
        // However, in practice, if the only update we've seen from a validator is their
        // `verifyWithdrawalCredentials` proof, any valid `verifyStaleBalance` proof is
        // necessarily newer. This is because when a validator is initially slashed, their
        // exit epoch is set. And because `verifyWithdrawalCredentials` rejects validators
        // that have initiated exits, we know that if we're seeing a proof where the validator
        // is slashed that it MUST be newer than the `verifyWithdrawalCredentials` proof
        // (regardless of the relationship between `beaconTimestamp` and `lastCheckpointedAt`).
        require(beaconTimestamp > validatorInfo.lastCheckpointedAt, BeaconTimestampTooFarInPast());

        // Validator must be checkpoint-able
        require(validatorInfo.status == VALIDATOR_STATUS.ACTIVE, ValidatorNotActiveInPod());

        // Validator must be slashed on the beacon chain
        require(proof.validatorFields.isValidatorSlashed(), ValidatorNotSlashedOnBeaconChain());

        // Verify passed-in `beaconStateRoot` against the beacon block root
        // forgefmt: disable-next-item
        BeaconChainProofs.verifyStateRoot({
            beaconBlockRoot: getParentBlockRoot(beaconTimestamp),
            proof: stateRootProof
        });

        // Verify Validator container proof against `beaconStateRoot`
        BeaconChainProofs.verifyValidatorFields({
            proofVersion: _getProofVersion(beaconTimestamp),
            beaconStateRoot: stateRootProof.beaconStateRoot,
            validatorFields: proof.validatorFields,
            validatorFieldsProof: proof.proof,
            validatorIndex: uint40(validatorInfo.validatorIndex)
        });

        // Validator verified to be stale - start a checkpoint
        _startCheckpoint(false);
    }

    /// @inheritdoc IEigenPod
    function requestConsolidation(
        ConsolidationRequest[] calldata requests
    ) external payable onlyWhenNotPaused(PAUSED_CONSOLIDATIONS) onlyOwnerOrProofSubmitter {
        bool disabled = restakingDisabled;

        uint256 fee = getConsolidationRequestFee();
        uint256 totalFee = fee * requests.length;
        require(msg.value >= totalFee, InsufficientFunds());
        uint256 remainder = msg.value - totalFee;

        for (uint256 i = 0; i < requests.length; i++) {
            ConsolidationRequest calldata request = requests[i];
            bytes32 sourcePubkeyHash = _calcPubkeyHash(request.srcPubkey);
            bytes32 targetPubkeyHash = _calcPubkeyHash(request.targetPubkey);

            // Ensure target has verified withdrawal credentials pointed at this pod. On a disabled pod,
            // the pod owner may also consolidate to any other target; the proof submitter may not.
            if (validatorStatus(targetPubkeyHash) != VALIDATOR_STATUS.ACTIVE) {
                require(disabled, ValidatorNotActiveInPod());
                require(msg.sender == podOwner, OnlyEigenPodOwner());
            }

            // Call the predeploy
            bytes memory callData = bytes.concat(request.srcPubkey, request.targetPubkey);
            (bool ok,) = CONSOLIDATION_REQUEST_ADDRESS.call{value: fee}(callData);
            require(ok, PredeployFailed());

            // Emit event depending on whether this is a switch to 0x02, or a regular consolidation
            if (sourcePubkeyHash == targetPubkeyHash) emit SwitchToCompoundingRequested(sourcePubkeyHash);
            else emit ConsolidationRequested(sourcePubkeyHash, targetPubkeyHash);
        }

        // Refund remainder of msg.value
        if (remainder > 0) {
            Address.sendValue(payable(msg.sender), remainder);
        }
    }

    /// @inheritdoc IEigenPod
    function requestWithdrawal(
        WithdrawalRequest[] calldata requests
    ) external payable onlyWhenNotPaused(PAUSED_WITHDRAWAL_REQUESTS) onlyOwnerOrProofSubmitter {
        bool disabled = restakingDisabled;

        uint256 fee = getWithdrawalRequestFee();
        uint256 totalFee = fee * requests.length;
        require(msg.value >= totalFee, InsufficientFunds());
        uint256 remainder = msg.value - totalFee;

        for (uint256 i = 0; i < requests.length; i++) {
            WithdrawalRequest calldata request = requests[i];
            bytes32 pubkeyHash = _calcPubkeyHash(request.pubkey);

            // Ensure validator has verified withdrawal credentials pointed at this pod if pod isn't disabled
            // Disabled pods may also exit unverified validators.
            if (!disabled) {
                require(validatorStatus(pubkeyHash) == VALIDATOR_STATUS.ACTIVE, ValidatorNotActiveInPod());
            }

            // Call the predeploy
            bytes memory callData = abi.encodePacked(request.pubkey, request.amountGwei);
            (bool ok,) = WITHDRAWAL_REQUEST_ADDRESS.call{value: fee}(callData);
            require(ok, PredeployFailed());

            // Emit event depending on whether the request is a full exit or a partial withdrawal
            if (request.amountGwei == 0) emit ExitRequested(pubkeyHash);
            else emit WithdrawalRequested(pubkeyHash, request.amountGwei);
        }

        // Refund remainder of msg.value
        if (remainder > 0) {
            Address.sendValue(payable(msg.sender), remainder);
        }
    }

    /// @inheritdoc IEigenPod
    function recoverTokens(
        IERC20[] memory tokenList,
        uint256[] memory amountsToWithdraw,
        address recipient
    ) external onlyEigenPodOwner onlyWhenNotPaused(PAUSED_NON_PROOF_WITHDRAWALS) {
        require(tokenList.length == amountsToWithdraw.length, InputArrayLengthMismatch());
        for (uint256 i = 0; i < tokenList.length; i++) {
            tokenList[i].safeTransfer(recipient, amountsToWithdraw[i]);
        }
    }

    /// @inheritdoc IEigenPod
    function setProofSubmitter(
        address newProofSubmitter
    ) external onlyEigenPodOwner {
        emit ProofSubmitterUpdated(proofSubmitter, newProofSubmitter);
        proofSubmitter = newProofSubmitter;
    }

    /// @inheritdoc IEigenPod
    function disableRestaking() external onlyEigenPodManager {
        require(!restakingDisabled, RestakingDisabled());
        restakingDisabled = true;
        emit RestakingPermanentlyDisabled();
    }

    /// @inheritdoc IEigenPod
    function withdrawDisabledPodETH(
        address recipient
    ) external onlyEigenPodOwner onlyWhenNotPaused(PAUSED_NON_PROOF_WITHDRAWALS) nonReentrant {
        require(recipient != address(0), InputAddressZero());
        require(restakingDisabled, RestakingNotDisabled());
        uint256 amountWei = address(this).balance;
        emit DisabledPodETHWithdrawn(recipient, amountWei);
        Address.sendValue(payable(recipient), amountWei);
    }

    /// @inheritdoc IEigenPod
    function stake(
        bytes calldata pubkey,
        bytes calldata signature,
        bytes32 depositDataRoot
    ) external payable onlyEigenPodManager {
        require(!restakingDisabled, RestakingDisabled());
        // stake on ethpos
        require(msg.value == 32 ether, MsgValueNot32ETH());
        ethPOS.deposit{value: 32 ether}(pubkey, _podWithdrawalCredentials(), signature, depositDataRoot);
        emit EigenPodStaked(_calcPubkeyHash(pubkey));
    }

    /// @inheritdoc IEigenPod
    function withdrawRestakedBeaconChainETH(
        address recipient,
        uint256 amountWei
    ) external onlyEigenPodManager {
        // Blocks completing a queued withdrawal as tokens once the pod is disabled.
        require(!restakingDisabled, RestakingDisabled());
        uint64 amountGwei = uint64(amountWei / GWEI_TO_WEI);
        amountWei = amountGwei * GWEI_TO_WEI;
        // Withdrawals are paid from the pod's balance, whether or not a checkpoint has recorded it in
        // `restakedExecutionLayerGwei`. A pod only holds its own owner's ETH, and beacon chain ETH slashing is paused,
        // so the pod balance is the only limit. Shares can exceed the pod's ETH if its validators lost balance after
        // the last proven checkpoint: the withdrawal then reverts until it is completed as shares and re-queued for a
        // smaller amount, or the pod is topped up.
        require(amountWei <= address(this).balance, InsufficientWithdrawableBalance());
        uint64 restakedGwei = restakedExecutionLayerGwei;
        restakedExecutionLayerGwei = amountGwei < restakedGwei ? restakedGwei - amountGwei : 0;
        emit RestakedBeaconChainETHWithdrawn(recipient, amountWei);
        // transfer ETH from pod to `recipient` directly
        Address.sendValue(payable(recipient), amountWei);
    }

    ///
    ///                             INTERNAL FUNCTIONS
    ///

    /// @notice internal function that proves an individual validator's withdrawal credentials
    /// @param validatorIndex is the index of the validator being proven
    /// @param validatorFieldsProof is the bytes that prove the ETH validator's  withdrawal credentials against a beacon chain state root
    /// @param validatorFields are the fields of the "Validator Container", refer to consensus specs
    function _verifyWithdrawalCredentials(
        uint64 beaconTimestamp,
        bytes32 beaconStateRoot,
        uint40 validatorIndex,
        bytes calldata validatorFieldsProof,
        bytes32[] calldata validatorFields
    ) internal returns (uint256) {
        bytes32 pubkeyHash = validatorFields.getPubkeyHash();
        ValidatorInfo memory validatorInfo = _validatorPubkeyHashToInfo[pubkeyHash];

        // Withdrawal credential proofs should only be processed for "INACTIVE" validators
        require(validatorInfo.status == VALIDATOR_STATUS.INACTIVE, CredentialsAlreadyVerified());

        // Validator should be active on the beacon chain, or in the process of activating.
        // This implies the validator has reached the minimum effective balance required
        // to become active on the beacon chain.
        //
        // This check is important because the Pectra upgrade will move any validators that
        // do NOT have an activation epoch to a "pending deposit queue," temporarily resetting
        // their current and effective balances to 0. This balance can be restored if a deposit
        // is made to bring the validator's balance above the minimum activation balance.
        // (See https://github.com/ethereum/consensus-specs/blob/dev/specs/electra/fork.md#upgrading-the-state)
        //
        // In the context of EigenLayer slashing, this temporary reset would allow pod shares
        // to temporarily decrease, then be restored later. This would effectively prevent these
        // shares from being slashable on EigenLayer for a short period of time.
        require(
            validatorFields.getActivationEpoch() != BeaconChainProofs.FAR_FUTURE_EPOCH, ValidatorInactiveOnBeaconChain()
        );

        // Validator should not already be in the process of exiting. This is an important property
        // this method needs to enforce to ensure a validator cannot be already-exited by the time
        // its withdrawal credentials are verified.
        //
        // Note that when a validator initiates an exit, two values are set:
        // - exit_epoch
        // - withdrawable_epoch
        //
        // The latter of these two values describes an epoch after which the validator's ETH MIGHT
        // have been exited to the EigenPod, depending on the state of the beacon chain withdrawal
        // queue.
        //
        // Requiring that a validator has not initiated exit by the time the EigenPod sees their
        // withdrawal credentials guarantees that the validator has not fully exited at this point.
        //
        // This is because:
        // - the earliest beacon chain slot allowed for withdrawal credential proofs is the earliest
        //   slot available in the EIP-4788 oracle, which keeps the last 8192 slots.
        // - when initiating an exit, a validator's earliest possible withdrawable_epoch is equal to
        //   1 + MAX_SEED_LOOKAHEAD + MIN_VALIDATOR_WITHDRAWABILITY_DELAY == 261 epochs (8352 slots).
        //
        // (See https://eth2book.info/capella/part3/helper/mutators/#initiate_validator_exit)
        require(validatorFields.getExitEpoch() == BeaconChainProofs.FAR_FUTURE_EPOCH, ValidatorIsExitingBeaconChain());

        // Ensure the validator's withdrawal credentials are pointed at this pod
        require(
            validatorFields.getWithdrawalCredentials() == bytes32(_podWithdrawalCredentials())
                || validatorFields.getWithdrawalCredentials() == bytes32(_podCompoundingWithdrawalCredentials()),
            WithdrawalCredentialsNotForEigenPod()
        );

        // Get the validator's effective balance. Note that this method uses effective balance, while
        // `verifyCheckpointProofs` uses current balance. Effective balance is updated per-epoch - so it's
        // less accurate, but is good enough for verifying withdrawal credentials.
        uint64 restakedBalanceGwei = validatorFields.getEffectiveBalanceGwei();

        // Verify passed-in validatorFields against verified beaconStateRoot:
        BeaconChainProofs.verifyValidatorFields({
            proofVersion: _getProofVersion(beaconTimestamp),
            beaconStateRoot: beaconStateRoot,
            validatorFields: validatorFields,
            validatorFieldsProof: validatorFieldsProof,
            validatorIndex: validatorIndex
        });

        // Account for validator in future checkpoints. Note that if this pod has never started a
        // checkpoint before, `lastCheckpointedAt` will be zero here. This is fine because the main
        // purpose of `lastCheckpointedAt` is to enforce that newly-verified validators are not
        // eligible to progress already-existing checkpoints - however in this case, no checkpoints exist.
        activeValidatorCount++;
        uint64 lastCheckpointedAt =
            currentCheckpointTimestamp == 0 ? lastCheckpointTimestamp : currentCheckpointTimestamp;

        // Proofs complete - create the validator in state
        _validatorPubkeyHashToInfo[pubkeyHash] = ValidatorInfo({
            validatorIndex: validatorIndex,
            restakedBalanceGwei: restakedBalanceGwei,
            lastCheckpointedAt: lastCheckpointedAt,
            status: VALIDATOR_STATUS.ACTIVE
        });

        // Add the validator's balance to the checkpoint's previous beacon balance
        // Note that even if this checkpoint is not active, the next one will include
        // the validator's restaked balance during the checkpoint process
        _currentCheckpoint.prevBeaconBalanceGwei += restakedBalanceGwei;

        emit ValidatorRestaked(pubkeyHash);
        emit ValidatorBalanceUpdated(pubkeyHash, lastCheckpointedAt, restakedBalanceGwei);
        return restakedBalanceGwei * GWEI_TO_WEI;
    }

    /// @dev Records a checkpoint without beacon chain proofs. Beacon chain proofs stop working at Glamsterdam, so a
    /// checkpoint finalizes as soon as it starts and credits no shares. It credits the pod's balance to
    /// `restakedExecutionLayerGwei`, so `withdrawableRestakedExecutionLayerGwei` keeps reporting the checkpointed ETH
    /// and `balance - withdrawableRestakedExecutionLayerGwei` keeps reporting ETH not yet checkpointed. Withdrawals
    /// are paid from the pod balance (see `withdrawRestakedBeaconChainETH`), and ETH beyond the pod owner's shares is
    /// swept with `disablePod`.
    /// @dev Abandons any checkpoint left open from before checkpoints became proofless, since it can no longer be
    /// completed.
    /// @dev `lastCheckpointTimestamp` is not updated: it keeps the timestamp of the last checkpoint that was
    /// completed with beacon chain proofs.
    /// @param revertIfNoBalance If the pod's ETH balance not yet checkpointed is 0 and this is true, this method will
    /// revert
    function _startCheckpoint(
        bool revertIfNoBalance
    ) internal {
        // Guards both `startCheckpoint` and `verifyStaleBalance`.
        require(!restakingDisabled, RestakingDisabled());
        if (currentCheckpointTimestamp != 0) _abandonCheckpoint();

        uint64 balanceGwei = uint64(address(this).balance / GWEI_TO_WEI);
        if (revertIfNoBalance && balanceGwei <= restakedExecutionLayerGwei) {
            revert NoBalanceToCheckpoint();
        }

        restakedExecutionLayerGwei = balanceGwei;
        emit CheckpointCreated(uint64(block.timestamp), bytes32(0), 0);
        emit CheckpointFinalized(uint64(block.timestamp), 0);
    }

    /// @dev Abandons the open checkpoint without applying it.
    function _abandonCheckpoint() internal {
        uint64 openCheckpointTimestamp = currentCheckpointTimestamp;
        delete currentCheckpointTimestamp;
        delete _currentCheckpoint;
        emit CheckpointAbandoned(openCheckpointTimestamp);
    }

    function _podWithdrawalCredentials() internal view returns (bytes memory) {
        return abi.encodePacked(bytes1(uint8(1)), bytes11(0), address(this));
    }

    function _podCompoundingWithdrawalCredentials() internal view returns (bytes memory) {
        return abi.encodePacked(bytes1(uint8(2)), bytes11(0), address(this));
    }

    ///@notice Calculates the pubkey hash of a validator's pubkey as per SSZ spec
    function _calcPubkeyHash(
        bytes memory validatorPubkey
    ) internal pure returns (bytes32) {
        require(validatorPubkey.length == 48, InvalidPubKeyLength());
        return sha256(abi.encodePacked(validatorPubkey, bytes16(0)));
    }

    /// @dev Returns the current fee required to query either the EIP-7002 or EIP-7251 predeploy
    function _getFee(
        address predeploy
    ) internal view returns (uint256) {
        (bool success, bytes memory result) = predeploy.staticcall("");
        require(success && result.length == 32, FeeQueryFailed());

        return uint256(bytes32(result));
    }

    /// @notice Returns the PROOF_TYPE depending on the `proofTimestamp` in relation to the fork timestamp.
    function _getProofVersion(
        uint64 proofTimestamp
    ) internal view returns (BeaconChainProofs.ProofVersion) {
        /// Get the timestamp of the Pectra fork, read from the `EigenPodManager`
        /// This returns the timestamp of the first non-missed slot at or after the Pectra hard fork
        uint64 forkTimestamp = eigenPodManager.pectraForkTimestamp();
        require(forkTimestamp != 0, ForkTimestampZero());

        /// We check if the proofTimestamp is <= pectraForkTimestamp because a `proofTimestamp` at the `pectraForkTimestamp`
        /// is considered to be Pre-Pectra given the EIP-4788 oracle returns the parent block.
        return
            proofTimestamp <= forkTimestamp
                ? BeaconChainProofs.ProofVersion.DENEB
                : BeaconChainProofs.ProofVersion.PECTRA;
    }

    ///
    ///                         VIEW FUNCTIONS
    ///

    /// @inheritdoc IEigenPod
    function withdrawableRestakedExecutionLayerGwei() external view returns (uint64) {
        return restakedExecutionLayerGwei;
    }

    /// @inheritdoc IEigenPod
    function validatorPubkeyHashToInfo(
        bytes32 validatorPubkeyHash
    ) public view returns (ValidatorInfo memory) {
        return _validatorPubkeyHashToInfo[validatorPubkeyHash];
    }

    /// @inheritdoc IEigenPod
    function validatorPubkeyToInfo(
        bytes calldata validatorPubkey
    ) public view returns (ValidatorInfo memory) {
        return _validatorPubkeyHashToInfo[_calcPubkeyHash(validatorPubkey)];
    }

    /// @inheritdoc IEigenPod
    function validatorStatus(
        bytes32 pubkeyHash
    ) public view returns (VALIDATOR_STATUS) {
        return _validatorPubkeyHashToInfo[pubkeyHash].status;
    }

    /// @inheritdoc IEigenPod
    function validatorStatus(
        bytes calldata validatorPubkey
    ) external view returns (VALIDATOR_STATUS) {
        bytes32 validatorPubkeyHash = _calcPubkeyHash(validatorPubkey);
        return _validatorPubkeyHashToInfo[validatorPubkeyHash].status;
    }

    /// @inheritdoc IEigenPod
    function currentCheckpoint() public view returns (Checkpoint memory) {
        return _currentCheckpoint;
    }

    /// @inheritdoc IEigenPod
    function getParentBlockRoot(
        uint64 timestamp
    ) public view returns (bytes32) {
        require(block.timestamp - timestamp < BEACON_ROOTS_HISTORY_BUFFER_LENGTH * 12, TimestampOutOfRange());

        (bool success, bytes memory result) = BEACON_ROOTS_ADDRESS.staticcall(abi.encode(timestamp));

        require(success && result.length > 0, InvalidEIP4788Response());
        return abi.decode(result, (bytes32));
    }

    /// @inheritdoc IEigenPod
    function getConsolidationRequestFee() public view returns (uint256) {
        return _getFee(CONSOLIDATION_REQUEST_ADDRESS);
    }

    /// @inheritdoc IEigenPod
    function getWithdrawalRequestFee() public view returns (uint256) {
        return _getFee(WITHDRAWAL_REQUEST_ADDRESS);
    }
}
