// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract DaosLive { address public token; address public immutable owner = msg.sender; function finalize(bytes32 salt) external returns(address){ require(msg.sender==owner,"not owner"); token=address(new DaosToken{salt: salt}()); return token; } } // FIX: CREATE2 with the owner's salt
contract Exploit { bool public seeded; bool public harmed; event Proof(bool frontRun);
    function run() external { DaosLive live=new DaosLive(); address predicted=address(uint160(uint256(keccak256(abi.encodePacked(address(this),uint256(1)))))); seeded=true;
        // @> token = address(new BeaconProxy(...)) deployed at a predictable CREATE address
        address deployed=IDaosLiveV1(address(live)).finalize(); harmed=seeded&&deployed==predicted; emit Proof(harmed); require(harmed,"address unpredictable"); }
}

// The token the patched finalize() deploys with CREATE2 (stands in for the DaosToken BeaconProxy).
contract DaosToken {}

// The pre-fix entry point. The attacker keeps sending the same calldata (the no-salt
// finalize() selector) as in the vulnerable run; the patched DaosLive no longer exposes it.
interface IDaosLiveV1 {
    function finalize() external returns (address);
}
