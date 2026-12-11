// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DaosLive.finalize() always
// passes the DAO treasury as the swap recipient, the audit's second recommendation.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the run it does.
import {
    DaosLive,
    Exploit,
    SnipeToken,
    SwapRouter,
    Treasury
} from "../patch/src/test/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao.sol";

// Patch verification for finding 57868 (swapped tokens stuck in DaosLive after finalize).
// The control (the tokens get stuck on the original code) is the PoC's own test,
// test/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57868PatchTest is Test {
    /// Same run, patched DaosLive: the 1000 sniped tokens go to the treasury, so the
    /// run's check that they sit on DaosLive reverts and nothing is left on the contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SnipeToken token = e.token();
        DaosLive dao = e.dao();
        Treasury treasury = e.treasury();
        assertFalse(dao.toTreasury(), "setup: same deployment as the audited code (flag off)");

        vm.expectRevert(bytes("N tokens sit on DaosLive"));
        e.run();

        // The same finalize, called directly: the swap output reaches the treasury, not DaosLive.
        uint256 out = dao.finalize();
        assertEq(out, 1000 ether, "swap returned 1000");
        assertEq(token.balanceOf(address(dao)), 0, "nothing stuck on DaosLive");
        assertEq(token.balanceOf(address(treasury)), 1000 ether, "treasury holds the 1000");
        assertEq(treasury.balance(token), 1000 ether, "treasury view agrees");
    }

    /// finalize still works for every deployment: whatever the old flag says, the swap
    /// returns the full amount and the tokens land on the treasury. A second finalize
    /// adds to the treasury balance and still leaves nothing on DaosLive.
    function test_patched_finalizePaysTreasury() public {
        SnipeToken token = new SnipeToken();
        SwapRouter router = new SwapRouter(token);
        Treasury treasury = new Treasury();
        DaosLive daoA = new DaosLive(router, token, treasury, 1000 ether, false);
        DaosLive daoB = new DaosLive(router, token, treasury, 250 ether, true);

        assertEq(daoA.finalize(), 1000 ether, "flag off: swap returned 1000");
        assertEq(token.balanceOf(address(treasury)), 1000 ether, "flag off: treasury holds 1000");
        assertEq(token.balanceOf(address(daoA)), 0, "flag off: contract holds 0");

        assertEq(daoB.finalize(), 250 ether, "flag on: swap returned 250");
        assertEq(token.balanceOf(address(treasury)), 1250 ether, "treasury holds 1250");
        assertEq(token.balanceOf(address(daoB)), 0, "flag on: contract holds 0");
    }
}
