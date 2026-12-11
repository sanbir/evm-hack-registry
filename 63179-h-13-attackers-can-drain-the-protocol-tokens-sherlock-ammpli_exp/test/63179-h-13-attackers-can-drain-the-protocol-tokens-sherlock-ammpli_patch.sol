// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Maker.newMaker() requires the pool to be
// the one the Uniswap V3 factory records for its tokens, the check Ammplify shipped in
// PoolValidation.validate. Everything else is the vulnerable file, including the Exploit, the
// MaliciousPool and the attack they run; a minimal factory and honest pool are appended for the model.
import "../patch/src/test/63179-h-13-attackers-can-drain-the-protocol-tokens-sherlock-ammpli.sol";

// Patch verification for Ammplify H-13 (newMaker accepts any pool; the mint callback pays it).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63179-h-13-attackers-can-drain-the-protocol-tokens-sherlock-ammpli_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63179PatchTest is Test {
    /// Same attack, patched Maker: the fake pool is not the factory's pool, so newMaker reverts
    /// before the guard is set or the pool is called. The maker keeps both fee balances.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Maker maker = e.maker();
        ERC20Mini token0 = e.token0();
        ERC20Mini token1 = e.token1();
        assertEq(token0.balanceOf(address(maker)), 1_000_000 ether, "setup: token0 fees");
        assertEq(token1.balanceOf(address(maker)), 250_000 ether, "setup: token1 fees");

        vm.expectRevert(bytes("UnrecognizedPool"));
        e.run();

        assertEq(token0.balanceOf(address(maker)), 1_000_000 ether, "maker keeps token0");
        assertEq(token1.balanceOf(address(maker)), 250_000 ether, "maker keeps token1");
        assertEq(token0.balanceOf(address(this)), 0, "attacker got no token0");
        assertEq(token1.balanceOf(address(this)), 0, "attacker got no token1");
        assertEq(token0.balanceOf(address(e.pool())), 0, "fake pool got no token0");
        assertEq(token1.balanceOf(address(e.pool())), 0, "fake pool got no token1");

        // The callback is still guarded: nobody can call it outside a mint.
        vm.prank(address(e.pool()));
        vm.expectRevert(bytes("UnauthorizedMint"));
        maker.uniswapV3MintCallback(1, 1, "");
    }

    /// An honest maker position still works: newMaker on a factory-created pool mints liquidity
    /// and the callback pays that pool exactly what it is owed, nothing more.
    function test_patched_newMakerOnFactoryPoolStillWorks() public {
        ERC20Mini a = new ERC20Mini();
        ERC20Mini b = new ERC20Mini();
        Maker maker = new Maker(address(this));
        UniswapV3FactoryMini factory = UniswapV3FactoryMini(maker.factory());
        address poolAddr = factory.createPool(address(a), address(b), maker.FEE());
        UniswapV3PoolMini pool = UniswapV3PoolMini(poolAddr);
        ERC20Mini t0 = ERC20Mini(pool.token0());
        ERC20Mini t1 = ERC20Mini(pool.token1());

        // The maker holds the user's settled deposit plus 100 of protocol fees per token.
        t0.mint(address(maker), 1_100 ether);
        t1.mint(address(maker), 1_100 ether);

        maker.newMaker(poolAddr, -100, 100, 1_000 ether);

        assertEq(pool.liquidityOf(address(maker)), 1_000 ether, "liquidity minted to the maker");
        assertEq(t0.balanceOf(poolAddr), 1_000 ether, "pool paid token0 owed");
        assertEq(t1.balanceOf(poolAddr), 1_000 ether, "pool paid token1 owed");
        assertEq(t0.balanceOf(address(maker)), 100 ether, "fees stay on the maker (token0)");
        assertEq(t1.balanceOf(address(maker)), 100 ether, "fees stay on the maker (token1)");
        assertEq(maker.poolGuard(), address(0), "guard cleared after mint");
    }
}
