// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract Exploit { uint256 public unlockingPercentage; bool public harmed; event Proof(uint256 percentage);
    uint256 private constant _SCALER = 1e18;

    /// Unlocking percentage in basis points. Superfluid shipped this formula in
    /// sup-token commit f7c91a5: 20% plus 80% scaled by sqrt(period) / sqrt(540 days).
    function getUnlockingPercentage(uint256 unlockPeriod) public pure returns (uint256) {
        return (2_000 + ((8_000 * _sqrt(unlockPeriod * _SCALER)) / _sqrt(540 days * _SCALER)));
    }

    function run() external { uint256 unlockPeriod=540 days;
        unlockingPercentage=getUnlockingPercentage(unlockPeriod); harmed=unlockingPercentage>10000; emit Proof(unlockingPercentage); require(harmed,"period bounded"); }

    function _sqrt(uint256 x) internal pure returns (uint256 y) {
        if (x == 0) return 0;
        uint256 z = (x + 1) / 2;
        y = x;
        while (z < y) {
            y = z;
            z = (x / z + z) / 2;
        }
    }
}
