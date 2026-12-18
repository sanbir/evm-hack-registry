// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "../interfaces/IJamBalanceManager.sol";
import "../base/Errors.sol";

library JamInteraction {

    /// @dev Data representing an interaction on the chain
    struct Data {
        bool result; // If the interaction is required to succeed
        address to;
        uint256 value;
        bytes data;
    }

    function runInteractions(Data[] calldata interactions, IJamBalanceManager balanceManager) internal returns (bool) {
        for (uint i; i < interactions.length; ++i) {
            Data calldata interaction = interactions[i];
            require(interaction.to != address(balanceManager), CallToBalanceManagerNotAllowed());
            require(!isTransferFrom(interaction.data), TransferFromNotAllowed());
            (bool execResult,) = payable(interaction.to).call{ value: interaction.value }(interaction.data);
            if (!execResult && interaction.result) return false;
        }
        return true;
    }

    function runInteractionsM(Data[] memory interactions, IJamBalanceManager balanceManager) internal returns (bool) {
        for (uint i; i < interactions.length; ++i) {
            Data memory interaction = interactions[i];
            require(interaction.to != address(balanceManager), CallToBalanceManagerNotAllowed());
            require(!isTransferFromM(interaction.data), TransferFromNotAllowed());
            (bool execResult,) = payable(interaction.to).call{ value: interaction.value }(interaction.data);
            if (!execResult && interaction.result) return false;
        }
        return true;
    }

    /// @dev Interactions run with the settlement as msg.sender, so they must never spend an allowance granted to it:
    /// user tokens are pulled only through balanceManager. 0x23b872dd = transferFrom(address,address,uint256).
    function isTransferFrom(bytes calldata data) private pure returns (bool r) {
        assembly ("memory-safe") {
            r := and(gt(data.length, 3), eq(shr(224, calldataload(data.offset)), 0x23b872dd))
        }
    }

    function isTransferFromM(bytes memory data) private pure returns (bool r) {
        assembly ("memory-safe") {
            r := and(gt(mload(data), 3), eq(shr(224, mload(add(data, 32))), 0x23b872dd))
        }
    }
}

/// @notice Thrown when an interaction tries to pull tokens with an allowance granted to the settlement contract
error TransferFromNotAllowed();