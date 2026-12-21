// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _buyToken adds the FT
// that market.mint just created to the transient snapshot before measuring the
// shortfall, as TermMaxOrder._buyToken does in the published v1 contract.
// Everything else is the vulnerable file, including Exploit.run and _buyTokenFixed.
import "../patch/src/test/54896-incorrect-ft-reserve-used-in-buytoken-leads-to-incorrect-ft.sol";

// Patch verification for finding 54896 (stale transient FT reserve in _buyToken).
// The control (160 of GT debt on the original code) is the PoC's own test,
// test/54896-incorrect-ft-reserve-used-in-buytoken-leads-to-incorrect-ft_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding54896PatchTest is Test {
    /// Same run, patched router: the shortfall is 60, so the exploit's require that
    /// 160 was issued reverts and the buy is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("issued"));
        e.run();

        assertEq(e.gt().balanceOf(address(e)), 0, "no GT debt");
        assertEq(e.ft().balanceOf(address(e)), 0, "no FT paid out");
        assertEq(e.router().issued(), 0, "nothing issued");
        assertEq(e.router().gtDebt(), 0, "no debt recorded");
        assertEq(e.debt().balanceOf(address(e)), 100 ether, "debt tokens still with the caller");
        console2.log("patched run reverted; GT debt");
        console2.log(e.gt().balanceOf(address(e)));
    }

    /// An honest buy of the same size issues only the post-mint shortfall (60),
    /// pays out 150 FT, and issues nothing when the router already holds the 60.
    function test_patched_buyIssuesThePostMintShortfall() public {
        Exploit e = new Exploit();
        vm.startPrank(address(e));
        e.debt().approve(address(e.router()), 100 ether);
        uint256 netOut = e.router()._buyToken(address(e), address(e), 100 ether, 50 ether, 10 ether);
        vm.stopPrank();

        assertEq(netOut, 150 ether, "net out");
        assertEq(e.ft().balanceOf(address(e)), 150 ether, "FT paid");
        assertEq(e.gt().balanceOf(address(e)), 60 ether, "GT debt is the real shortfall");
        assertEq(e.router().issued(), 60 ether, "issued");
        assertEq(e.router().gtDebt(), 60 ether, "recorded");
        assertEq(e.debt().balanceOf(address(e)), 0, "debt tokens spent");
        assertEq(e.ft().balanceOf(address(e.router())), 10 ether, "router keeps target minus payout");
        console2.log("honest issue");
        console2.log(e.router().issued());

        // 60 FT already on the router covers token-out plus fee. The mint supplies the
        // other 100, the target is 160, and no GT debt is opened.
        Exploit covered = new Exploit();
        covered.ft().mint(address(covered.router()), 60 ether);
        vm.startPrank(address(covered));
        covered.debt().approve(address(covered.router()), 100 ether);
        uint256 netCovered =
            covered.router()._buyToken(address(covered), address(covered), 100 ether, 50 ether, 10 ether);
        vm.stopPrank();
        assertEq(netCovered, 150 ether, "covered net");
        assertEq(covered.ft().balanceOf(address(covered)), 150 ether, "covered payout");
        assertEq(covered.gt().balanceOf(address(covered)), 0, "no extra debt");
        assertEq(covered.router().issued(), 0, "nothing issued");
        assertEq(covered.ft().balanceOf(address(covered.router())), 10 ether, "leftover FT");
    }
}
