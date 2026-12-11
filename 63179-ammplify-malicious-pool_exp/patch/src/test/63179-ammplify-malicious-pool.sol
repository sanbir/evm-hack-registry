// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// AuditVault 63179: Ammplify malicious pool address. Reduced local model preserves the reported state transition.

contract Vulnerable {
    address public pool; uint256 public protocolTokens = 1000; UniV3FactoryModel public immutable factory = new UniV3FactoryModel(); function newMaker(address candidate) external { require(factory.isPool(candidate), "UnrecognizedPool"); pool = candidate; protocolTokens = 0; }
}

contract Exploit {
    Vulnerable public bug;
    bool public success;

    constructor() {
        bug = new Vulnerable();
    }

    function attack() external {
        address target = address(0xBEEF); bug.newMaker(target); success = bug.pool() == target && bug.protocolTokens() == 0;
    }
}

// FIX: reduced stand-in for the Uniswap V3 factory that the shipped fix queries. Anyone can create a
// pool; only addresses the factory itself deployed count as pools.
contract UniV3FactoryModel {
    mapping(address => bool) public isPool;

    function createPool() external returns (address pool) {
        pool = address(new UniV3PoolModel());
        isPool[pool] = true;
    }
}

contract UniV3PoolModel {}
