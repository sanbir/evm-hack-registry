// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RivusTAO.rebase burns
// totalShares * apr / (100 + apr) instead of totalShares * apr / 100, as Pashov's C-02
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/34138-c-02-function-rebase-apply-wrong-apr-in-rivustao-pashov-audi.sol";

// Patch verification for finding 34138 (RivusTAO.rebase applies the wrong APR).
// The control (the early holder is overpaid on the original code) is the PoC's own test,
// test/34138-c-02-function-rebase-apply-wrong-apr-in-rivustao-pashov-audi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding34138PatchTest is Test {
    address internal constant OTHER = 0x2222222222222222222222222222222222222222;

    /// Same run, patched rebase: 20 shares are burned, not 24, so the run's check that
    /// it saw the 24-share burn reverts with "burn" and nothing is overpaid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RivusTAO tao = e.tao();
        ShareToken token = e.token();

        vm.expectRevert(bytes("burn"));
        e.run();

        // The run was rolled back: no tokens left the reserve, both holders keep 60 shares.
        assertEq(token.balanceOf(address(e)), 0, "early holder got nothing extra");
        assertEq(token.balanceOf(address(tao)), 120 ether, "reserve intact");
        assertEq(tao.totalShares(), 120 ether, "no shares burned");
        assertEq(tao.shares(address(e)), 60 ether, "early holder shares");
        assertEq(tao.shares(OTHER), 60 ether, "other holder shares");

        // The same steps, outside the exploit's assertions: the early holder is paid the
        // fair 20% price and the other holder's backing stays at 48.
        tao.rebase(20);
        assertEq(tao.lastBurn(), 20 ether, "burn is 120 * 20 / 120");
        uint256 out = tao.withdraw(address(e));
        assertEq(out, 72 ether, "60 shares at price 1.20");
        assertEq(token.balanceOf(address(e)), 72 ether, "paid 72, not 75");
        assertEq(tao.totalTokens(), 48 ether, "other holder backed by 48, not 45");
        console2.log("patched payout (wei)", out);
        console2.log("left for other (wei)", tao.totalTokens());
    }

    /// The patched rebase raises the token-per-share price by exactly apr percent and
    /// matches the PoC's reference rebaseFixed for several APRs.
    function test_patched_rebaseRaisesPriceByApr() public {
        uint256[5] memory aprs = [uint256(0), 20, 25, 50, 100];
        for (uint256 i; i < aprs.length; i++) {
            ShareToken t = new ShareToken();
            RivusTAO patched = new RivusTAO(t);
            RivusTAO refTao = new RivusTAO(t);

            patched.rebase(aprs[i]);
            refTao.rebaseFixed(aprs[i]);
            assertEq(patched.totalShares(), refTao.totalShares(), "same as rebaseFixed");
            assertEq(patched.lastBurn(), refTao.lastBurn(), "same burn");

            // price after = 120 / totalShares, which must equal 1 + apr/100 (1e18 scale)
            uint256 price = patched.totalTokens() * 1e18 / patched.totalShares();
            assertEq(price, 1e18 + aprs[i] * 1e16, "price rises by apr percent");
        }

        // apr 0 burns nothing; apr 100 doubles the price by burning half the shares.
        ShareToken t2 = new ShareToken();
        RivusTAO r = new RivusTAO(t2);
        r.rebase(100);
        assertEq(r.lastBurn(), 60 ether, "half burned");
        assertEq(r.totalTokens() * 1e18 / r.totalShares(), 2e18, "price doubled");
    }
}
