//SPDX-License-Identifier: MIT

pragma solidity 0.8.23;

import {Context} from "@openzeppelin/contracts/utils/Context.sol";
import {ERC20Internal} from "./ERC20Internal.sol";
import {IErrors} from "../interfaces/IErrors.sol";
import {BytesUtil} from "../libraries/BytesUtil.sol";

abstract contract ERC20BasicApproveExtension is IErrors, ERC20Internal, Context {
    /// @notice Approve `target` to spend `amount` and call it with data.
    /// @param target The address to be given rights to transfer and destination of the call.
    /// @param amount The number of tokens allowed.
    /// @param data The bytes for the call.
    /// @return The data of the call.
    function approveAndCall(
        address target,
        uint256 amount,
        bytes calldata data
    ) external payable returns (bytes memory) {
        if (!BytesUtil.doFirstParamEqualsAddress(data, _msgSender())) {
            revert FirstParamNotSender();
        }
        if (!_isCallTargetAllowed(target)) {
            revert CallTargetNotAllowed();
        }

        _approveFor(_msgSender(), target, amount);

        // solhint-disable-next-line avoid-low-level-calls
        (bool success, bytes memory returnData) = target.call{value: msg.value}(data);
        if (!success) {
            revert CallFailed(string(returnData));
        }
        return returnData;
    }

    /// @notice Temporarily approve `target` to spend `amount` and call it with data.
    /// Previous approvals remains unchanged.
    /// @param target The destination of the call, allowed to spend the amount specified
    /// @param amount The number of tokens allowed to spend.
    /// @param data The bytes for the call.
    /// @return The data of the call.
    function paidCall(address target, uint256 amount, bytes calldata data) external payable returns (bytes memory) {
        if (!BytesUtil.doFirstParamEqualsAddress(data, _msgSender())) {
            revert FirstParamNotSender();
        }
        if (!_isCallTargetAllowed(target)) {
            revert CallTargetNotAllowed();
        }

        if (amount > 0) {
            _addAllowanceIfNeeded(_msgSender(), target, amount);
        }

        // solhint-disable-next-line avoid-low-level-calls
        (bool success, bytes memory returnData) = target.call{value: msg.value}(data);
        if (!success) {
            revert CallFailed(string(returnData));
        }

        return returnData;
    }

    /// @notice Error for a call target that the token must never call as itself
    error CallTargetNotAllowed();

    /// @dev Whether approveAndCall / paidCall may call `target` with this contract as msg.sender.
    /// Override to exclude contracts that authorize this token by msg.sender (e.g. a LayerZero endpoint).
    function _isCallTargetAllowed(address /*target*/) internal view virtual returns (bool) {
        return true;
    }
}
