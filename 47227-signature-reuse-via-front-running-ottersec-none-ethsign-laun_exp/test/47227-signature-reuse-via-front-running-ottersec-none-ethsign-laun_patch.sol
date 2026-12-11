// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NFTSimpleAuction._checkAndSaveWL
// rebuilds the signed digest as keccak256(abi.encode(msg.sender, approvedPurchaseAmount, code))
// and spends the code, as EthSign's deployed NFTSimpleAuction does with
// getMessageHash(..., code, _msgSender()). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/47227-signature-reuse-via-front-running-ottersec-none-ethsign-laun.sol";

// Patch verification for finding 47227 (whitelist signature not bound to the buyer).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/47227-signature-reuse-via-front-running-ottersec-none-ethsign-laun_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding47227PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant INTENDED = 0x2222222222222222222222222222222222222222;
    address internal constant SIGNER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    bytes32 internal constant CODE = 0x000000000000000000000000000000000000000000000000000000000000c0de;
    // keccak256(abi.encode(INTENDED, 5, CODE)), the digest the signer signed.
    bytes32 internal constant DIGEST = 0xe0433f4d0100ea6f8016fc3fbad4cfaa4cce1df26cf633197ccc8991b4293936;
    bytes internal constant SIG =
        hex"b27d30dd672db1afd121bd93989fc51b835a4ba235354c35be3cbdc6324ff2b9610380b492ae804c2e50eaae4c084ad946e318d9abccc9effeac785ed8230bfd1b";

    /// Same attack, patched auction: the digest rebuilt with the exploit as caller does not
    /// recover to the whitelist signer, so purchase() reverts and nothing is minted. The
    /// intended buyer can still use the signature afterwards.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(NFTSimpleAuction.InvalidSignature.selector);
        e.run();

        // The whole run is rolled back: no NFT minted, no code consumed.
        assertEq(e.attackerMinted(), 0, "attacker minted nothing");
        assertEq(e.intendedMinted(), 0, "nothing recorded");
        assertEq(address(e.auction()), address(0), "no auction state left behind");

        // The same calldata from any other caller is rejected on a live patched auction too,
        // and the buyer the signer named still gets the 5 NFTs.
        MockToken wl = new MockToken();
        NFTSimpleAuction auction = new NFTSimpleAuction(SIGNER, wl);
        vm.prank(ATTACKER);
        vm.expectRevert(NFTSimpleAuction.InvalidSignature.selector);
        auction.purchase(5, abi.encode(uint256(5), DIGEST, SIG));
        assertEq(wl.balanceOf(ATTACKER), 0, "attacker holds no WLNFT");

        vm.prank(INTENDED);
        auction.purchase(5, abi.encode(uint256(5), CODE, SIG));
        assertEq(wl.balanceOf(INTENDED), 5, "intended buyer minted the 5 NFTs");
        assertEq(wl.balanceOf(ATTACKER), 0, "attacker still holds nothing");
    }

    /// A front-runner who copies the buyer's exact extraData (amount, code, signature) from
    /// the mempool is rejected as well: the contract rebuilds the digest with msg.sender.
    function test_patched_frontRunWithBuyersCalldataReverts() public {
        MockToken wl = new MockToken();
        NFTSimpleAuction auction = new NFTSimpleAuction(SIGNER, wl);
        bytes memory buyersExtra = abi.encode(uint256(5), CODE, SIG);

        vm.prank(ATTACKER);
        vm.expectRevert(NFTSimpleAuction.InvalidSignature.selector);
        auction.purchase(5, buyersExtra);

        assertFalse(auction._usedCodes(CODE), "code not consumed by the front-runner");
        assertEq(wl.totalSupply(), 0, "nothing minted");

        vm.prank(INTENDED);
        assertEq(auction.purchase(5, buyersExtra), 5, "buyer's own tx still succeeds");
        assertEq(wl.balanceOf(INTENDED), 5, "buyer holds 5");
    }

    /// The whitelist still works for honest buyers: the signed amount is minted, the code is
    /// spent once, and a replay or a wrong amount is rejected.
    function test_patched_whitelistPurchaseStillWorks() public {
        MockToken wl = new MockToken();
        NFTSimpleAuction auction = new NFTSimpleAuction(SIGNER, wl);
        bytes memory extra = abi.encode(uint256(5), CODE, SIG);

        vm.prank(INTENDED);
        vm.expectRevert(bytes("InvalidPurchaseAmount"));
        auction.purchase(4, extra);

        vm.prank(INTENDED);
        assertEq(auction.purchase(5, extra), 5, "purchase returns the amount");
        assertEq(wl.balanceOf(INTENDED), 5, "5 WLNFT minted to the buyer");
        assertEq(auction.minted(INTENDED), 5, "minted counter");
        assertTrue(auction._usedCodes(CODE), "code spent");

        vm.prank(INTENDED);
        vm.expectRevert(NFTSimpleAuction.InvalidCode.selector);
        auction.purchase(5, extra);
        assertEq(wl.balanceOf(INTENDED), 5, "no second mint");
    }
}
