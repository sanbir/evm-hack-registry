// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Core starts with
// operatorFlag = true, so rebalance always runs the operator check, the
// "keep the operator flag up" part of Cantina's recommendation. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the.sol";

/// An honest rebalance callback: it receives the position NFTs and hands back
/// the same ids, which the core then pulls back.
contract HonestCallback is ICallback {
    PositionNFT public nft;
    address public core;
    uint256[] public tokenIds;

    constructor(PositionNFT nft_, address core_, uint256[] memory tokenIds_) {
        nft = nft_;
        core = core_;
        tokenIds = tokenIds_;
    }

    function onRebalance(uint256[] calldata ids) external view returns (uint256[] memory out) {
        require(msg.sender == core, "core");
        out = new uint256[](ids.length);
        for (uint256 i = 0; i < ids.length; i++) {
            out[i] = tokenIds[i];
        }
    }
}

// Patch verification for finding 40578 (Mellow Core.rebalance with operatorFlag == false).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40578PatchTest is Test {
    uint256 constant ISOPERATOR_SLOT = 2; // Core: nft+operatorFlag (0), permissionlessRebalances (1), isOperator (2)

    /// Same attack, patched Core: rebalance runs the operator check, the attacker is not an
    /// operator, so the whole run reverts and the victim keeps NFT 1 and its 1000 USDC.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Core core = e.core();
        PositionNFT nft = e.nft();
        USDC usdc = e.usdc();
        assertTrue(core.operatorFlag(), "operator flag is up");

        vm.expectRevert(bytes("operator"));
        e.run();

        assertEq(core.tokenOf(0), 1, "victim position still points at NFT 1");
        assertEq(core.tokenOf(1), 2, "attacker position still points at NFT 2");
        assertEq(nft.ownerOf(1), address(core), "core still custodies the victim NFT");
        assertEq(usdc.balanceOf(address(nft)), 1000 ether, "1000 USDC still backs NFT 1");
        assertEq(usdc.balanceOf(address(e)), 0, "attacker redeemed nothing");
        assertEq(core.permissionlessRebalances(), 0, "no rebalance happened");
    }

    /// The patched Core still works: an operator rebalances both positions through an
    /// honest callback, and each owner can then withdraw and redeem their own NFT.
    function test_patched_operatorRebalanceAndWithdrawStillWork() public {
        USDC usdc = new USDC();
        PositionNFT nft = new PositionNFT(usdc);
        Core core = new Core(nft);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address operator = address(0x0BE7A70B);
        nft.mint(address(core), 1, 1000, 1000 ether);
        nft.mint(address(core), 2, 5, 5 ether);
        core.add(alice, 1, 1000);
        core.add(bob, 2, 5);

        // The reduction has no operator setter: grant the role directly in storage.
        vm.store(address(core), keccak256(abi.encode(operator, ISOPERATOR_SLOT)), bytes32(uint256(1)));
        assertTrue(core.isOperator(operator), "operator granted");

        uint256[] memory ids = new uint256[](2);
        ids[0] = 0;
        ids[1] = 1;
        uint256[] memory tokenIds = new uint256[](2);
        tokenIds[0] = 1;
        tokenIds[1] = 2;
        HonestCallback cb = new HonestCallback(nft, address(core), tokenIds);

        // A non-operator still cannot rebalance.
        vm.prank(bob);
        vm.expectRevert(bytes("operator"));
        core.rebalance(ids, address(cb));

        vm.prank(operator);
        core.rebalance(ids, address(cb));
        assertEq(core.permissionlessRebalances(), 1, "rebalance ran");
        assertEq(core.tokenOf(0), 1, "alice keeps NFT 1");
        assertEq(core.tokenOf(1), 2, "bob keeps NFT 2");
        assertEq(nft.ownerOf(1), address(core), "NFT 1 back in the core");
        assertEq(nft.ownerOf(2), address(core), "NFT 2 back in the core");

        vm.prank(alice);
        core.withdraw(0, alice);
        vm.prank(alice);
        nft.redeem(1);
        assertEq(usdc.balanceOf(alice), 1000 ether, "alice redeems her 1000 USDC");

        vm.prank(bob);
        core.withdraw(1, bob);
        vm.prank(bob);
        nft.redeem(2);
        assertEq(usdc.balanceOf(bob), 5 ether, "bob redeems his 5 USDC");
        assertEq(usdc.balanceOf(address(nft)), 0, "custody paid out to the owners");
    }
}
