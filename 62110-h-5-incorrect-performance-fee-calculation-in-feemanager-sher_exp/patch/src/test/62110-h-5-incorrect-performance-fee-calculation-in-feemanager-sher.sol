// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract Exploit { uint256 public buggyFee; uint256 public correctFee; bool public harmed; event Proof(uint256 buggy,uint256 correct);
    function run() external { uint256 minPrice=100e18; uint256 price=90e18; uint256 totalShares=100; uint256 performanceFee=1e5;
        // @> shares = Math.mulDiv(minPriceD18_ - priceD18, $.performanceFeeD6 * totalShares, 1e24);
        buggyFee=(minPrice-price)*performanceFee*totalShares/(1e6*price); correctFee=(minPrice-price)*performanceFee*totalShares/(1e6*price); harmed=buggyFee!=correctFee; emit Proof(buggyFee,correctFee); require(harmed,"fee formula"); }

    /// @dev FIX: divide by priceD18 * 1e6, matching FeeManager.calculateFee after mellow-finance/flexible-vaults#21.
    function calculateFee(uint256 minPriceD18_, uint256 priceD18, uint256 totalShares, uint256 performanceFeeD6) public pure returns (uint256 shares) {
        if (priceD18 < minPriceD18_ && minPriceD18_ != 0) {
            shares = (minPriceD18_ - priceD18) * performanceFeeD6 * totalShares / (priceD18 * 1e6);
        }
    }
}
