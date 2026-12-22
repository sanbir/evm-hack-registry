// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PositionManager.withdraw's
// swap-and-pop now rewrites the moved fungible's 1-based index, the fix Licredity shipped
// in PR#64 (commit ad095fc). Everything else is the vulnerable file, including the
// Exploit and the attack it runs.
import {
    Exploit,
    PositionManager,
    MockToken
} from "../patch/src/test/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl.sol";

// Patch verification for finding 62348 (swap-and-pop without index fix-up).
// The control (the attack corrupts the position on the original code) is the PoC's own
// test, test/62348-swap-and-pop-without-index-fix-up-corrupts-positions-fungibl_exp.sol.
//
// Run offline: forge test --offline -vv
contract SwapAndPopIndexFixupPatchTest is Test {
    /// Same attack, patched PositionManager: removing A now moves C into slot 0 AND sets
    /// index(C) = 1, so the exploit's "C index stale" precondition fails and the whole
    /// run (both removals) is rolled back. The same remove-A-then-remove-C sequence done
    /// directly keeps B in the array with its balance.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PositionManager pm = e.pm();

        vm.expectRevert(bytes("after A: C index stale"));
        e.run();

        // Nothing changed: no position, the Exploit still holds its tokens.
        assertEq(pm.positionCount(), 0, "no position opened");
        assertEq(e.tokenB().balanceOf(address(e)), 1 ether, "B not deposited");

        // Replay the attack's two removals step by step on a position we own.
        MockToken a = new MockToken("A");
        MockToken b = new MockToken("B");
        MockToken c = new MockToken("C");
        PositionManager pm2 = new PositionManager();
        uint256 id = _depositThree(pm2, a, b, c);

        pm2.withdraw(id, address(a), 1 ether); // non-tail removal: C moves to slot 0
        assertEq(pm2.fungiblesLength(id), 2, "after A: len");
        assertEq(pm2.fungibleAt(id, 0), address(c), "after A: [0] = C");
        assertEq(pm2.fungibleIndex(id, address(c)), 1, "after A: index(C) fixed up to 1");
        assertEq(pm2.fungibleBalance(id, address(c)), 1 ether, "after A: C balance kept");
        assertEq(pm2.fungibleIndex(id, address(b)), 2, "after A: index(B) unchanged");

        pm2.withdraw(id, address(c), 1 ether); // the step that ghosted B on the original code
        assertEq(pm2.fungiblesLength(id), 1, "after C: len");
        assertEq(pm2.fungibleAt(id, 0), address(b), "B still enumerated");
        assertEq(pm2.fungibleIndex(id, address(b)), 1, "index(B) fixed up to 1");
        assertEq(pm2.fungibleBalance(id, address(b)), 1 ether, "B balance");
        assertEq(pm2.appraise(id), 1 ether, "appraisal counts B's 1 ether");
    }

    /// Deposits, partial and full withdrawals in any order keep fungibles[] and the
    /// index mapping in sync, and every token comes back to its owner.
    function test_patched_depositWithdrawKeepsArrayAndIndexesInSync() public {
        MockToken a = new MockToken("A");
        MockToken b = new MockToken("B");
        MockToken c = new MockToken("C");
        PositionManager pm = new PositionManager();
        uint256 id = _depositThree(pm, a, b, c);
        assertEq(pm.appraise(id), 3 ether, "start: 3 ether");

        pm.withdraw(id, address(b), 0.4 ether); // partial: no array change
        assertEq(pm.fungiblesLength(id), 3, "partial keeps len");
        assertEq(pm.fungibleIndex(id, address(b)), 2, "partial keeps index");
        assertEq(pm.appraise(id), 2.6 ether, "after partial");

        pm.withdraw(id, address(a), 1 ether); // remove head: C -> slot 0
        _assertInSync(pm, id);
        pm.withdraw(id, address(b), 0.6 ether); // remove tail
        _assertInSync(pm, id);
        assertEq(pm.fungiblesLength(id), 1, "only C left");
        assertEq(pm.appraise(id), 1 ether, "C still counted");

        // Re-deposit A and B after removals, then remove C (head) again.
        a.approve(address(pm), 1 ether);
        b.approve(address(pm), 1 ether);
        pm.deposit(id, address(a), 1 ether);
        pm.deposit(id, address(b), 1 ether);
        pm.withdraw(id, address(c), 1 ether);
        _assertInSync(pm, id);
        assertEq(pm.appraise(id), 2 ether, "A + B counted");

        pm.withdraw(id, address(b), 1 ether);
        pm.withdraw(id, address(a), 1 ether);
        assertEq(pm.fungiblesLength(id), 0, "empty");
        assertEq(pm.appraise(id), 0, "nothing left");
        assertEq(a.balanceOf(address(this)), 1 ether, "A returned");
        assertEq(b.balanceOf(address(this)), 1 ether, "B returned");
        assertEq(c.balanceOf(address(this)), 1 ether, "C returned");
    }

    function _depositThree(PositionManager pm, MockToken a, MockToken b, MockToken c) internal returns (uint256 id) {
        id = pm.open();
        MockToken[3] memory ts = [a, b, c];
        for (uint256 i = 0; i < 3; ++i) {
            ts[i].mint(address(this), 1 ether);
            ts[i].approve(address(pm), 1 ether);
            pm.deposit(id, address(ts[i]), 1 ether);
        }
    }

    /// For every k: fungibleStates[fungibles[k]].index == k + 1 and the balance is non-zero.
    function _assertInSync(PositionManager pm, uint256 id) internal view {
        uint256 len = pm.fungiblesLength(id);
        for (uint256 k = 0; k < len; ++k) {
            address asset = pm.fungibleAt(id, k);
            assertEq(pm.fungibleIndex(id, asset), k + 1, "index matches array slot");
            assertGt(pm.fungibleBalance(id, asset), 0, "listed asset has a balance");
        }
    }
}
