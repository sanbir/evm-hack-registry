// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Redemption.iRedeem keeps
// _B (the remainder) as the pool NFT, withdraws _A (the `_amt` slice) and approves
// _A's stableValueNet, as in STBL commit f6a7fe7. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/66734-stbl-redemption-coreiredeem-burns-the-wrong-split-slice-caus.sol";

// Patch verification for finding 66734 (iRedeem burns the wrong split slice).
// The control (the revert below half the pool and the 20 USST overpayment on the
// original code) is the PoC's own test,
// test/66734-stbl-redemption-coreiredeem-burns-the-wrong-split-slice-caus_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66734PatchTest is Test {
    /// Same run, patched Redemption: the 1 USST redeem no longer reverts, so the
    /// exploit's own check that it must revert fails ("small redeem passed") and the
    /// run is rolled back. The same 1 + 60 redeems on the patched code overpay nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Redemption r = e.redemption();
        ERC20 usst = e.usst();

        vm.expectRevert(bytes("small redeem passed"));
        e.run();

        // Rolled back: nothing left in the redemption contract, nothing burned.
        assertEq(usst.balanceOf(address(r)), 0, "nothing stranded");
        assertEq(r.overpaid(), 0, "no overpay recorded");
        assertEq(usst.totalSupply(), 0, "nothing minted or burned");

        // Replay the exploit's two redeems by hand against the same patched contracts.
        YLD yld = e.yld();
        uint256 id = yld.mint(100 ether);
        r.deposit(id);
        usst.mint(address(this), 61 ether);
        usst.approve(address(r), type(uint256).max);

        r.iRedeem(1 ether); // reverted on the original code
        assertEq(r.lastBurned(), 1 ether, "1 paid, 1 burned");
        assertEq(r.overpaid(), 0, "no overpay on the small redeem");
        assertEq(yld.stableValueNet(r.nftId()), 99 ether, "pool keeps the 99 remainder");

        r.iRedeem(60 ether); // burned 40 and stranded 20 on the original code
        assertEq(r.lastBurned(), 60 ether, "60 paid, 60 burned");
        assertEq(r.overpaid(), 0, "no overpay on the large redeem");
        assertEq(usst.balanceOf(address(r)), 0, "no USST left in Redemption");
        assertEq(yld.stableValueNet(r.nftId()), 39 ether, "pool keeps the 39 remainder");
        assertEq(usst.balanceOf(address(this)), 0, "redeemer paid exactly 61");
        assertEq(usst.totalSupply(), 0, "all 61 USST burned");
        assertEq(usst.allowance(address(r), address(e.issuer())), 0, "allowance used up");
        console2.log("patched stranded USST", usst.balanceOf(address(r)));
    }

    /// Honest redeems of any size below the pool burn exactly what the user pays and
    /// shrink the pool by the same amount.
    function test_patched_redeemBurnsExactlyAmt() public {
        ERC20 usst = new ERC20("USST", 18);
        YLD yld = new YLD();
        Issuer issuer = new Issuer(usst, yld);
        Redemption r = new Redemption(usst, yld, issuer);

        r.deposit(yld.mint(100 ether));
        usst.mint(address(this), 100 ether);
        usst.approve(address(r), type(uint256).max);

        uint256[4] memory amts = [uint256(10 ether), 25 ether, 50 ether, 14 ether];
        uint256 pool = 100 ether;
        for (uint256 i; i < amts.length; ++i) {
            uint256 supplyBefore = usst.totalSupply();
            r.iRedeem(amts[i]);
            pool -= amts[i];
            assertEq(r.lastBurned(), amts[i], "burn == amt");
            assertEq(r.overpaid(), 0, "no overpay");
            assertEq(supplyBefore - usst.totalSupply(), amts[i], "supply drops by amt");
            assertEq(yld.stableValueNet(r.nftId()), pool, "pool shrinks by amt");
            assertEq(usst.balanceOf(address(r)), 0, "nothing stranded");
        }
        assertEq(pool, 1 ether, "1 left in the pool");
        assertEq(usst.balanceOf(address(this)), 1 ether, "redeemer kept the rest");

        // The split's range check still applies: redeeming the whole pool reverts.
        vm.expectRevert(bytes("range"));
        r.iRedeem(1 ether);
    }
}
