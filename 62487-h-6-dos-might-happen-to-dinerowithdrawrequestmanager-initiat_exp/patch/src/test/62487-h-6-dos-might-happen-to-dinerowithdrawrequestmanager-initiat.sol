// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract Exploit { uint256 public nonce; bool public harmed; event Proof(uint256 nonceAfter);
    function run() external { nonce=type(uint256).max;
        // @> uint256 nonce = ++s_batchNonce;
        nonce = initiateWithdraw(); harmed=nonce==0; emit Proof(nonce); require(harmed,"nonce did not wrap"); } // FIX: request id from a fresh holder, not ++counter

    /// @dev FIX (notional-exponent PR #20): each withdraw request gets its own holder contract and the
    /// request id is that holder's address, so ids stay unique without a counter that can run out.
    function initiateWithdraw() public returns (uint256 requestId) {
        WithdrawRequestHolder holder = new WithdrawRequestHolder(address(this));
        return uint256(uint160(address(holder)));
    }
}

/// @dev FIX: stand-in for DineroCooldownHolder, one instance per withdraw request.
contract WithdrawRequestHolder { address public immutable manager; constructor(address m) { manager = m; } }
