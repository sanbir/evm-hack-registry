// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Diamond.newMaker remembers the
// pool price its charge was quoted at, requires the price to be unchanged after the payer
// callback, and requires the mint to spend no more than was charged. This is the check
// Ammplify shipped in PoolWalker.settle (AmmplifyPublic commit fbb4535). Everything else,
// including the Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import {Exploit, Tok, Pool, Diamond} from
    "../patch/src/test/63168-h-2-all-taker-collateral-and-collected-fees-can-be-stolen-by.sol";

contract HonestPayer {
    function tokenRequestCB() external {}
}

// Patch verification for finding 63168 (Ammplify H-2, Sherlock issue 58).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63168-h-2-all-taker-collateral-and-collected-fees-can-be-stolen-by_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63168PatchTest is Test {
    /// Same attack, patched Diamond: the callback moves the price to 10,000, so the
    /// stale-price check reverts before the mint can spend the taker collateral.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Tok token0 = e.token0();
        Tok token1 = e.token1();
        Pool pool = e.pool();
        Diamond diamond = e.diamond();

        vm.expectRevert(bytes("stale pool price"));
        e.run();

        // The whole run() is rolled back: no collateral was deposited and none was spent,
        // the maker holds exactly its starting balances, and the pool is back at price 100.
        assertEq(token1.balanceOf(address(e)), 90 ether, "maker token1 unchanged");
        assertEq(token0.balanceOf(address(e)), 20 ether, "maker token0 unchanged");
        assertEq(token1.balanceOf(address(diamond)), 0, "no token1 left the diamond");
        assertEq(token1.balanceOf(address(pool)), 0, "pool received no token1");
        assertEq(diamond.spent1(), 0, "no mint recorded");
        assertEq(pool.price(), 100, "price unchanged");

        // With taker collateral already sitting in the diamond, the same newMaker call
        // reverts and the 10,000 token1 stay where they are.
        token0.mint(address(diamond), 100 ether);
        token1.mint(address(diamond), 10_000 ether);
        vm.prank(address(e));
        vm.expectRevert(bytes("stale pool price"));
        diamond.newMaker(address(e));
        assertEq(token1.balanceOf(address(diamond)), 10_000 ether, "taker token1 collateral intact");
        assertEq(token0.balanceOf(address(diamond)), 100 ether, "taker token0 collateral intact");
    }

    /// An honest maker at price 100 is charged 10 token0, the mint spends exactly that,
    /// and the taker collateral is untouched.
    function test_patched_honestMakerAtPrice100() public {
        Tok token0 = new Tok("T0");
        Tok token1 = new Tok("T1");
        Pool pool = new Pool(token0, token1);
        Diamond diamond = new Diamond(token0, token1, pool);
        HonestPayer payer = new HonestPayer();
        token0.mint(address(payer), 10 ether);
        token0.mint(address(diamond), 100 ether);
        token1.mint(address(diamond), 10_000 ether);

        diamond.newMaker(address(payer));

        assertEq(diamond.charged0(), 10 ether, "charged 10 token0");
        assertEq(diamond.spent1(), 0, "mint spent no token1");
        assertEq(token0.balanceOf(address(payer)), 0, "maker paid 10 token0");
        assertEq(token0.balanceOf(address(pool)), 10 ether, "pool received the 10 token0");
        assertEq(token0.balanceOf(address(diamond)), 100 ether, "taker token0 collateral intact");
        assertEq(token1.balanceOf(address(diamond)), 10_000 ether, "taker token1 collateral intact");
    }

    /// When the price is already 10,000 before newMaker, the quote is 10,000 token1, the
    /// maker pays it, and the mint may spend it: the fix does not block token1 mints.
    function test_patched_honestMakerAtPrice10000() public {
        Tok token0 = new Tok("T0");
        Tok token1 = new Tok("T1");
        Pool pool = new Pool(token0, token1);
        Diamond diamond = new Diamond(token0, token1, pool);
        HonestPayer payer = new HonestPayer();
        token0.mint(address(pool), 0.09 ether);
        token1.mint(address(this), 90 ether);
        pool.swapTo(10_000, address(this));
        assertEq(pool.price(), 10_000, "setup: price 10000");

        token1.mint(address(payer), 10_000 ether);
        token0.mint(address(diamond), 100 ether);
        token1.mint(address(diamond), 10_000 ether);

        diamond.newMaker(address(payer));

        assertEq(diamond.charged0(), 0, "charged no token0");
        assertEq(diamond.spent1(), 10_000 ether, "mint spent the 10000 token1 charged");
        assertEq(token1.balanceOf(address(payer)), 0, "maker paid 10000 token1");
        assertEq(token1.balanceOf(address(diamond)), 10_000 ether, "taker token1 collateral intact");
        assertEq(token0.balanceOf(address(diamond)), 100 ether, "taker token0 collateral intact");
    }
}
