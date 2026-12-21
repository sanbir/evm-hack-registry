// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultEscrow.deposit
// transfers to assetSystemAddr() (token index 200 -> 0x2000...00C8), the recipient
// Blueberry shipped in commit 75f880ff. Everything else is byte-for-byte the
// vulnerable file, including VaultEscrowFixed, the Exploit, and the run it performs.
import "../patch/src/test/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and.sol";

// Patch verification for finding 61456 (deposit sends USDC to the legacy Hyperliquid bridge).
// The control (1000 USDC lands on 0x2222...2222 on the original code) is the PoC's own test,
// test/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61456PatchTest is Test {
    address constant LEGACY = 0x2222222222222222222222222222222222222222;
    address constant CORE = 0x20000000000000000000000000000000000000C8;

    /// Same run, patched escrow: deposit credits the token-index system address,
    /// so the PoC's require that the legacy bridge holds N reverts and the mint
    /// is rolled back. The legacy address never receives the 1000 USDC.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        VaultEscrow escrow = e.escrow();

        assertEq(escrow.assetSystemAddr(), CORE, "setup: index 200 encodes 0x2000...00c8");
        assertEq(token.balanceOf(address(escrow)), 0, "setup: escrow empty");
        assertEq(token.balanceOf(LEGACY), 0, "setup: legacy empty");
        assertEq(token.balanceOf(CORE), 0, "setup: core empty");

        vm.expectRevert(bytes("legacy did not receive N"));
        e.run();

        assertEq(token.balanceOf(LEGACY), 0, "legacy bridge received nothing");
        assertEq(token.balanceOf(CORE), 0, "core address empty after the reverted run");
        assertEq(token.balanceOf(address(escrow)), 0, "mint rolled back with the revert");
    }

    /// Honest deposit still moves the escrow's tokens, now to the token-index
    /// system address. The legacy bridge stays at 0 and the escrow is emptied.
    function test_patched_depositSendsToTokenSystemAddress() public {
        Token token = new Token("USD Coin", "USDC", 6);
        VaultEscrow escrow = new VaultEscrow(token);
        assertEq(escrow.assetSystemAddr(), CORE, "index 200 encodes 0x2000...00c8");
        assertEq(escrow.TOKEN_INDEX(), 200, "synthetic escrow is token index 200");
        token.mint(address(escrow), 1_000_000_000);
        escrow.deposit(1_000_000_000);

        assertEq(token.balanceOf(CORE), 1_000_000_000, "deposit sends N to the core address");
        assertEq(token.balanceOf(LEGACY), 0, "legacy bridge receives nothing");
        assertEq(token.balanceOf(address(escrow)), 0, "escrow is empty");
    }
}
