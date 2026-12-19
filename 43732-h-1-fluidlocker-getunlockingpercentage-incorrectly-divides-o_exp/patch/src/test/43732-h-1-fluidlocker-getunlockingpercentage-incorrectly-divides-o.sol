// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract Exploit { uint256 public buggyPenalty; uint256 public expectedPenalty; bool public harmed; event Proof(uint256 buggy,uint256 expected);
    function run() external { uint256 S=1e18; uint256 unlockPeriod=540 days;
        // FIX: 2_000 + 8_000 * sqrt(unlockPeriod * S) / sqrt(540 days * S) (Superfluid f7c91a5)
        buggyPenalty=(2_000+((8_000*_sqrt(unlockPeriod*S))/_sqrt(540 days*S)));
        expectedPenalty=10_000; harmed=buggyPenalty!=expectedPenalty;
        emit Proof(buggyPenalty,expectedPenalty);
        require(harmed,"formula fixed"); }
    function _sqrt(uint256 x) internal pure returns (uint256 y) { if (x==0) return 0; uint256 z=(x+1)/2; y=x; while (z<y) { y=z; z=(x/z+z)/2; } }
}
