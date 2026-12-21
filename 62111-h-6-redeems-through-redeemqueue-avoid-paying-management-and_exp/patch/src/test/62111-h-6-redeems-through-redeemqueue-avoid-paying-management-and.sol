// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract Exploit { uint256 public activeShares=1000; uint256 public burned; uint256 public feesPaid; bool public harmed; event Proof(uint256 burned,uint256 fees);
    function redeem(uint256 shares) public {
        // FIX: lockSharesOf instead of burn; shares stay in activeShares and the fee is charged
        burned=0; feesPaid=shares/10; }
    function run() external { uint256 redeemShares=100; uint256 fee=redeemShares/10;
        redeem(redeemShares);
        harmed=feesPaid<fee; emit Proof(burned,feesPaid); require(harmed,"fee charged"); }
}
