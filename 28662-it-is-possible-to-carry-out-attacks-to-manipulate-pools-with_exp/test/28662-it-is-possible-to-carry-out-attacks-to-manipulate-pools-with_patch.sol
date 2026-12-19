// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
import {stdError} from "forge-std/StdError.sol";
// Patched copy: Router.buyAtSpot prices the sale at twapPrice. The stored
// value stays 1 TKA per TKB, so a same-transaction reserve move does not
// change what the treasury pays. Everything else matches the vulnerable file.
import "../patch/src/test/28662-it-is-possible-to-carry-out-attacks-to-manipulate-pools-with.sol";

// The control (the spot payment succeeds on the original code) is
// test/28662-it-is-possible-to-carry-out-attacks-to-manipulate-pools-with_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding28662PatchTest is Test {
    /// Same Exploit.run. The treasury pays 20 TKA, the round trip is short of
    /// the 3,000 TKA repayment, and the token pull underflows. The revert
    /// rolls the run back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token a = e.a();
        Router router = e.router();
        Pool pool = e.pool();
        Lender lender = e.lender();

        assertEq(a.balanceOf(address(router)), 1_000 ether, "treasury seeded");
        assertEq(a.balanceOf(address(e)), 0, "attacker seeded the pool");
        assertEq(pool.reserveA(), 1_000 ether, "reserveA");
        assertEq(pool.reserveB(), 1_000 ether, "reserveB");
        assertEq(a.balanceOf(address(lender)), 3_000 ether, "loan funded");

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        assertEq(a.balanceOf(address(router)), 1_000 ether, "treasury unchanged");
        assertEq(a.balanceOf(address(e)), 0, "attacker gained nothing");
        assertEq(e.profit(), 0, "profit not recorded");
        assertEq(e.spotPaid(), 0, "payment not recorded");
        assertEq(pool.reserveA(), 1_000 ether, "pool A restored");
        assertEq(pool.reserveB(), 1_000 ether, "pool B restored");
        assertEq(a.balanceOf(address(lender)), 3_000 ether, "loan still with the lender");
        console2.log("treasury wei", a.balanceOf(address(router)));
        console2.log("attacker wei", a.balanceOf(address(e)));
    }

    /// An honest sale pays twapPrice both at the 1:1 reserves and after the
    /// pool has been moved to 4,000/250. A second sale in the same block also
    /// pays 20 TKA. The attack's round trip, stopped before repayment, is
    /// short of 3,000 TKA.
    function test_patched_buyAtSpotPaysTwap() public {
        (Token a, Token b, Pool pool, Router router) = _seeded(0, 20 ether);
        uint256 paidFair = router.buyAtSpot(20 ether);
        assertEq(paidFair, 20 ether, "fair payment");
        assertEq(router.quoteTwap(20 ether), 20 ether, "quote");
        assertEq(a.balanceOf(address(router)), 980 ether, "treasury after fair sale");
        assertEq(a.balanceOf(address(this)), 20 ether, "buyer received 20");
        assertEq(b.balanceOf(address(router)), 20 ether, "router holds the TKB");

        b.mint(address(this), 20 ether);
        uint256 paidAgain = router.buyAtSpot(20 ether);
        assertEq(paidAgain, 20 ether, "second sale in the same block");
        assertEq(a.balanceOf(address(router)), 960 ether, "treasury paid 20 twice");
        assertEq(a.balanceOf(address(this)), 40 ether, "buyer received 20 twice");

        (a, b, pool, router) = _seeded(3_000 ether, 0);
        assertEq(a.balanceOf(address(this)), 3_000 ether, "flash principal");
        pool.swapAforB(3_000 ether);
        assertEq(pool.reserveA(), 4_000 ether, "skewed A");
        assertEq(pool.reserveB(), 250 ether, "skewed B");
        uint256 paidSkew = router.buyAtSpot(20 ether);
        assertEq(paidSkew, 20 ether, "skewed pool still pays twap");
        assertEq(a.balanceOf(address(router)), 980 ether, "treasury paid 20 not 320");

        pool.swapBforA(b.balanceOf(address(this)));
        uint256 have = a.balanceOf(address(this));
        assertEq(have, 2_999_591_836_734_693_877_552, "20 TKA plus the swap output");
        assertEq(3_000 ether - have, 408_163_265_306_122_448, "short of the 3000 TKA loan");
        console2.log("paid fair wei", paidFair);
        console2.log("paid skewed wei", paidSkew);
        console2.log("have wei", have);
        console2.log("shortfall wei", 3_000 ether - have);
    }

    /// Pool seeded 1,000/1,000, router treasury 1,000 TKA. `callerA` and
    /// `callerB` are what the caller holds after the seed.
    function _seeded(uint256 callerA, uint256 callerB)
        internal
        returns (Token a, Token b, Pool pool, Router router)
    {
        a = new Token("Token A", "TKA");
        b = new Token("Token B", "TKB");
        pool = new Pool(a, b);
        router = new Router(a, pool);
        a.mint(address(this), 1_000 ether + callerA);
        b.mint(address(this), 1_000 ether + callerB);
        a.mint(address(router), 1_000 ether);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        b.approve(address(router), type(uint256).max);
        pool.seed(1_000 ether, 1_000 ether);
    }
}
