// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): mint no longer
// stores a proposer-chosen coreId or datasetId. The constructor admin assigns
// those fields with setCoreAndDataset. The constructor still stores the admin
// argument. The Exploit and the attack it runs are unchanged.
import "../patch/src/test/61825-h-04-public-contributionnftmint-leads-to-cascading-issues-lo.sol";

// Patch verification for finding 61825 (public ContributionNft.mint).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61825-h-04-public-contributionnftmint-leads-to-cascading-issues-lo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61825PatchTest is Test {
    /// Same attack, patched ContributionNft: mint does not store core 9 or the
    /// side datasetId, so the proposer is paid 0 and run() underflows on
    /// excess = paid - 100 ether.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ContributionNft contribution = e.contribution();
        Token token = e.token();
        ServiceNft service = e.service();
        Minter minter = e.minter();

        assertEq(contribution.admin(), address(e), "constructor admin is the deployer");
        assertEq(contribution.adminOnly(), false, "attack path stays public mint");

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "proposer paid 0");
        assertEq(token.balanceOf(address(minter)), 0, "reserve was never funded");
        assertEq(contribution.coreOf(1), 0, "side NFT core not stored");
        assertEq(contribution.coreOf(2), 0, "paying NFT core not stored");
        assertEq(contribution.datasetId(2), 0, "paying NFT dataset not stored");
        assertEq(contribution.ownerOf(1), address(0), "side NFT owner stays unset");
        assertEq(contribution.ownerOf(2), address(0), "paying NFT owner stays unset");
        assertEq(service.getImpact(1), 0, "side impact stays 0");
        assertEq(service.getImpact(2), 0, "proposal impact stays 0");
        assertEq(e.paid(), 0, "run never recorded a payout");
        console2.log("patched proposer balance", token.balanceOf(address(e)));
        console2.log("patched reserve", token.balanceOf(address(minter)));
    }

    /// The constructor-supplied admin can still assign the honest core and get
    /// paid. A proposer who is not the admin cannot write core or dataset.
    function test_patched_adminMintPaysHonestCore() public {
        Token token = new Token();
        Governor dao = new Governor();
        ContributionNft contribution = new ContributionNft(dao, address(this), false);
        ServiceNft service = new ServiceNft(contribution);
        Minter minter = new Minter(token, service, contribution);

        assertEq(contribution.admin(), address(this), "constructor admin is kept");
        assertEq(contribution.adminOnly(), false, "public mint still works");

        address proposer = address(0x1111111111111111111111111111111111111111);
        vm.prank(proposer);
        uint256 stolenId = dao.propose();
        vm.prank(proposer);
        contribution.mint(proposer, 9, stolenId, 0, true, 0);
        assertEq(contribution.coreOf(stolenId), 0, "proposer did not store core 9");
        vm.prank(proposer);
        vm.expectRevert(bytes("Only admin can set core"));
        contribution.setCoreAndDataset(stolenId, 9, 0);
        assertEq(contribution.coreOf(stolenId), 0, "non-admin did not assign core 9");

        uint256 id = dao.propose();
        contribution.mint(address(this), 1, id, 0, true, 0);
        contribution.setCoreAndDataset(id, 1, 0);

        assertEq(contribution.coreOf(id), 1, "admin stored honest core");
        assertEq(contribution.ownerOf(id), address(this), "admin owns the NFT");
        assertTrue(contribution.isModel(id), "mint stored the model flag");
        assertEq(contribution.datasetId(id), 0, "honest mint has no dataset");

        service.mintService(id);
        assertEq(service.getImpact(id), 100 ether, "honest core impact is 100");

        token.mint(address(minter), 20_000 ether);
        minter.mint(id);

        assertEq(token.balanceOf(address(this)), 100 ether, "admin paid 100");
        assertEq(token.balanceOf(address(minter)), 19_900 ether, "reserve kept the rest");
        assertEq(token.balanceOf(proposer), 0, "proposer paid 0");
        console2.log("honest admin paid", token.balanceOf(address(this)));
        console2.log("honest reserve left", token.balanceOf(address(minter)));

        ControlExploit control = new ControlExploit();
        control.run();
        assertTrue(control.attackerMintReverted(), "patched control still blocks the attacker");
        assertEq(control.paid(), 100 ether, "AdminActor still mints the honest core");
        console2.log("patched control paid", control.paid());
    }
}
