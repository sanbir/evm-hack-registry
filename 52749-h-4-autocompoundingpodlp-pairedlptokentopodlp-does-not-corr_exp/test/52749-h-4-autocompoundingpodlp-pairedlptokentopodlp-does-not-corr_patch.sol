// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AutoCompoundingPodLp
// pairs leftover pTKN with matching paired tokens and adds that LP before swapping
// the unmatched paired remainder, as Sherlock issue 442 recommends. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/52749-h-4-autocompoundingpodlp-pairedlptokentopodlp-does-not-corr.sol";

// Patch verification for finding 52749 (leftover pTKN ignored when sizing the swap).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52749-h-4-autocompoundingpodlp-pairedlptokentopodlp-does-not-corr_exp.sol.
//
// Run offline: cd 52749-h-4-autocompoundingpodlp-pairedlptokentopodlp-does-not-corr_exp && forge test --offline -vv
contract Finding52749PatchTest is Test {
    /// Same Exploit, patched compounder: leftover 10,000 pTKN is paired with the
    /// 10,000 new paired tokens first, so addFailed stays false and run() reverts
    /// on require(addFailed(), "add"). Nothing is left stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AutoCompoundingPodLp compounder = e.compounder();
        ERC20 pod = e.pod();
        ERC20 paired = e.paired();

        vm.expectRevert(bytes("add"));
        e.run();

        // run() rolled back: the constructor never minted the leftover.
        assertEq(pod.balanceOf(address(compounder)), 0, "no leftover after revert");
        assertEq(paired.balanceOf(address(compounder)), 0, "no paired after revert");
        assertEq(compounder.lpOut(), 0, "no lp recorded after revert");

        // Same donation and compound the exploit performs, observed without its
        // require(addFailed) check: LP is minted and both balances clear.
        pod.mint(address(compounder), 10000 ether);
        paired.mint(address(compounder), 10000 ether);
        uint256 lp = compounder.compound(10000 ether);
        assertFalse(compounder.addFailed(), "add succeeded");
        assertEq(lp, 10000 ether, "lp minted");
        assertEq(compounder.lpOut(), 10000 ether, "lpOut");
        assertEq(pod.balanceOf(address(compounder)), 0, "pod clear");
        assertEq(paired.balanceOf(address(compounder)), 0, "paired clear");
    }

    /// Honest compound with no leftover pTKN still swaps and adds LP.
    function test_patched_compoundWithoutLeftoverStillMintsLp() public {
        ERC20 paired = new ERC20("PAIRED");
        ERC20 pod = new ERC20("pTKN");
        DexAdapter dex = new DexAdapter(paired, pod);
        IndexUtils utils = new IndexUtils(pod, paired);
        AutoCompoundingPodLp compounder = new AutoCompoundingPodLp(paired, pod, dex, utils);
        dex.seed(10000 ether, 10000 ether);

        paired.mint(address(compounder), 10000 ether);
        uint256 lp = compounder.compound(10000 ether);

        assertFalse(compounder.addFailed(), "add succeeded");
        assertEq(lp, 2925820234006285946425, "lp from the unmatched swap");
        assertEq(pod.balanceOf(address(compounder)), 0, "pod consumed");
        assertGt(paired.balanceOf(address(compounder)), 0, "paired remainder stays for the next epoch");
        assertEq(compounder.lpOut(), lp, "lpOut");
    }
}
