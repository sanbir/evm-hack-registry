// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): mint requires
// _to == msg.sender and consumes allowList[collectionId][msg.sender], the
// caller-scoped permit Fantium shipped. mintFixed is unchanged.
import "../patch/src/test/28051-an-intruder-can-block-any-users-mixbytes-none-fantium-markdo.sol";

// Patch verification for finding 28051 (mint clears an unchecked _to permit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/28051-an-intruder-can-block-any-users-mixbytes-none-fantium-markdo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding28051PatchTest is Test {
    uint256 internal constant PRICE = 100000000000000;

    /// Same attack, patched minter: mint(victim, 1) reverts, so the victim's
    /// permit stays true and the attacker receives no NFT.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertTrue(e.minter().allowList(1, address(e.victim())), "setup: victim allowed");
        assertEq(e.nft().balanceOf(address(e)), 0, "setup: attacker has 0");

        vm.deal(address(this), PRICE);
        vm.expectRevert(bytes("to"));
        e.run{value: PRICE}();

        assertTrue(e.minter().allowList(1, address(e.victim())), "victim permit stays true");
        assertFalse(e.minter().allowList(1, address(e)), "attacker still unlisted");
        assertEq(e.nft().balanceOf(address(e)), 0, "attacker nfts");
        assertEq(e.nft().balanceOf(address(e.victim())), 0, "victim nfts");
        console2.log("permit after attack", e.minter().allowList(1, address(e.victim())) ? 1 : 0);
        console2.log("attacker nfts", e.nft().balanceOf(address(e)));

        vm.deal(address(e.victim()), PRICE);
        bool minted = e.victim().tryMint{value: PRICE}(e.minter());
        assertTrue(minted, "victim mint still works");
        assertEq(e.nft().ownerOf(1000001), address(e.victim()), "victim owns 1000001");
        assertEq(e.nft().balanceOf(address(e.victim())), 1, "victim balance");
        assertEq(e.nft().balanceOf(address(e)), 0, "attacker still 0");
        assertFalse(e.minter().allowList(1, address(e.victim())), "victim consumed their own permit");
        console2.log("victim token", uint256(1000001));
        console2.log("victim balance", e.nft().balanceOf(address(e.victim())));
    }

    /// An allow-listed caller mints token 1000001 to themselves and consumes
    /// their own permit. A call that names someone else reverts and leaves that permit.
    function test_patched_allowlistedCallerMints() public {
        FantiumNFT nft = new FantiumNFT();
        FantiumMinterV1 minter = new FantiumMinterV1(nft);
        address fan = address(0xF4A);
        address other = address(0xB0B);
        minter.setAllow(1, fan, true);

        vm.deal(other, PRICE);
        vm.prank(other);
        vm.expectRevert(bytes("to"));
        minter.mint{value: PRICE}(fan, 1);
        assertTrue(minter.allowList(1, fan), "intruder did not clear the permit");
        assertEq(nft.balanceOf(other), 0, "intruder balance");
        assertEq(nft.balanceOf(fan), 0, "fan balance before own mint");

        vm.deal(fan, PRICE);
        vm.prank(fan);
        minter.mint{value: PRICE}(fan, 1);
        assertEq(nft.ownerOf(1000001), fan, "fan owns 1000001");
        assertEq(nft.balanceOf(fan), 1, "fan balance");
        assertFalse(minter.allowList(1, fan), "caller permit consumed");
        console2.log("honest owner token", uint256(1000001));
        console2.log("honest balance", nft.balanceOf(fan));

        vm.deal(fan, PRICE);
        vm.prank(fan);
        vm.expectRevert(bytes("not on allow list"));
        minter.mint{value: PRICE}(fan, 1);
        assertEq(nft.balanceOf(fan), 1, "no second token");
    }
}
