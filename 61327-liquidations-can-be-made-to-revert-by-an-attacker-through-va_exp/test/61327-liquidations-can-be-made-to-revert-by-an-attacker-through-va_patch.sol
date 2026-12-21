// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): normalizedToFull
// multiplies by the user's ERC-6909 balance of the tokenId, the fix VII Finance
// shipped in commit b7549f2. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va.sol";

// Patch verification for finding 61327 (liquidations revert when an unowned
// tokenId is enabled and normalizedToFull uses totalSupply).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61327-liquidations-can-be-made-to-revert-by-an-attacker-through-va_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61327PatchTest is Test {
    /// Same attack, patched wrapper: the unowned tokenId converts to a zero
    /// transfer, liquidation seizes half of tokenId2, and the debt is cleared.
    /// The PoC's run() still requires the old harm, so that call reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC721WrapperBase wrapper = e.wrapper();
        EVault vault = e.vault();
        AttackerAccount attacker = e.attacker();

        address honest = address(0xB0B);
        wrapper.seedWrap(e.TOKEN_ID_1(), honest, e.SUPPLY());
        wrapper.seedWrap(e.TOKEN_ID_2(), address(attacker), e.SUPPLY());
        attacker.setupAndBorrow(e.TOKEN_ID_2(), e.TOKEN_ID_1(), 50);
        assertEq(vault.debt(address(attacker)), 50, "setup: debt 50");
        assertEq(wrapper.balanceOf(address(attacker), e.TOKEN_ID_1()), 0, "setup: unowned id");

        uint256 yield = vault.liquidate(address(attacker), address(wrapper), 50, 0);
        assertEq(yield, 50, "seized half the collateral value");
        assertEq(vault.debt(address(attacker)), 0, "debt cleared");
        assertEq(wrapper.balanceOf(address(this), e.TOKEN_ID_2()), 50, "liquidator got half of tokenId2");
        assertEq(wrapper.balanceOf(address(attacker), e.TOKEN_ID_2()), 50, "violator keeps the other half");
        assertEq(wrapper.balanceOf(address(this), e.TOKEN_ID_1()), 0, "unowned id transferred 0");
        assertEq(wrapper.balanceOf(honest, e.TOKEN_ID_1()), e.SUPPLY(), "honest holder untouched");

        Exploit e2 = new Exploit();
        vm.expectRevert(bytes("harm: liquidation must revert"));
        e2.run();
    }

    /// Honest wrap, enable, and value-denominated transfer still move a
    /// proportional share of the owned tokenId. Enabling an unowned id is still
    /// allowed and now contributes a zero transfer instead of reverting.
    function test_patched_transferAndEnableStillWork() public {
        ERC721WrapperBase wrapper = new ERC721WrapperBase();
        address honest = address(this);
        address other = address(0xB0B);
        address recipient = address(0xCAFE);

        wrapper.seedWrap(1, honest, 100);
        wrapper.seedWrap(2, other, 100);
        wrapper.enableTokenIdAsCollateral(1);
        wrapper.enableTokenIdAsCollateral(2); // still allowed with balance 0

        assertEq(wrapper.normalizedToFull(honest, 1, 40, 100), 40, "owned id scales by balance");
        assertEq(wrapper.normalizedToFull(honest, 2, 40, 100), 0, "unowned id scales to 0");
        assertEq(wrapper.balanceOf(honest), 100, "unit-of-account value is the owned balance");

        assertTrue(wrapper.transfer(recipient, 40), "transfer succeeds");
        assertEq(wrapper.balanceOf(honest, 1), 60, "honest keeps 60 of tokenId1");
        assertEq(wrapper.balanceOf(recipient, 1), 40, "recipient got 40 of tokenId1");
        assertEq(wrapper.balanceOf(other, 2), 100, "other holder of tokenId2 untouched");
        assertEq(wrapper.balanceOf(recipient, 2), 0, "no tokenId2 moved");
        assertEq(wrapper.balanceOf(honest), 60, "remaining collateral value");
    }
}
