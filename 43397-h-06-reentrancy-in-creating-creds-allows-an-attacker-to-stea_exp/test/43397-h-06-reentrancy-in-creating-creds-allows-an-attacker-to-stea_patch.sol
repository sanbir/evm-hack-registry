// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): buyShareCred and
// sellShareCred are nonReentrant, matching Phi's post-audit _handleTrade guard.
// Everything else is the vulnerable file, including the Exploit and the attack.
import "../patch/src/test/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea.sol";

// Patch verification for finding 43397 (H-06, createCred reentrancy).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43397-h-06-reentrancy-in-creating-creds-allows-an-attacker-to-stea_exp.sol.
//
// Run offline: forge test --offline -vv
contract PhiCredReentrancyPatchTest is Test {
    /// Same attack, patched Cred: the refund callback cannot re-enter buyShareCred,
    /// so the curve is never overwritten and Cred keeps its seeded ETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Cred cred = e.cred();
        uint256 seed = e.SEED();

        vm.deal(address(this), seed + 5 ether);
        cred.seedLiquidity{value: seed}();
        assertEq(address(cred).balance, seed);

        vm.expectRevert(bytes("refund failed"));
        e.run{value: 3 ether}();

        assertEq(address(cred).balance, seed, "Cred keeps seeded ETH");
        assertEq(address(e).balance, 0, "Exploit holds no stolen ETH");
        assertEq(cred.credIdCounter(), 1, "no cred was finalized");
        console.log("cred after blocked attack", address(cred).balance);
        console.log("exploit after blocked attack", address(e).balance);
    }

    /// Honest create / buy / sell still works, including an excess-ETH refund.
    function test_patched_createBuySellStillWork() public {
        Cred cred = new Cred();
        FixedPriceBondingCurve curve = new FixedPriceBondingCurve(0.001 ether);
        cred.addToWhitelist(address(curve));
        cred.seedLiquidity{value: 1 ether}();

        uint256 credId = cred.credIdCounter();
        cred.createCred{value: 0.002 ether}(address(this), address(curve));
        assertEq(cred.credIdCounter(), credId + 1, "counter increments");
        assertEq(cred.credBondingCurve(credId), address(curve), "curve stored");
        assertEq(cred.shareBalance(credId, address(this)), 1, "creator holds 1 share");

        cred.buyShareCred{value: 0.01 ether}(credId, 10);
        assertEq(cred.shareBalance(credId, address(this)), 11, "bought 10 more");

        uint256 beforeSell = address(this).balance;
        cred.sellShareCred(credId, 5);
        assertEq(cred.shareBalance(credId, address(this)), 6, "sold 5 shares");
        assertEq(address(this).balance, beforeSell + 0.005 ether, "sold at curve price");
        console.log("honest shares left", cred.shareBalance(credId, address(this)));
        console.log("honest seller received", address(this).balance - beforeSell);
    }

    receive() external payable {}
}
