// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Freefall.claim() requires
// `_tokenAddress == game.tokenAddress` and then uses `game.tokenAddress` for the pool
// and the transfer, as Shieldify recommended. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65079-h-01-claim-allows-payouts-from-an-arbitrary-token-pool-not-t.sol";

// Patch verification for finding 65079 (Freefall.claim pays from an arbitrary token pool).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65079-h-01-claim-allows-payouts-from-an-arbitrary-token-pool-not-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract FreefallClaimPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    MiniToken internal usdc;
    MiniToken internal weth;
    Freefall internal freefall;

    /// Same Exploit, patched Freefall: the cross-token claim reverts and rolls back the run.
    /// The step-by-step replay below shows the WETH pool keeps all 100 WETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        address wethAt = vm.computeCreateAddress(address(e), 2);

        vm.expectRevert(bytes("Invalid token for claim"));
        e.run();

        // The whole run was rolled back: no WETH reached the attacker, nothing was recorded.
        assertEq(e.attackerWethGain(), 0, "attacker gained nothing");
        assertEq(e.freefallAddr(), address(0), "run rolled back");
        assertEq(wethAt.code.length, 0, "no WETH token left behind");

        // Replay the same steps against a patched Freefall to inspect the pools.
        _seedPools();
        usdc.mint(address(this), 1 ether);
        freefall.createGame(address(usdc), 1 ether, "attacker-game");
        freefall.resolve("attacker-game", 1_000_000); // 100x

        vm.expectRevert(bytes("Invalid token for claim"));
        freefall.claim(address(weth), "attacker-game");

        assertEq(freefall.liquidityPool(address(weth)), 100 ether, "WETH pool intact");
        assertEq(weth.balanceOf(address(freefall)), 100 ether, "contract keeps its 100 WETH");
        assertEq(weth.balanceOf(address(this)), 0, "player received no WETH");
    }

    /// Honest flow: a USDC game is paid 100 USDC out of the USDC pool; a WETH game is paid in WETH.
    function test_patched_claimPaysInGameToken() public {
        _seedPools();

        usdc.mint(address(this), 1 ether);
        freefall.createGame(address(usdc), 1 ether, "usdc-game");
        freefall.resolve("usdc-game", 1_000_000); // 100x
        freefall.claim(address(usdc), "usdc-game");

        assertEq(usdc.balanceOf(address(this)), 100 ether, "100 USDC paid");
        assertEq(freefall.liquidityPool(address(usdc)), 5_001 ether - 100 ether, "USDC pool debited");
        assertEq(freefall.liquidityPool(address(weth)), 100 ether, "WETH pool untouched");

        weth.mint(address(this), 1 ether);
        freefall.createGame(address(weth), 1 ether, "weth-game");
        freefall.resolve("weth-game", 20_000); // 2x
        freefall.claim(address(weth), "weth-game");

        assertEq(weth.balanceOf(address(this)), 2 ether, "2 WETH paid");
        assertEq(freefall.liquidityPool(address(weth)), 101 ether - 2 ether, "WETH pool debited by its own game");
    }

    function _seedPools() internal {
        usdc = new MiniToken("USD Coin", "USDC");
        weth = new MiniToken("Wrapped Ether", "WETH");
        freefall = new Freefall();
        usdc.mint(address(this), 5_000 ether);
        weth.mint(address(this), 100 ether);
        usdc.approve(address(freefall), type(uint256).max);
        weth.approve(address(freefall), type(uint256).max);
        freefall.addLiquidity(address(usdc), 5_000 ether);
        freefall.addLiquidity(address(weth), 100 ether);
    }
}
