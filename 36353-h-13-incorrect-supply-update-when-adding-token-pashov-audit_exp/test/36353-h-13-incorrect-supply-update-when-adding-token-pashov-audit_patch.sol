// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.addToken solves the
// new supply with amplification_, the amplification passed in for the new pool state,
// as the Pashov recommendation and yETH add_asset do. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit.sol";

// Patch verification for finding 36353 (Lucidly addToken updates supply with the old
// amplification). The control (the short supply and the over-mint happen on the
// original code) is the PoC's own test,
// test/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36353PatchTest is Test {
    address internal constant USER = 0x2222222222222222222222222222222222222222;
    address internal constant GENESIS = 0x3333333333333333333333333333333333333333;

    uint256 internal constant SEED_SUPPLY = 498807286459472473015;
    uint256 internal constant FAIR_SUPPLY = 524598714666764808847;
    uint256 internal constant FAIR_ADDER_LP = 25791428207292335832;
    uint256 internal constant FAIR_USER_SHARES = 99792036462624242813;

    /// Same run, patched pool: the supply after addToken is already the fair supply at
    /// amplification 3125e18, so there is no shortfall. The run's check that supply is
    /// short by 4.187 LP fails with "supply" and the whole run (deposit included) is
    /// rolled back: the depositor is minted nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LpToken lp = e.lp();
        Pool pool = e.pool();

        vm.expectRevert(bytes("supply"));
        e.run();

        assertEq(lp.balanceOf(USER), 0, "depositor got no over-mint");
        assertEq(lp.totalSupply(), 0, "run rolled back");
        assertEq(pool.supply(), 0, "pool untouched");

        // The same steps outside the run's assertions: the supply after the add equals
        // the quote at the new amplification, and the 100 deposit mints the fair LP.
        LpToken lp2 = new LpToken();
        Pool p2 = new Pool(lp2);
        p2.seed(100 ether, 50 ether, 150 ether, 200 ether, GENESIS);
        p2.addToken(25 ether, 3125 ether, address(this));
        assertEq(p2.supply(), FAIR_SUPPLY, "supply solved with amplification_");
        assertEq(p2.quoteSupply(3125 ether), p2.supply(), "no shortfall");
        assertEq(lp2.balanceOf(address(this)), FAIR_ADDER_LP, "adder gets the fair mint");
        p2.deposit(0, 100 ether, USER);
        assertEq(lp2.balanceOf(USER), FAIR_USER_SHARES, "depositor gets 99.792 LP, not 103.979");
        assertEq(lp2.totalSupply(), p2.supply(), "LP total matches the stored supply");
        console2.log("patched supply after addToken", FAIR_SUPPLY);
        console2.log("patched depositor LP", lp2.balanceOf(USER));
    }

    /// The patched addToken still works when the amplification is unchanged: the result
    /// is identical to solving at the stored value, the adder is minted the supply
    /// increase, and later deposits mint against a stored supply that matches the
    /// invariant at the stored amplification.
    function test_patched_addTokenKeepsSupplyConsistent() public {
        LpToken lp = new LpToken();
        Pool pool = new Pool(lp);
        pool.seed(100 ether, 50 ether, 150 ether, 200 ether, GENESIS);
        assertEq(pool.supply(), SEED_SUPPLY, "seed supply");
        assertEq(lp.balanceOf(GENESIS), SEED_SUPPLY, "genesis LP");

        // Same amplification passed in: the fix changes nothing in that case.
        uint256 quoted;
        {
            LpToken lpQ = new LpToken();
            Pool q = new Pool(lpQ);
            q.seed(100 ether, 50 ether, 150 ether, 200 ether, GENESIS);
            q.addToken(25 ether, 256 ether, address(this));
            quoted = q.supply();
            assertEq(quoted, q.quoteSupply(256 ether), "unchanged A: supply equals the quote");
            assertEq(lpQ.balanceOf(address(this)), quoted - SEED_SUPPLY, "adder minted the increase");
        }

        // New amplification: stored supply equals the invariant at the new A, and the
        // amplification is updated after the supply.
        pool.addToken(25 ether, 3125 ether, address(this));
        assertEq(pool.amplification(), 3125 ether, "amplification stored");
        assertEq(pool.numTokens(), 5, "five tokens");
        assertEq(pool.supply(), pool.quoteSupply(3125 ether), "supply matches the invariant at the new A");
        assertEq(lp.balanceOf(address(this)), pool.supply() - SEED_SUPPLY, "adder minted the increase");
        assertGt(pool.supply(), quoted, "higher A on the same balances gives a higher supply");

        uint256 before = pool.supply();
        uint256 minted = pool.deposit(0, 100 ether, USER);
        assertEq(minted, FAIR_USER_SHARES, "fair deposit mint");
        assertEq(pool.supply(), before + minted, "supply grows by the mint");
        assertEq(lp.totalSupply(), pool.supply(), "LP total matches the stored supply");
    }
}
