// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract OUSD {
    mapping(address => uint256) public balanceOf;
    mapping(address => bool) public nonRebasing;
    uint256 public totalSupply;
    uint256 public nonRebasingSupply; // FIX: total of the fixed (opted-out) balances, as in OUSD

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
        if (nonRebasing[to]) nonRebasingSupply += amount; // FIX: minting to an opted-out account grows the fixed total
    }

    function rebaseOptOut() external {
        require(!nonRebasing[msg.sender], "Account has not opted in"); // FIX: count each balance once
        nonRebasing[msg.sender] = true;
        nonRebasingSupply += balanceOf[msg.sender]; // FIX: the opted-out balance is now fixed
    }

    function changeSupply(uint256 newSupply) external {
        // FIX: only the rebasing part (newSupply - nonRebasingSupply) can be rescaled, so the
        // supply can never be set below the fixed balances of opted-out accounts.
        require(newSupply >= nonRebasingSupply, "Supply below non-rebasing balances");
        totalSupply = newSupply;
    }
}

contract Exploit {
    event Proof(uint256 userBalance, uint256 supply);
    function run() external {
        OUSD token = new OUSD();
        token.mint(address(this), 100);
        token.rebaseOptOut();
        token.changeSupply(1);
        emit Proof(token.balanceOf(address(this)), token.totalSupply());
        require(token.balanceOf(address(this)) > token.totalSupply(), "supply invariant held");
    }
}
