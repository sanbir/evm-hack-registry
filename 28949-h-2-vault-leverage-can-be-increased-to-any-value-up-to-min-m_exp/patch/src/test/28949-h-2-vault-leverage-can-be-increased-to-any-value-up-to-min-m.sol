// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract Exploit { uint256 public newLeverage; bool public harmed; event Proof(uint256 leverage);
    /// Collateral redeemed while a position remains open. Perennial's hotfix caps this
    /// by `closable`, not `closable * LEVERAGE_BUFFER`. A full close is not capped.
    function quote(uint256 currentPosition, uint256 currentCollateral, uint256 closable, uint256 leverage) public pure returns (uint256 maxRedeem, uint256 resulting) {
        if (closable >= currentPosition) return (currentCollateral, 0);
        maxRedeem = closable;
        uint256 newPosition = currentPosition - closable;
        uint256 newCollateral = currentCollateral - maxRedeem;
        resulting = newPosition * leverage / newCollateral;
    }
    function run() external { uint256 currentPosition=100; uint256 currentCollateral=100; uint256 closable=49; uint256 leverage=2; uint256 buffer=2;
        (, uint256 resulting) = quote(currentPosition, currentCollateral, closable, leverage); newLeverage=resulting; harmed=newLeverage>leverage*buffer; emit Proof(newLeverage); require(harmed,"leverage bounded"); }
}
