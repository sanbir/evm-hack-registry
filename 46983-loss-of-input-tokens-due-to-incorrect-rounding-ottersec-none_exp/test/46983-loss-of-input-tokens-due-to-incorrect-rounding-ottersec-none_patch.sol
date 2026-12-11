// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BinPool.donate() refuses a
// donation while the bin's share supply is at or below MIN_BIN_SHARE_FOR_DONATE, the
// guard Pancake shipped in infinity-core commit adf9b04. Everything else, including the
// Exploit and its constructor, is byte-for-byte the vulnerable file.
import "../patch/src/test/46983-loss-of-input-tokens-due-to-incorrect-rounding-ottersec-none.sol";

// Patch verification for finding 46983 (donated active bin rounds a joiner's shares to 0).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/46983-loss-of-input-tokens-due-to-incorrect-rounding-ottersec-none_exp.sol.
//
// Run: forge test --offline -vv
contract Finding46983PatchTest is Test {
    /// Same attack, patched BinPool. The Exploit sets the trap in its constructor
    /// (mint 1 share, donate 1000 X and 1000 Y); the donation is now refused, so the
    /// Exploit cannot even be deployed. The same steps replayed one by one show the
    /// joiner's 100 X is then credited at a fair share count.
    function test_patched_exploitBlocked() public {
        vm.expectRevert(bytes("InsufficientBinShareForDonate"));
        new Exploit();

        Token x = new Token("X");
        Token y = new Token("Y");
        BinPool pool = new BinPool(x, y);
        Joiner joiner = new Joiner();
        x.mint(address(this), 1001 ether);
        y.mint(address(this), 1001 ether);
        x.approve(address(pool), type(uint256).max);
        y.approve(address(pool), type(uint256).max);
        pool.mint(1 ether, 1 ether);
        assertEq(pool.totalSupply(), 1, "first LP holds the only share");

        vm.expectRevert(bytes("InsufficientBinShareForDonate"));
        pool.donate(1000 ether, 1000 ether);
        assertEq(pool.reserveX(), 1 ether, "no donation in the reserves");
        assertEq(x.balanceOf(address(this)), 1000 ether, "donation stays with the first LP");

        x.mint(address(joiner), 100 ether);
        joiner.approve(x, address(pool));
        joiner.join(pool, 100 ether);
        uint256 minted = pool.lastShares();
        assertGt(minted, 0, "joiner gets shares");
        // value of the joiner's shares, in X+Y liquidity at price 1
        uint256 value = minted * (pool.reserveX() + pool.reserveY()) / pool.totalSupply();
        assertGe(value, 98 ether, "joiner keeps ~99 X of value (1 X composition fee)");
        emit log_named_uint("joiner shares", minted);
        emit log_named_uint("pool totalSupply", pool.totalSupply());
        emit log_named_decimal_uint("joiner share value", value, 18);
    }

    /// Donations still work once the bin carries real liquidity, and a one-sided
    /// joiner after the donation is credited for its deposit minus the 1% fee.
    function test_patched_donateAndJoinWithRealLiquidity() public {
        Token x = new Token("X");
        Token y = new Token("Y");
        BinPool pool = new BinPool(x, y);
        Joiner joiner = new Joiner();
        x.mint(address(this), 111 ether);
        y.mint(address(this), 111 ether);
        x.approve(address(pool), type(uint256).max);
        y.approve(address(pool), type(uint256).max);
        pool.mint(1 ether, 1 ether);
        pool.mint(100 ether, 100 ether);
        assertEq(pool.totalSupply(), 200 ether + 1, "second mint is 200e18 shares");

        pool.donate(10 ether, 10 ether);
        assertEq(pool.reserveX(), 111 ether, "donation accepted");
        assertEq(pool.reserveY(), 111 ether, "donation accepted");

        x.mint(address(joiner), 100 ether);
        joiner.approve(x, address(pool));
        joiner.join(pool, 100 ether);
        uint256 minted = pool.lastShares();
        uint256 value = minted * (pool.reserveX() + pool.reserveY()) / pool.totalSupply();
        assertApproxEqRel(value, 99 ether, 0.01e18, "joiner credited ~99 X");
        assertEq(x.balanceOf(address(joiner)), 0, "deposit taken");
        emit log_named_uint("joiner shares", minted);
        emit log_named_decimal_uint("joiner share value", value, 18);
    }
}
