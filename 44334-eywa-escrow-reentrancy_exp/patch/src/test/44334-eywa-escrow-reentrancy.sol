// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// AuditVault 44334: EYWA EscrowManager reentrancy. Reduced local model preserves the reported state transition.
interface IReceiver { function onWithdraw() external; }

contract Vulnerable {
    uint256 public withdrawals; function withdraw(address receiver) external nonReentrant { withdrawals++; if (withdrawals < 3) IReceiver(receiver).onWithdraw(); }

    // FIX: the reentrancy lock EYWA added (OpenZeppelin ReentrancyGuard), appended after existing state.
    error ReentrancyGuardReentrantCall();
    uint256 private _status;

    modifier nonReentrant() {
        if (_status == 1) revert ReentrancyGuardReentrantCall();
        _status = 1;
        _;
        _status = 0;
    }
}

contract Exploit {
    Vulnerable public bug;
    bool public success;

    constructor() {
        bug = new Vulnerable();
    }

    function attack() external {
        bug.withdraw(address(this)); success = bug.withdrawals() == 3;
    }

    function onWithdraw() external {
        if (bug.withdrawals() < 3) bug.withdraw(address(this));
    }
}


