// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FSDVesting.claimVestedTokens
// releases fairSideConviction when amount == totalClaimed, as WatchPug recommended in
// Code4rena H-03. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs. FSDVestingFixed is left unchanged.
import "../patch/src/test/42326-h-03-beneficiary-cant-get-fairsideconviction-nft-unless-they.sol";

// Patch verification for finding 42326 (conviction NFT released only when this claim
// equals the original vest). The control (the NFT stays on the original code) is the
// PoC's own test, test/42326-h-03-beneficiary-cant-get-fairsideconviction-nft-unless-they_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding42326PatchTest is Test {
    /// Same Exploit, patched vest: the remainder claim releases NFT 1, so run()'s
    /// check that the NFT stayed on the contract reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Conviction nft = e.nft();
        MockFSD fsd = e.fsd();
        FSDVesting vesting = e.vesting();

        vm.expectRevert(bytes("nft left the contract"));
        e.run();

        // Rolled back to the constructor: 400 FSD already with the beneficiary, 600
        // still on the vest, NFT 1 not escrowed, totalClaimed still 400.
        assertEq(vesting.totalClaimed(), 400 ether, "claim rolled back");
        assertEq(fsd.balanceOf(address(e)), 400 ether, "beneficiary still holds the prior 400");
        assertEq(fsd.balanceOf(address(vesting)), 600 ether, "vest still holds the remainder");
        assertEq(nft.ownerOf(1), address(0), "NFT 1 was never left escrowed");
        assertEq(nft.balanceOf(address(vesting)), 0, "vest holds no NFT after rollback");
        assertEq(nft.balanceOf(address(e)), 0, "beneficiary holds no NFT after rollback");

        // Same remainder claim without the PoC's stuck-NFT requires: NFT 1 goes to
        // the beneficiary and the vest is empty of NFTs.
        nft.escrow(address(vesting));
        vm.prank(address(e));
        vesting.claimVestedTokens();

        assertEq(nft.ownerOf(1), address(e), "beneficiary owns NFT 1");
        assertEq(nft.balanceOf(address(e)), 1, "beneficiary holds 1 NFT");
        assertEq(nft.balanceOf(address(vesting)), 0, "vest no longer holds the NFT");
        assertEq(fsd.balanceOf(address(e)), 1000 ether, "same 1000 FSD paid");
        assertEq(vesting.totalClaimed(), 1000 ether, "vest fully claimed");

        console2.log("beneficiary nft", nft.balanceOf(address(e)));
        console2.log("vesting nft", nft.balanceOf(address(vesting)));
        console2.log("beneficiary fsd", fsd.balanceOf(address(e)));
        console2.log("total claimed", vesting.totalClaimed());
    }

    /// An honest beneficiary who already claimed 400 of a fully vested 1000 FSD
    /// schedule claims the remaining 600 and receives the conviction NFT.
    function test_patched_remainderClaimMintsNftToBeneficiary() public {
        MockFSD fsd = new MockFSD();
        Conviction nft = new Conviction();
        fsd.setNft(nft);
        FSDVesting vesting = new FSDVesting(fsd, nft);
        fsd.mint(address(vesting), vesting.AMOUNT() - vesting.PRIOR());
        fsd.mint(address(this), vesting.PRIOR());
        nft.escrow(address(vesting));

        assertEq(vesting.calculateVestingClaim(), 600 ether, "fully vested remainder");
        vesting.claimVestedTokens();

        assertEq(nft.ownerOf(1), address(this), "NFT minted to the beneficiary");
        assertEq(nft.balanceOf(address(this)), 1, "beneficiary holds 1 NFT");
        assertEq(nft.balanceOf(address(vesting)), 0, "vesting no longer holds the NFT");
        assertEq(fsd.balanceOf(address(this)), 1000 ether, "full 1000 FSD paid");
        assertEq(vesting.totalClaimed(), 1000 ether, "full claim");

        vm.expectRevert(bytes("FSDVesting::claimVestedTokens: Zero claimable tokens"));
        vesting.claimVestedTokens();
    }

    /// Only the beneficiary can claim. A stranger's call reverts and the NFT stays
    /// on the vest until the beneficiary claims.
    function test_patched_onlyBeneficiaryCanClaim() public {
        MockFSD fsd = new MockFSD();
        Conviction nft = new Conviction();
        fsd.setNft(nft);
        FSDVesting vesting = new FSDVesting(fsd, nft);
        fsd.mint(address(vesting), vesting.AMOUNT() - vesting.PRIOR());
        nft.escrow(address(vesting));

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("FSDVesting::onlyBeneficiary"));
        vesting.claimVestedTokens();

        assertEq(nft.ownerOf(1), address(vesting), "NFT still on the vest");
        assertEq(vesting.totalClaimed(), 400 ether, "nothing claimed");
        assertEq(fsd.balanceOf(address(vesting)), 600 ether, "remainder still escrowed");
    }
}
