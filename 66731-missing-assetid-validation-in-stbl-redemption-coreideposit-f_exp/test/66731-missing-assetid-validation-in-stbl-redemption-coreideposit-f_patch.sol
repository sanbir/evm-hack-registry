// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RedemptionCore.iDeposit now
// requires the deposited NFT's assetID to equal the pool's AssetID before anything moves,
// on the first deposit as well as later ones. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {Exploit, ValueToken, YLD, Splitter, RedemptionCore, Lp} from
    "../patch/src/test/66731-missing-assetid-validation-in-stbl-redemption-coreideposit-f.sol";

// Patch verification for finding 66731 (missing assetID check on the first iDeposit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66731-missing-assetid-validation-in-stbl-redemption-coreideposit-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66731PatchTest is Test {
    /// Same attack, patched pool: the first deposit of the asset-2 NFT reverts, so the
    /// pool stays empty, nothing is locked, and the honest LP can still deposit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RedemptionCore core = e.core();
        ValueToken valueToken = e.valueToken();
        YLD yld = e.yld();

        vm.expectRevert(bytes("STBL_InvalidAsset"));
        e.run();

        // Nothing entered the pool: no NFT, no value, no poisoned NFTID.
        assertEq(core.NFTID(), 0, "pool not poisoned");
        assertEq(core.totalSupply(), 0, "no shares");
        assertEq(valueToken.balanceOf(address(core)), 0, "nothing locked");
        assertEq(yld.ownerOf(2), address(e), "attacker keeps the foreign NFT");
        assertEq(valueToken.balanceOf(address(e)), 1 ether, "attacker keeps its 1 VAL");

        // The honest LP's asset-1 deposit now goes through and can be redeemed.
        Lp lp = e.lp();
        lp.deposit(core, valueToken, 1);
        assertEq(core.NFTID(), 1, "pool holds the asset-1 NFT");
        assertEq(valueToken.balanceOf(address(core)), 10000 ether, "LP value deposited");
        core.redeem(10000 ether);
        assertEq(valueToken.balanceOf(address(core)), 0, "pool paid out");
        assertEq(valueToken.balanceOf(address(this)), 10000 ether, "redeemed value");
    }

    /// The patched pool still works for its own asset: a first deposit, a merged second
    /// deposit and a redeem, while a foreign NFT is rejected even after the first deposit.
    function test_patched_depositMergeAndRedeemStillWork() public {
        ValueToken valueToken = new ValueToken();
        YLD yld = new YLD();
        Splitter splitter = new Splitter(yld);
        RedemptionCore core = new RedemptionCore(yld, splitter, valueToken, 1);
        yld.mint(address(this), 1, 1, 10000 ether);
        yld.mint(address(this), 3, 1, 500 ether);
        yld.mint(address(this), 2, 2, 1 ether);
        valueToken.mint(address(this), 10501 ether);
        valueToken.approve(address(core), type(uint256).max);

        core.iDeposit(1);
        assertEq(core.NFTID(), 1, "first deposit stored");
        core.iDeposit(3);
        assertEq(core.NFTID(), 1, "second deposit merged");
        assertEq(core.totalSupply(), 10500 ether, "shares for both deposits");

        vm.expectRevert(bytes("STBL_InvalidAsset"));
        core.iDeposit(2);
        assertEq(yld.ownerOf(2), address(this), "foreign NFT not taken");

        core.redeem(10500 ether);
        assertEq(valueToken.balanceOf(address(core)), 0, "pool paid out");
        assertEq(valueToken.balanceOf(address(this)), 10501 ether, "all value back");
    }
}
