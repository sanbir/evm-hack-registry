// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// AuditVault 62757: Yuzu non-atomic updatePool sandwich. Reduced local model preserves the reported state transition.

contract Vulnerable {
    uint256 public reserve = 100; function donate(uint256 amount) external whenNotPaused { reserve += amount; } function updatePool() external view whenPaused returns (uint256) { return 1000 / reserve; }
    // Fix: the pool update runs only while user operations are paused, so no deposit or redemption can land between the two.
    error EnforcedPause(); error ExpectedPause(); error Unauthorized(); address public immutable admin = msg.sender; bool public paused;
    modifier whenNotPaused() { if (paused) revert EnforcedPause(); _; } modifier whenPaused() { if (!paused) revert ExpectedPause(); _; }
    function pause() external { if (msg.sender != admin) revert Unauthorized(); paused = true; } function unpause() external { if (msg.sender != admin) revert Unauthorized(); paused = false; }
}

contract Exploit {
    Vulnerable public bug;
    bool public success;

    constructor() {
        bug = new Vulnerable();
    }

    function attack() external {
        bug.donate(100); success = bug.updatePool() == 5;
    }
}


