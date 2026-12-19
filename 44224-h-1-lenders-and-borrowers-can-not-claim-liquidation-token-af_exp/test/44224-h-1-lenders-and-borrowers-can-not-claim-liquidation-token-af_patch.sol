// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Receipt.getDataByReceipt
// reads the stored owner instead of calling ownerOf, so a burned receipt still
// returns decimals. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import {Exploit, Aero, Loan, VeVault, Receipt as NFR} from "../patch/src/test/44224-h-1-lenders-and-borrowers-can-not-claim-liquidation-token-af.sol";

// Patch verification for finding 44224 (Debita H-1: claim reverts after the receipt is burned).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44224-h-1-lenders-and-borrowers-can-not-claim-liquidation-token-af_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44224PatchTest is Test {
    /// Same attack, patched Receipt: getDataByReceipt succeeds after the burn, the
    /// lender is paid, and the exploit's require(claimReverted) reverts with "claim".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Aero aero = e.aero();
        Loan loan = e.loan();
        VeVault vault = e.vault();
        NFR nfr = e.receipt();
        address lender = e.lender();

        vm.expectRevert(bytes("claim"));
        e.run();

        // The run was rolled back: constructor state remains, the 100 AERO never left.
        assertEq(aero.balanceOf(address(e)), 100 ether, "proceeds still on exploit");
        assertEq(aero.balanceOf(address(loan)), 0, "loan empty after revert");
        assertEq(aero.balanceOf(lender), 0, "lender unpaid after revert");
        assertEq(nfr.ownerOf(1), address(e), "receipt still live after revert");

        // Replay the same buy / withdraw / claim sequence without the exploit's requires.
        vm.startPrank(address(e));
        aero.approve(address(loan), 100 ether);
        loan.buyAuction();
        vault.withdraw();
        vm.stopPrank();

        (, , , , uint256 burnedDecimals, , , bool burnedOwnerIsManager) = nfr.getDataByReceipt(1);
        assertEq(burnedDecimals, 18, "decimals after burn");
        assertEq(burnedOwnerIsManager, false, "no owner after burn");

        loan.claimCollateralAsLender(0);
        assertEq(aero.balanceOf(lender), 100 ether, "lender paid");
        assertEq(aero.balanceOf(address(loan)), 0, "loan emptied");
        assertTrue(loan.claimed(), "claimed");
        assertEq(vault.attached_NFTID(), 0, "nft withdrawn");
    }

    /// Honest flows still work: getDataByReceipt answers while the receipt exists,
    /// a claim before withdraw pays the lender, and ownerOf still reverts after a burn.
    function test_patched_claimAndReceiptViewsStillWork() public {
        Aero aero = new Aero();
        NFR nfr = new NFR(aero);
        VeVault vault = new VeVault(nfr);
        address lender = address(0xBEEF);
        address holder = address(0xCAFE);
        Loan loan = new Loan(aero, nfr, lender);
        nfr.setVault(address(vault));
        nfr.mint(holder, 1);

        (uint256 liveId, , , , uint256 liveDecimals, , , ) = nfr.getDataByReceipt(1);
        assertEq(liveDecimals, 18, "live decimals");
        assertEq(liveId, 1, "live id");
        assertEq(nfr.ownerOf(1), holder, "live owner");

        aero.mint(holder, 100 ether);
        vm.startPrank(holder);
        aero.approve(address(loan), 100 ether);
        loan.buyAuction();
        vm.stopPrank();
        loan.claimCollateralAsLender(0);
        assertEq(aero.balanceOf(lender), 100 ether, "claim before burn pays");
        assertEq(aero.balanceOf(address(loan)), 0, "loan emptied");
        assertTrue(loan.claimed(), "claimed");

        vm.prank(holder);
        vault.withdraw();
        vm.expectRevert(bytes("ERC721NonexistentToken"));
        nfr.ownerOf(1);

        (, uint256 burnedNft, , , uint256 burnedDecimals, , , bool burnedOwnerIsManager) = nfr.getDataByReceipt(1);
        assertEq(burnedDecimals, 18, "decimals after burn");
        assertEq(burnedOwnerIsManager, false, "manager flag after burn");
        assertEq(burnedNft, 0, "nft detached");
    }
}
