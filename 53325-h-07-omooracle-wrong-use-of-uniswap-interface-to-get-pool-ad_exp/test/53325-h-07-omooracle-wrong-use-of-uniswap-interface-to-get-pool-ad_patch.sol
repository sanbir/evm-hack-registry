// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoOracle.getLiquidityAmounts
// resolves the Uniswap V3 pool with factory.getPool(token0, token1, fee) before
// reading slot0, as Pashov H-07 recommended. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/53325-h-07-omooracle-wrong-use-of-uniswap-interface-to-get-pool-ad.sol";

// Patch verification for finding 53325 (getLiquidityAmounts treats the factory as the pool).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53325-h-07-omooracle-wrong-use-of-uniswap-interface-to-get-pool-ad_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53325PatchTest is Test {
    /// Same attack, patched oracle: the quote is the real pool's 1e18, so
    /// run() reverts on the factory-price check and the attacker receives 0 USD.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LoanToken loan = e.loan();
        OmoOracle oracle = e.oracle();

        vm.expectRevert(bytes("price is not the factory's 100"));
        e.run();

        assertEq(e.quoted(), 0, "quoted unset after revert");
        assertEq(e.borrowed(), 0, "borrowed unset after revert");
        assertEq(loan.balanceOf(address(e)), 0, "exploit holds no USD");
        assertEq(loan.balanceOf(address(oracle)), 0, "run rolled back: oracle holds no USD");
        assertEq(loan.balanceOf(address(this)), 0, "attacker received no USD");
        console2.log("attacker USD after blocked run", loan.balanceOf(address(this)));
        console2.log("oracle USD after blocked run", loan.balanceOf(address(oracle)));
    }

    /// An honest borrow against 1e18 of liquidity still quotes the real pool
    /// price of 1e18 and pays 1 USD, leaving 99 USD in the oracle.
    function test_patched_honestBorrowPaysThePoolPrice() public {
        LoanToken loan = new LoanToken();
        UniPool pool = new UniPool(uint160(1) << 96);
        UniFactory factory = new UniFactory(address(pool), uint160(10) << 96);
        PositionManager manager = new PositionManager(address(factory));
        OmoOracle oracle = new OmoOracle(address(manager), loan);
        loan.mint(address(oracle), 100 ether);

        (uint256 amount0, uint256 amount1) = oracle.getLiquidityAmounts(address(manager), 1, uint128(1 ether));
        assertEq(amount0, 1 ether, "amount0 is the liquidity");
        assertEq(amount1, 1 ether, "amount1 uses the pool price 1e18");
        assertEq(oracle.fairPrice(), 1 ether, "fair pool price is 1e18");

        (uint256 quoted, uint256 debt) = oracle.borrow(1, uint128(1 ether));
        assertEq(quoted, 1 ether, "quoted price is 1e18");
        assertEq(debt, 1 ether, "borrow is 1 USD, not 100");
        assertEq(loan.balanceOf(address(this)), 1 ether, "borrower received 1 USD");
        assertEq(loan.balanceOf(address(oracle)), 99 ether, "the other 99 stayed");
        console2.log("honest quoted", quoted);
        console2.log("honest debt", debt);
        console2.log("oracle USD left", loan.balanceOf(address(oracle)));
    }
}
