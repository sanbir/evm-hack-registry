// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract Exploit { uint256 public closable; uint256 public position; bool public liquidated; bool public harmed; event Proof(uint256 position);
    error MarketInvalidProtectionError();
    function run() external { _protected(1_000_000); require(harmed,"increase blocked"); }
    function liquidate(uint256 newPosition) external { _protected(newPosition); }
    function _protected(uint256 newPosition) internal { closable=0; position=1;
        // @> !context.closable.isZero() || (other checks) lets a protected order increase a position
        // Protected order must decrease: maker + long + short < 0 (perennial-v2 PR 149).
        if (newPosition >= position) revert MarketInvalidProtectionError();
        if(closable==0) position=newPosition; liquidated=true; harmed=liquidated&&position>1; emit Proof(position); }
}
