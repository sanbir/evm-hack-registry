// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AFiBase.applySwapsAndPassiveRebal
// replaces the stored proportions only when strategy == 1 (was strategy >= 1), as Zokyo
// recommended. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/37166-unintended-tokens-proportion-reset-in-applyswapsandpassivere.sol";

// Patch verification for finding 37166 (Aarna, unintended token proportion reset).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/37166-unintended-tokens-proportion-reset-in-applyswapsandpassivere_exp.sol.
//
// Run offline: forge test --offline -vv
contract ProportionResetPatchTest is Test {
    uint256 constant STRATEGY_SLOT = 4; // AFiBase storage: strategy (forge inspect storage-layout)

    /// Same attack, patched vault: strategy 2 no longer overwrites 6000 / 4000. The swap then
    /// targets 1200 token0 and tries to buy 200 from the counterparty, which holds no token0 and
    /// never approved it, so the transferFrom underflows and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AFiBase vault = e.vault();
        Token token0 = e.token0();
        Token token1 = e.token1();

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // No proportion reset, no dump: the vault keeps its 6000 bps target and 1000 token0.
        assertEq(vault.proportion0(), 6000, "token0 proportion still 6000 bps");
        assertEq(vault.uTokenProportions(1), 4000, "token1 proportion still 4000 bps");
        assertEq(token0.balanceOf(address(vault)), 1000 ether, "vault keeps its 1000 token0");
        assertEq(token1.balanceOf(address(vault)), 1000 ether, "vault keeps its 1000 token1");
        assertEq(token0.balanceOf(address(e)), 0, "counterparty received no token0");
        assertEq(vault.sold0(), 0, "nothing sold");
    }

    /// Strategy 2 on the patched vault with an honest counterparty: the stored 6000 / 4000
    /// survives and the swap moves the vault to 1200 token0 (buys 200).
    function test_patched_strategy2KeepsProportionsAndSwaps() public {
        (AFiBase vault, Token token0,) = _deploy();
        assertEq(vault.strategy(), 2, "strategy 2");
        token0.mint(address(this), 1000 ether);
        token0.approve(address(vault), 1000 ether);

        assertEq(vault.applySwapsAndPassiveRebal(), 6000, "6000 bps kept");
        vault.swapToward(address(this));

        assertEq(token0.balanceOf(address(vault)), 1200 ether, "vault holds 1200 token0");
        assertEq(token0.balanceOf(address(this)), 800 ether, "counterparty sold 200 token0");
    }

    /// Strategy 1 still rebalances: the manager's 8000 / 2000 replaces the stored proportions and
    /// the swap moves the vault to 1600 token0.
    function test_patched_strategy1StillUpdatesProportions() public {
        (AFiBase vault, Token token0,) = _deploy();
        vm.store(address(vault), bytes32(STRATEGY_SLOT), bytes32(uint256(1)));
        assertEq(vault.strategy(), 1, "strategy 1");
        token0.mint(address(this), 1000 ether);
        token0.approve(address(vault), 1000 ether);

        assertEq(vault.applySwapsAndPassiveRebal(), 8000, "manager proportion stored");
        assertEq(vault.uTokenProportions(1), 2000, "token1 proportion updated");
        vault.swapToward(address(this));

        assertEq(token0.balanceOf(address(vault)), 1600 ether, "vault holds 1600 token0");
        assertEq(token0.balanceOf(address(this)), 400 ether, "counterparty sold 600 token0");
    }

    function _deploy() internal returns (AFiBase vault, Token token0, Token token1) {
        token0 = new Token();
        token1 = new Token();
        vault = new AFiBase(token0, token1, new Rebal(new Manager()));
        token0.mint(address(vault), 1000 ether);
        token1.mint(address(vault), 1000 ether);
    }
}
