// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import { console2 } from "forge-std/Test.sol";

import {
    SimpleAccount
} from "@account-abstraction/contracts/samples/SimpleAccount.sol";
import {
    IEntryPoint
} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";
import {
    IPaymaster
} from "@account-abstraction/contracts/interfaces/IPaymaster.sol";
import {
    UserOperation
} from "@account-abstraction/contracts/interfaces/UserOperation.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    SafeERC20
} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {
    Create2ForwarderFactory
} from "./forwarder/Create2ForwarderFactory.sol";
import {
    BridgeParams,
    CheckoutPoolInterface,
    CheckoutState,
    SwapParams
} from "./interfaces/CheckoutPoolInterface.sol";
import {
    CheckoutPoolEventsAndErrors
} from "./interfaces/CheckoutPoolEventsAndErrors.sol";
import {
    InspectablePaymasterInterface
} from "./interfaces/InspectablePaymasterInterface.sol";
import { CheckoutPaymaster } from "./paymaster/CheckoutPaymaster.sol";
import { GuardianOwnable } from "./utils/GuardianOwnable.sol";

contract CheckoutPool is
    GuardianOwnable,
    CheckoutPoolInterface,
    CheckoutPoolEventsAndErrors
{
    using SafeERC20 for IERC20;

    IEntryPoint public immutable ENTRY_POINT;
    // TODO: Make this immutable by being really clever with the deploy script.
    Create2ForwarderFactory public FORWARDER_FACTORY;

    bool public _ALLOW_ALL_;
    mapping(address target => bool isAllowed) public _ALLOWED_SWAP_TARGETS_;
    mapping(address target => bool isAllowed) public _ALLOWED_BRIDGE_TARGETS_;
    mapping(uint256 chainId => bool isAllowed) public _ALLOWED_CHAIN_IDS_;
    mapping(IERC20 asset => uint256 excessAmount) public _POOL_EXCESS_;

    /// @dev Active checkout accounts.
    mapping(address depositAddress => CheckoutState checkout)
        internal _CHECKOUTS_;

    /// @dev Appended after the existing state variables (storage layout unchanged).
    address public operator;

    error OnlyOperatorAllowed(address caller, address operator);

    modifier allowedSwapTarget(address target) {
        if (!(_ALLOW_ALL_ || _ALLOWED_SWAP_TARGETS_[target])) {
            revert SwapTargetNotAllowed(target);
        }
        _;
    }

    modifier allowedBridgeTarget(address target) {
        if (!(_ALLOW_ALL_ || _ALLOWED_BRIDGE_TARGETS_[target])) {
            revert BridgeTargetNotAllowed(target);
        }
        _;
    }

    modifier onlyOperator() {
        if (msg.sender != operator) {
            revert OnlyOperatorAllowed(msg.sender, operator);
        }
        _;
    }

    modifier notExpired(uint256 expiration) {
        if (block.timestamp >= expiration) {
            revert CheckoutExpired();
        }
        _;
    }

    // TODO: Must be payable to receive... refund? from entry point?
    receive() external payable {}

    constructor(address guardian, IEntryPoint entryPoint) {
        _transferOwnership(guardian);
        ENTRY_POINT = entryPoint;
    }

    // TODO: Remove this function before going to prod?
    function setAllowAll(bool isAllowed) external onlyOwner {
        _ALLOW_ALL_ = isAllowed;
    }

    // TODO: Remove this function after making FORWARDER_FACTORY immutable.
    function setForwarderFactory(
        Create2ForwarderFactory fowarderFactory
    ) external onlyOwner {
        FORWARDER_FACTORY = fowarderFactory;
    }

    function setOperator(address newOperator) external onlyOwner {
        operator = newOperator;
    }

    // TODO: Support a timelock on this function.
    function addAllowedSwapTargets(
        address[] calldata targets
    ) external onlyOwner {
        _updateAllowedSwapTargets(targets, true);
    }

    // TODO: Support a timelock on this function.
    function addAllowedBridgeTargets(
        address[] calldata targets
    ) external onlyOwner {
        _updateAllowedBridgeTargets(targets, true);
    }

    // TODO: Support a timelock on this function.
    function addAllowedChainIds(
        uint256[] calldata chainIds
    ) external onlyOwner {
        _updateAllowedChainIds(chainIds, true);
    }

    function removeAllowedSwapTargets(
        address[] calldata targets
    ) external onlyOwner {
        _updateAllowedSwapTargets(targets, false);
    }

    function removeAllowedBridgeTargets(
        address[] calldata targets
    ) external onlyOwner {
        _updateAllowedBridgeTargets(targets, false);
    }

    function removeAllowedChainIds(
        uint256[] calldata chainIds
    ) external onlyOwner {
        _updateAllowedChainIds(chainIds, false);
    }

    function addExcessToPool(IERC20 asset, uint256 amount) external {
        _POOL_EXCESS_[asset] += amount;

        asset.safeTransferFrom(msg.sender, address(this), amount);

        emit ExcessAdded(asset, amount);
    }

    function removeExcessFromPool(
        IERC20 asset,
        uint256 amount
    ) external onlyOwner {
        // Will revert if amount is greater than excess balance.
        _POOL_EXCESS_[asset] -= amount;

        asset.safeTransfer(msg.sender, amount);

        emit ExcessRemoved(asset, amount);
    }

    /**
     * @notice Deposit funds to create a checkout account.
     */
    function deposit(
        CheckoutState calldata checkout
    ) external notExpired(checkout.params.expiration) {
        address depositAddress = msg.sender;

        checkout.heldAsset.safeTransferFrom(
            depositAddress,
            address(this),
            checkout.heldAmount
        );

        _CHECKOUTS_[depositAddress] = checkout;

        emit Deposited(depositAddress, checkout.heldAsset, checkout.heldAmount);
    }

    // TODO: Only allow to be executed by an operator.
    function swap(
        address depositAddress,
        SwapParams calldata swapParams
    )
        external
        notExpired(_CHECKOUTS_[depositAddress].params.expiration)
        allowedSwapTarget(swapParams.target)
        onlyOperator
    {
        // Read checkout state from storage.
        CheckoutState storage checkout = _getCheckout(depositAddress);
        IERC20 heldAsset = checkout.heldAsset;
        uint256 heldAmount = checkout.heldAmount;

        // Get starting balance of the asset to receive from the swap.
        uint256 balanceBefore = swapParams.receivedAsset.balanceOf(
            address(this)
        );

        // Set the allowance on the swap spender.
        //
        // Note: Using approve() instead of safeIncreaseAllowance() or forceApprove() under the
        // assumption that all allowances from this contract will be zero in between transactions.
        heldAsset.approve(swapParams.spender, heldAmount);

        // Execute the swap.
        (bool success, bytes memory returnData) = swapParams.target.call(
            swapParams.callData
        );
        if (!success) {
            revert SwapReverted(returnData);
        }

        // Require that the full allowance was spent.
        //
        // IMPORTANT NOTE: We assume the swap contract supports spending an exact amount.
        //
        // Note: This check will fail with some ERC-20 implementations in the case
        // where heldAmount = type(uint256).max. We assume that this is impossible in practice.
        uint256 remainingAllowance = heldAsset.allowance(
            address(this),
            swapParams.spender
        );
        if (remainingAllowance != 0) {
            revert SwapDidNotSpendExactAmount(remainingAllowance);
        }

        uint256 receivedAmount;
        {
            uint256 balanceAfter = swapParams.receivedAsset.balanceOf(
                address(this)
            );
            // Note: The tx will revert if the received asset balance decreased.
            receivedAmount = balanceAfter - balanceBefore;
        }

        // Write checkout state to storage.
        checkout.heldAsset = swapParams.receivedAsset;
        checkout.heldAmount = receivedAmount;

        emit Swapped(
            depositAddress,
            swapParams.target,
            swapParams.receivedAsset,
            receivedAmount
        );
    }

    // TODO: Only allow to be executed by an operator.
    function bridge(
        address depositAddress,
        BridgeParams calldata bridgeParams
    )
        external
        notExpired(_CHECKOUTS_[depositAddress].params.expiration)
        allowedBridgeTarget(bridgeParams.target)
        onlyOperator
    {
        // Read checkout state from storage.
        // Note: Read the whole thing into memory since we use it later.
        CheckoutState memory checkout = _getCheckout(depositAddress);
        IERC20 heldAsset = checkout.heldAsset;
        uint256 heldAmount = checkout.heldAmount;
        uint256 targetChainId = checkout.params.targetChainId;

        // Sanity check that we are not already on the target chain.
        if (targetChainId == block.chainid) {
            revert BridgeAlreadyOnTargetChain();
        }

        // Require that the chain ID is allowed/supported.
        if (!(_ALLOW_ALL_ || _ALLOWED_CHAIN_IDS_[targetChainId])) {
            revert BridgeChainIdNotAllowed(targetChainId);
        }

        // Set the allowance on the bridge spender.
        //
        // Note: Using approve() isntead of safeIncreaseAllowance() or forceApprove() under the
        // assumption that all allowances from this contract will be zero in between transactions.
        heldAsset.approve(bridgeParams.spender, heldAmount);

        // TODO: Explain security considerations for this salt.
        bytes32 salt = keccak256(abi.encodePacked(blockhash(block.number - 1)));

        // Get the counterfactual deployment deposit address for the target chain.
        //
        // IMPORTANT NOTE: This implementation assumes that the forwarder factory has the same
        // address on each chain. This has to be ensured before a chain ID is added to the allowed
        // list of target chain IDs.
        CheckoutState memory bridgedCheckout = CheckoutState({
            params: checkout.params,
            heldAsset: bridgeParams.bridgeReceivedAsset,
            heldAmount: bridgeParams.minBridgeReceivedAmount
        });
        address targetChainDepositAddress = FORWARDER_FACTORY
            .getAddressForChain(bridgedCheckout, salt, targetChainId);

        // Execute the bridge call.
        _bridgeToRecipient(
            bridgeParams.target,
            bridgeParams.callData,
            targetChainDepositAddress
        );

        // Require that the full allowance was spent.
        //
        // IMPORTANT NOTE: We assume the bridge contract supports spending an exact amount.
        uint256 remainingAllowance = heldAsset.allowance(
            address(this),
            bridgeParams.spender
        );
        if (remainingAllowance != 0) {
            revert BridgeDidNotSpendExactAmount(remainingAllowance);
        }

        // Delete the checkout from storage.
        delete _CHECKOUTS_[depositAddress];

        emit Bridged(
            depositAddress,
            targetChainDepositAddress,
            bridgeParams.target,
            bridgeParams.bridgeReceivedAsset,
            bridgeParams.minBridgeReceivedAmount
        );
    }

    // TODO: Only allow to be called by an operator.
    function executeWithPaymaster(
        CheckoutPaymaster paymaster,
        address depositAddress,
        uint256 executionAmount,
        UserOperation[] calldata ops
    ) external {
        bytes memory callData = abi.encodeWithSelector(
            this.execute.selector,
            depositAddress,
            executionAmount,
            ops
        );
        paymaster.activateAndCall(address(this), callData);
    }

    // TODO: Only allow to be called by the paymaster.
    // TODO: Give the LP a way to cancel a checkout in the case where execution is impossible due
    // to the userOp nonce being used. Or give up on an execution if it can no longer be executed
    // for other reasons? / Option to mark it as failed if we detect that the user op failed.
    function execute(
        address depositAddress,
        uint256 executionAmount,
        UserOperation[] calldata ops
    ) external notExpired(_CHECKOUTS_[depositAddress].params.expiration) {
        // Note: Currently having execute() take an array UserOperation[] in case this is more
        // gas efficient than creating the array explicitly in order to call handleOps(). (?)
        if (ops.length != 1) {
            revert ExecuteInvalidOpsLength();
        }

        CheckoutState storage checkout = _getCheckout(depositAddress);
        IERC20 heldAsset = checkout.heldAsset;
        uint256 heldAmount = checkout.heldAmount;

        if (block.chainid != checkout.params.targetChainId) {
            revert ExecuteChainNotReady(block.chainid);
        }

        if (heldAsset != checkout.params.targetAsset) {
            revert ExecuteAssetNotReady(heldAsset);
        }

        // Note that the execution amount can be larger than the targetAmount, and in fact should
        // be, if such an amount is required in order to execute the userOp successfully.
        if (executionAmount < checkout.params.targetAmount) {
            revert ExecuteInvalidAmount(executionAmount);
        }

        bytes32 calculatedUserOpHash = ENTRY_POINT.getUserOpHash(ops[0]);
        if (calculatedUserOpHash != checkout.params.userOpHash) {
            revert ExecuteInvalidUserOp(calculatedUserOpHash);
        }

        // Add or subtract from the excess amount in the pool, depending on whether the
        // execution amount is greater or less than the held amount.
        if (executionAmount < heldAmount) {
            _POOL_EXCESS_[heldAsset] += heldAmount - executionAmount;
        } else if (executionAmount > heldAmount) {
            uint256 oldExcessAmount = _POOL_EXCESS_[heldAsset];
            uint256 excessSpend = executionAmount - heldAmount;
            if (oldExcessAmount < excessSpend) {
                revert ExecuteInsufficientExcessBalance(
                    oldExcessAmount,
                    executionAmount,
                    heldAmount
                );
            }
            _POOL_EXCESS_[heldAsset] = oldExcessAmount - excessSpend;
        }

        // Send the execution amount to the userOp sender and execute the userOp.
        heldAsset.safeTransfer(ops[0].sender, executionAmount);
        ENTRY_POINT.handleOps(ops, payable(this)); // TODO: Is this the right beneficiary?

        // Revert if the userOp reverted.
        {
            address paymasterAddress = address(
                bytes20(ops[0].paymasterAndData[:20])
            );
            IPaymaster.PostOpMode userOpMode = InspectablePaymasterInterface(
                paymasterAddress
            ).getLastOpMode();
            if (userOpMode != IPaymaster.PostOpMode.opSucceeded) {
                revert ExecuteUserOpReverted(userOpMode);
            }
        }

        // Delete the checkout from storage.
        delete _CHECKOUTS_[depositAddress];

        emit Executed(depositAddress, executionAmount);
    }

    function checkoutExists(
        address depositAddress
    ) external view returns (bool) {
        return _CHECKOUTS_[depositAddress].params.userOpHash != bytes32(0);
    }

    function getCheckout(
        address depositAddress
    ) external view returns (CheckoutState memory) {
        return _getCheckout(depositAddress);
    }

    function getCheckoutOrZero(
        address depositAddress
    ) external view returns (CheckoutState memory) {
        return _CHECKOUTS_[depositAddress];
    }

    function _getCheckout(
        address depositAddress
    ) internal view returns (CheckoutState storage) {
        CheckoutState storage checkout = _CHECKOUTS_[depositAddress];
        if (checkout.params.userOpHash == bytes32(0)) {
            revert CheckoutDoesNotExist();
        }
        return checkout;
    }

    function _updateAllowedSwapTargets(
        address[] calldata targets,
        bool isAllowed
    ) internal {
        uint256 n = targets.length;
        for (uint256 i; i < n; ++i) {
            address target = targets[i];
            _ALLOWED_SWAP_TARGETS_[target] = isAllowed;
            emit UpdatedAllowedSwapTarget(target, isAllowed);
        }
    }

    function _updateAllowedBridgeTargets(
        address[] calldata targets,
        bool isAllowed
    ) internal {
        uint256 n = targets.length;
        for (uint256 i; i < n; ++i) {
            address target = targets[i];
            _ALLOWED_BRIDGE_TARGETS_[target] = isAllowed;
            emit UpdatedAllowedBridgeTarget(target, isAllowed);
        }
    }

    function _updateAllowedChainIds(
        uint256[] calldata chainids,
        bool isAllowed
    ) internal {
        uint256 n = chainids.length;
        for (uint256 i; i < n; ++i) {
            uint256 chainId = chainids[i];
            _ALLOWED_CHAIN_IDS_[chainId] = isAllowed;
            emit UpdatedAllowedChainIds(chainId, isAllowed);
        }
    }

    function _bridgeToRecipient(
        address target,
        bytes calldata callData,
        address targetChainDepositAddress
    ) internal {
        // TODO: This function is responsible for either validating or setting the recipient,
        // as needed.
        (bool success, bytes memory returnData) = target.call(callData);
        if (!success) {
            revert BridgeReverted(returnData);
        }
    }
}
