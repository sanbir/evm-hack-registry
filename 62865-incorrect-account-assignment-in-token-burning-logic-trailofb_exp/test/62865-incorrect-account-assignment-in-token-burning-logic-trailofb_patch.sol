// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AuthToken.update's burn
// branch sets debitAccount = from (the holder) instead of to (address(0)), as
// evmauth-core does after the Trail of Bits fix review. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/62865-incorrect-account-assignment-in-token-burning-logic-trailofb.sol";

// Patch verification for finding 62865 (EVMAuth burn debits the zero address).
// The control (the burn reverts and the holder keeps 100 AUTH on the original code) is
// the PoC's own test, test/62865-incorrect-account-assignment-in-token-burning-logic-trailofb_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62865PatchTest is Test {
    /// Same run, patched token: the burn now debits the holder and succeeds, so the
    /// exploit's check that the burn failed reverts and the holder is not left with N.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AuthToken token = e.token();

        vm.expectRevert(bytes("burn reverted"));
        e.run();

        // The same mint and burn, outside the exploit's assertions: the holder is revoked.
        token.mint(address(e), 100 ether);
        vm.prank(address(e));
        token.update(address(e), address(0), 100 ether);
        assertEq(token.balanceOf(address(e)), 0, "holder burned to 0");
        assertEq(token.burned(), 100 ether, "N burned");
        assertEq(token.debitAccount(), address(e), "debited the holder");
        assertEq(token.balanceOf(address(0)), 0, "zero address untouched");
        console2.log("patched: holder balance after burn", token.balanceOf(address(e)));
        console2.log("patched: burned", token.burned());
    }

    /// Mint, transfer and a partial burn still work; a burn larger than the holder's
    /// balance still reverts with "short".
    function test_patched_mintTransferBurnStillWork() public {
        AuthToken token = new AuthToken();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.update(address(0), alice, 100 ether); // mint arm
        assertEq(token.balanceOf(alice), 100 ether, "minted");

        token.update(alice, bob, 30 ether); // transfer arm
        assertEq(token.balanceOf(alice), 70 ether, "alice after transfer");
        assertEq(token.balanceOf(bob), 30 ether, "bob after transfer");

        token.update(alice, address(0), 20 ether); // burn arm
        assertEq(token.balanceOf(alice), 50 ether, "alice after burn");
        assertEq(token.balanceOf(bob), 30 ether, "bob untouched by alice's burn");
        assertEq(token.burned(), 20 ether, "burned");
        assertEq(token.debitAccount(), alice, "debited alice");

        vm.expectRevert(bytes("short"));
        token.update(bob, address(0), 31 ether);
        assertEq(token.balanceOf(bob), 30 ether, "bob unchanged after failed over-burn");
        assertEq(token.burned(), 20 ether, "burned unchanged");
    }
}
