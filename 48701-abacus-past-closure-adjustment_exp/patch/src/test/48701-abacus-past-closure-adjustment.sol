// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// AuditVault 48701: Abacus past-closure adjustment bypass. Reduced local model preserves the reported state transition.

contract Vulnerable {
    // Model of the Vault: every NFT closure gets a closure number and the epoch it happened in. The trader (the deployer) holds a position
    // for epochs startEpoch..unlockEpoch and must adjust once for each closure after its purchase (adjustmentsDue) before it can sell;
    // adjusting an in-range closure applies its loss (internalAdjustment). adjustment counts the trader's adjustments since the purchase.
    mapping(uint256 => bool) public closed; uint256 public adjustment; uint256 public currentEpoch; uint256 public closures; uint256 public closuresAtPurchase;
    mapping(uint256 => uint256) public epochOfClosure; mapping(uint256 => uint256) public lossOfClosure; address public trader; uint256 public startEpoch; uint256 public unlockEpoch; uint256 public value;
    constructor() { currentEpoch = 3; _close(9, 10); currentEpoch = 6; trader = msg.sender; startEpoch = 6; unlockEpoch = 10; value = 100; closuresAtPurchase = closures; currentEpoch = 7; } // report PoC: closure #1 in epoch 3, the trader buys epochs 6..10 in epoch 6 (adjustmentsMade = adjustmentsRequired), now epoch 7
    function close(uint256 id) external { _close(id, 10); } // NFT id closes in the current epoch at a loss of 10
    function _close(uint256 id, uint256 loss) internal { closed[id] = true; closures++; epochOfClosure[closures] = currentEpoch; lossOfClosure[closures] = loss; }
    function adjustTicketInfo(uint256 closure) external {
        require(closure >= 1 && closure <= closures, "no such closure"); uint256 epoch = epochOfClosure[closure];
        require(epoch >= startEpoch, "past closure"); // FIX: a closure before the position started was settled at purchase; it can no longer stand in for a closure the trader owes
        adjustment++;
        if (epoch > unlockEpoch) return; // closed after the position ended: counts, no loss
        value -= lossOfClosure[closure]; // internalAdjustment
    }
    function adjustmentsDue() public view returns (uint256) { return closures - closuresAtPurchase; }
    function sell() external returns (uint256 v) { require(msg.sender == trader, "not trader"); require(adjustment == adjustmentsDue(), "adjust first"); v = value; value = 0; }
}

contract Exploit {
    Vulnerable public bug;
    bool public success;

    constructor() {
        bug = new Vulnerable();
    }

    function attack() external {
        bug.close(1); bug.adjustTicketInfo(1); success = bug.adjustment() == 1;
    }
}


