// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FCFSMint now requires
// whitelist[msg.sender], the check Shieldify H-02 recommended. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/44183-h-02-fcfsmint-can-be-called-by-anyone-not-only-by-whiteliste.sol";

// Patch verification for finding 44183 (FCFSMint can be called by anyone, not only
// by whitelisted users). The control (the attack succeeds on the original code) is
// the PoC's own test, test/44183-h-02-fcfsmint-can-be-called-by-anyone-not-only-by-whiteliste_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44183PatchTest is Test {
    uint256 internal constant KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    address internal constant SIGNER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;

    function _sig(address who, uint256 salt) internal pure returns (bytes32 ethHash, bytes memory signature) {
        bytes32 raw = keccak256(abi.encodePacked(who, salt));
        ethHash = Sig.toEthSignedMessageHash(raw);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(KEY, ethHash);
        signature = abi.encodePacked(r, s, v);
    }

    /// Same attack, patched RunaAGI: the unlisted caller is rejected, so no NFT is
    /// minted and the 0.06 ETH payment is not kept.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        (bytes32 ethHash, bytes memory signature) = _sig(address(e), 1);
        vm.deal(address(this), 1 ether);

        vm.expectRevert(bytes("not whitelisted"));
        e.run{value: 0.06 ether}(1, ethHash, signature);

        assertEq(e.nft().whitelist(address(e)), false, "still not whitelisted");
        assertEq(e.nft().balanceOf(address(e)), 0, "no nft");
        assertEq(e.nft().ownerOf(0), address(0), "token 0 unminted");
        assertEq(address(e.nft()).balance, 0, "no payment taken");
        assertEq(e.nft().fcfsMinted(address(e)), 0, "fcfs unused");
        assertEq(e.nft().saleSupplyMinted(), 0, "sale supply unused");
    }

    /// A whitelisted wallet with a valid signer signature can still FCFS-mint and
    /// pays salePrice. The per-wallet limit of 2 still holds.
    function test_patched_whitelistedCallerCanMint() public {
        RunaAGI nft = new RunaAGI(SIGNER);
        address user = address(0xBEEF);
        nft.setWhitelist(user, true);

        (bytes32 ethHash, bytes memory signature) = _sig(user, 1);
        vm.deal(user, 1 ether);
        vm.prank(user);
        nft.FCFSMint{value: 0.06 ether}(1, ethHash, signature);

        assertEq(nft.whitelist(user), true, "listed");
        assertEq(nft.ownerOf(0), user, "minted token 0");
        assertEq(nft.balanceOf(user), 1, "one nft");
        assertEq(address(nft).balance, 0.06 ether, "paid sale price");
        assertEq(nft.fcfsMinted(user), 1, "fcfs counted");
        assertEq(nft.saleSupplyMinted(), 1, "sale supply counted");

        (ethHash, signature) = _sig(user, 2);
        vm.prank(user);
        nft.FCFSMint{value: 0.06 ether}(2, ethHash, signature);
        assertEq(nft.balanceOf(user), 2, "second fcfs mint");
        assertEq(nft.fcfsMinted(user), 2, "limit used");

        (ethHash, signature) = _sig(user, 3);
        vm.prank(user);
        vm.expectRevert(bytes("Limit reached"));
        nft.FCFSMint{value: 0.06 ether}(3, ethHash, signature);
        assertEq(nft.balanceOf(user), 2, "limit still 2");
    }
}
