// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): lastEthPrice lives in the
// shared Omni data next to cumulativeValue, every CdsChain reads and writes that one
// checkpoint. Everything else is the vulnerable file, including the Exploit and its run().
import "../patch/src/test/45459-h-6-lack-of-lastethprice-sync-between-different-chains-sherl.sol";

// Patch verification for finding 45459 (Autonomint H-6, lastEthPrice not synced across chains).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45459-h-6-lack-of-lastethprice-sync-between-different-chains-sherl_exp.sol.
//
// Run offline: forge test --offline -vv
contract LastEthPriceSyncPatchTest is Test {
    uint256 constant D = 1_000_000_000; // 1000 USDA

    /// Same attack, patched chains: Mode reads the 4000 checkpoint OP wrote, so Dean's
    /// deposit adds nothing and run()'s own "repeated move" check reverts. Nobody is overpaid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usda usda = e.usda();

        vm.expectRevert(bytes("mode repeated the 500 move"));
        e.run();

        // The whole run is rolled back: no overpayment left the treasury.
        assertEq(usda.balanceOf(address(e.alice())), D, "alice still holds her 1000 USDA");
        assertEq(usda.balanceOf(address(e.treasury())), 20_000_000_000, "treasury keeps 20000 USDA");
        assertEq(e.paid(), 0, "nothing paid");
    }

    /// The same deposits, driven step by step: the 3500 -> 4000 move is booked once (on OP),
    /// Mode's deposit adds a zero leg, and Alice is paid her fair 4000 USDA.
    function test_patched_ethMoveBookedOncePaysFairShare() public {
        Exploit e = new Exploit();
        CdsChain op = e.op();
        CdsChain mode = e.mode();
        Omni omni = e.omni();

        e.alice().deposit(op, 3500, D);
        omni.addTotal(D); // Bob, as in run()
        e.cathy().deposit(op, 4000, D);
        uint256 afterOp = omni.cumulativeValue();
        assertEq(afterOp, 300_000_000_000, "OP books the 500 USD move once (3e11)");
        assertEq(omni.lastEthPrice(), 4000, "shared checkpoint moved to 4000");

        e.dean().deposit(mode, 4000, D);
        assertEq(omni.cumulativeValue() - afterOp, 0, "Mode adds no second leg");

        uint256 paid = op.withdraw(address(e.alice()));
        assertEq(paid, 4_000_000_000, "alice paid 4000 USDA");
        assertEq(e.usda().balanceOf(address(e.alice())), 4_000_000_000, "alice holds 4000");
    }

    /// A later move seen first on the other chain is still booked, once: 4000 -> 4500 on Mode.
    function test_patched_laterMoveOnOtherChainStillBooked() public {
        Exploit e = new Exploit();
        Omni omni = e.omni();

        e.alice().deposit(e.op(), 3500, D);
        omni.addTotal(D);
        e.cathy().deposit(e.op(), 4000, D); // +3e11 over a 2000 USDA total
        e.dean().deposit(e.mode(), 4500, D); // +500 USD over a 3000 USDA total = +2e11
        assertEq(omni.cumulativeValue(), 500_000_000_000, "3e11 + 2e11, each move once");
        assertEq(omni.lastEthPrice(), 4500, "checkpoint follows Mode's price");
        assertEq(e.mode().lastEthPrice(), 4500, "Mode's local mirror");
    }

    /// The PoC's own synced control still pays 4000 against the patched code.
    function test_patched_syncedControlStillPays4000() public {
        Exploit e = new Exploit();
        e.runSynced();
        assertEq(e.usda().balanceOf(address(e.alice())), 4_000_000_000, "synced pays 4000");
    }
}
