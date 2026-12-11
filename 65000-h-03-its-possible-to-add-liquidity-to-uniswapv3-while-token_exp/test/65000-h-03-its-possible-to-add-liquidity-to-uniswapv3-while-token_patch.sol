// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SaleToken.buy() rejects the
// Uniswap V3 pool as recipient, as Pashov's H-03 recommends. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    SaleToken,
    UniPool
} from "../patch/src/test/65000-h-03-its-possible-to-add-liquidity-to-uniswapv3-while-token.sol";

// Patch verification for finding 65000 (g8keep, Pashov H-03).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65000-h-03-its-possible-to-add-liquidity-to-uniswapv3-while-token_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65000PatchTest is Test {
    address constant INVENTORY = address(uint160(0xBEEF));

    /// Same attack, patched token: buy(pool) inside the mint callback reverts, so no LP is
    /// minted against the empty attacker balance and the inventory is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SaleToken token = e.token();
        UniPool pool = e.pool();
        assertEq(token.balanceOf(INVENTORY), 1_000_000 ether, "setup: inventory stocked");

        vm.expectRevert(bytes("buy to pool"));
        e.run();

        assertEq(token.balanceOf(INVENTORY), 1_000_000 ether, "inventory intact");
        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(pool)), 0, "pool not credited");
        assertEq(pool.liquidityOf(address(e)), 0, "no LP minted");
        assertEq(e.lpMinted(), 0, "lpMinted unchanged");
    }

    /// Honest buyers still get tokens from the inventory, and the pool still accepts
    /// liquidity paid with the minter's own tokens after migration.
    function test_patched_buyAndMigratedMintStillWork() public {
        SaleToken token = new SaleToken();
        UniPool pool = new UniPool(token);
        address user = address(0xA11CE);

        token.buy(user, 400 ether);
        assertEq(token.balanceOf(user), 400 ether, "buyer credited");
        assertEq(token.balanceOf(INVENTORY), 1_000_000 ether - 400 ether, "inventory debited");

        // Before migration both routes into the pool are closed.
        vm.expectRevert(bytes("buy to pool"));
        token.buy(address(pool), 1 ether);
        vm.prank(user);
        vm.expectRevert(bytes("not migrated"));
        token.transfer(address(pool), 1 ether);

        // After migration an LP pays with its own tokens and gets liquidity.
        token.migrate();
        Minter m = new Minter(token, pool);
        vm.prank(user);
        token.transfer(address(m), 400 ether);
        uint256 lp = m.addLiquidity(400 ether);
        assertEq(lp, 400 ether, "LP minted for own tokens");
        assertEq(token.balanceOf(address(pool)), 400 ether, "pool holds the deposit");
        assertEq(token.balanceOf(address(m)), 0, "minter paid");
        assertEq(token.balanceOf(INVENTORY), 1_000_000 ether - 400 ether, "inventory untouched by mint");
    }
}

/// An honest liquidity provider: pays the mint callback by transferring its own tokens.
contract Minter {
    SaleToken public token;
    UniPool public pool;

    constructor(SaleToken t, UniPool p) {
        token = t;
        pool = p;
    }

    function addLiquidity(uint256 amount) external returns (uint256) {
        return pool.mint(address(this), amount, 0, "");
    }

    function uniswapV3MintCallback(uint256 amount0, uint256, bytes calldata) external {
        require(msg.sender == address(pool), "only pool");
        token.transfer(msg.sender, amount0);
    }
}
