// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract Strategy {
    uint256 public baseBalance;
    uint256 public totalSupply;
    mapping(address => uint256) public strategyBalance;
    function seed(uint256 amount) external { baseBalance += amount; }
    function _init(address to) internal {
        require(totalSupply == 0 && baseBalance > 0, "already started");
        // FIX: internal, and the first mint goes to the recipient governance names, never to the caller.
        strategyBalance[to] = baseBalance;
        totalSupply = baseBalance;
    }
}

contract Exploit {
    event Proof(uint256 stolenStrategyTokens, uint256 strategySupply);
    function run() external {
        Strategy strategy = new Strategy();
        strategy.seed(100); // honest LP transferred funds before using the router
        IStrategyV1(address(strategy)).startPool(); // attacker front-runs the intended caller
        emit Proof(strategy.strategyBalance(address(this)), strategy.totalSupply());
        require(strategy.strategyBalance(address(this)) == 100, "front-run did not capture mint");
    }
}

// The pre-fix public entry point. The attacker keeps sending the same calldata
// (startPool()) as in the vulnerable run; the patched Strategy no longer exposes it.
interface IStrategyV1 {
    function startPool() external;
}
