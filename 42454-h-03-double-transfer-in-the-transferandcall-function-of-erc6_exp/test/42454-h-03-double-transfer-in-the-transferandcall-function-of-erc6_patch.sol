// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ERC677.transferAndCall
// moves _value once via _transfer, the fix Behodler shipped in limbo PR #3.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/42454-h-03-double-transfer-in-the-transferandcall-function-of-erc6.sol";

// Patch verification for finding 42454 (ERC677.transferAndCall double-transfers).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42454-h-03-double-transfer-in-the-transferandcall-function-of-erc6_exp.sol.
//
// Run offline: forge test --offline -vv
contract BehodlerDoubleTransferPatchTest is Test {
    /// Same attack, patched Flan: transferAndCall moves 100 FLN once, so the
    /// exploit's check that the sender lost 200 reverts and the debit is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Flan flan = e.flan();
        Receiver receiver = e.receiver();

        vm.expectRevert(bytes("double debit"));
        e.run();

        // The run was rolled back: the Exploit still holds the 1000 FLN minted at deploy.
        assertEq(flan.balanceOf(address(e)), 1000 ether, "sender kept 1000 FLN");
        assertEq(flan.balanceOf(address(receiver)), 0, "receiver got nothing");
        assertEq(e.stolenExtra(), 0, "no extra debit recorded");
    }

    /// Honest transferAndCall still moves _value once and fires the ERC677 callback.
    function test_patched_transferAndCallMovesOnce() public {
        Flan flan = new Flan();
        Receiver r = new Receiver();
        uint256 before = flan.balanceOf(address(this));

        bool ok = flan.transferAndCall(address(r), 100 ether, "hi");
        assertTrue(ok, "transferAndCall returned true");
        assertEq(flan.balanceOf(address(this)), before - 100 ether, "sender lost 100");
        assertEq(flan.balanceOf(address(r)), 100 ether, "receiver gained 100");
        assertEq(r.lastValue(), 100 ether, "callback saw 100");
        assertEq(r.lastFrom(), address(this), "callback saw sender");

        // Plain transfer is unchanged.
        flan.transfer(address(r), 50 ether);
        assertEq(flan.balanceOf(address(this)), before - 150 ether, "plain transfer still once");
        assertEq(flan.balanceOf(address(r)), 150 ether, "receiver total 150");
    }
}
