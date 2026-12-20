// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pod._getSwapAmt sorts
// _t0 and _t1 by address before reading getReserves(), as Peapods shipped in
// commit 61c8762. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/52752-h-7-incorrect-reserve-mapping-leads-to-fault-swap-sherlock-p.sol";

// Patch verification for finding 52752 (incorrect reserve mapping in _getSwapAmt).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52752-h-7-incorrect-reserve-mapping-leads-to-fault-swap-sherlock-p_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52752PatchTest is Test {
    uint256 internal constant FULL = 1000 ether;
    uint256 internal constant FAIR = 90634800368085047639;
    uint256 internal constant BUGGY = 500626001745396739492;

    /// Same attack, patched Pod: _getSwapAmt sorts the tokens, so the zap uses the
    /// 10-token high reserve. compound() then fails its excess-dump check and the
    /// pair never receives the oversized sell.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token high = e.high();
        Token low = e.low();
        Pair pair = e.pair();
        Pod pod = e.pod();

        assertEq(high.balanceOf(address(pod)), FULL, "setup: pod holds 1000 high");
        assertEq(high.balanceOf(address(pair)), 10 ether, "setup: pair holds 10 high");
        assertEq(low.balanceOf(address(pair)), 1_000_000 ether, "setup: pair holds 1e6 low");

        vm.expectRevert(bytes("no excess dump"));
        e.run();

        // The run was rolled back: no tokens left the pod, the pair is unchanged.
        assertEq(high.balanceOf(address(pod)), FULL, "pod still holds 1000 high");
        assertEq(high.balanceOf(address(pair)), 10 ether, "pair still holds 10 high");
        assertEq(low.balanceOf(address(pair)), 1_000_000 ether, "pair still holds 1e6 low");
        assertEq(pod.buggyAmt(), 0, "buggyAmt unset after revert");
        assertEq(pod.fairAmt(), 0, "fairAmt unset after revert");
        console2.log("pod high after blocked run", high.balanceOf(address(pod)));
        console2.log("pair high after blocked run", high.balanceOf(address(pair)));
    }

    /// Honest sizing still works in both argument orders, and a fair high-in swap
    /// against the pair still returns the constant-product output.
    function test_patched_sortedSwapAmtAndHonestSwapStillWork() public {
        Token a = new Token("A");
        Token b = new Token("B");
        Token low;
        Token high;
        if (address(a) < address(b)) {
            low = a;
            high = b;
        } else {
            low = b;
            high = a;
        }
        require(address(high) > address(low), "order");

        Pair pair = new Pair(low, high);
        Pod pod = new Pod(low, high, pair, FULL);
        low.mint(address(pair), 1_000_000 ether);
        high.mint(address(pair), 10 ether);
        pair.sync(1_000_000 ether, 10 ether);
        high.mint(address(pod), FULL);

        uint256 unsortedHigh = pod._getSwapAmt(address(high), address(low), address(high), FULL);
        uint256 sortedHigh = pod._getSwapAmt(address(low), address(high), address(high), FULL);
        uint256 fair = pod.fairSwapAmt();
        assertEq(unsortedHigh, FAIR, "high-as-_t0 now sizes the fair zap");
        assertEq(sortedHigh, FAIR, "already-sorted args still size the fair zap");
        assertEq(fair, FAIR, "fairSwapAmt");
        assertTrue(unsortedHigh != BUGGY, "no longer the unsorted 500.63 dump");

        uint256 lowAmt = pod._getSwapAmt(address(high), address(low), address(low), FULL);
        uint256 expectLow = _zap(1_000_000 ether, FULL);
        assertEq(lowAmt, expectLow, "low-token swap uses the 1e6 reserve");
        assertTrue(lowAmt != FAIR, "low and high zaps differ");

        // Honest flow: sell the fair high amount into the pair.
        high.mint(address(this), FAIR);
        require(high.transfer(address(pair), FAIR), "push fair");
        uint256 lowBefore = low.balanceOf(address(this));
        pair.swapHighIn(FAIR, address(this));
        uint256 lowOut = low.balanceOf(address(this)) - lowBefore;
        uint256 expectOut = 1_000_000 ether * FAIR * 997 / (10 ether * 1000 + FAIR * 997);
        assertEq(lowOut, expectOut, "constant-product out");
        assertEq(high.balanceOf(address(pair)), 10 ether + FAIR, "pair received the fair sell");
        assertEq(high.balanceOf(address(pod)), FULL, "pod inventory untouched");
        console2.log("patched high zap", unsortedHigh);
        console2.log("honest low out", lowOut);
    }

    function _sqrt(uint256 n) internal pure returns (uint256 x) {
        if (n == 0) return 0;
        x = n;
        uint256 y = (x + 1) / 2;
        while (y < x) {
            x = y;
            y = (x + n / x) / 2;
        }
    }

    function _zap(uint256 r, uint256 fullAmt) internal pure returns (uint256) {
        return (_sqrt(r * (fullAmt * 3988000 + r * 3988009)) - (r * 1997)) / 1994;
    }
}
