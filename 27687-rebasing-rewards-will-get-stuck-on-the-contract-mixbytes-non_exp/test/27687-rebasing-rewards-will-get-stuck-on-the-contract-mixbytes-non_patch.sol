// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy (patch/fix.diff): removeLiquidity sets storedBalances to the
// pre-transfer live balance minus the amount sent, as Curve did in 5207bd1.
// Everything else is the vulnerable file, including Exploit.run.
import "../patch/src/test/27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non.sol";

// Patch verification for finding 27687 (stored_balances ignores a rebase).
// The control (removal reverts on the original code) is the PoC's own test,
// test/27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding27687PatchTest is Test {
    /// Same run, patched pool: the withdrawal pays 1100, so the exploit's check
    /// that removal reverted fails and the run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("reverted"));
        e.run();

        // The run was rolled back: no pool left holding the rebase.
        assertEq(address(e.pool()), address(0), "pool not deployed");
        assertEq(address(e.coin()), address(0), "coin not deployed");
        assertEq(e.stuck(), 0, "nothing stuck");
        assertEq(e.lpGot(), 0, "lp received nothing committed");
        assertFalse(e.removeReverted(), "flag not committed");

        // The same deposit, rebase, and full removal, without the run's
        // require that the removal must fail. syncRewards is false: the
        // constructor flag is not what makes the withdrawal succeed.
        RebaseCoin27687 coin = new RebaseCoin27687();
        StablePool27687 pool = new StablePool27687(coin, false);
        coin.mint(address(pool), 1000 ether);
        pool.deposit(address(this), 1000 ether);
        coin.mint(address(pool), 100 ether);
        assertEq(pool.storedBalances(), 1000 ether, "stored before");
        assertEq(coin.balanceOf(address(pool)), 1100 ether, "live before");

        uint256 got = pool.removeLiquidity(address(this));
        assertEq(got, 1100 ether, "paid principal and reward");
        assertEq(coin.balanceOf(address(this)), 1100 ether, "lp");
        assertEq(coin.balanceOf(address(pool)), 0, "pool empty");
        assertEq(pool.storedBalances(), 0, "stored");
        console2.log("patched full exit");
        console2.log(got);
    }

    /// Two LPs share a rebase, and a withdrawal with no rebase still returns principal.
    /// The constructor flag that used to gate the sync still pays a rebase.
    function test_patched_sharedRebaseAndPlainWithdrawal() public {
        RebaseCoin27687 coin = new RebaseCoin27687();
        StablePool27687 pool = new StablePool27687(coin, false);
        address a = address(0xA11CE);
        address b = address(0xB0B);

        coin.mint(address(pool), 1000 ether);
        pool.deposit(a, 1000 ether);
        coin.mint(address(pool), 1000 ether);
        pool.deposit(b, 1000 ether);
        coin.mint(address(pool), 200 ether);

        uint256 gotA = pool.removeLiquidity(a);
        assertEq(gotA, 1100 ether, "A share");
        assertEq(coin.balanceOf(a), 1100 ether, "A balance");
        assertEq(coin.balanceOf(address(pool)), 1100 ether, "remainder");
        assertEq(pool.storedBalances(), 1100 ether, "stored remainder");
        assertEq(pool.lpSupply(), 1000 ether, "B lp");

        uint256 gotB = pool.removeLiquidity(b);
        assertEq(gotB, 1100 ether, "B share");
        assertEq(coin.balanceOf(b), 1100 ether, "B balance");
        assertEq(coin.balanceOf(address(pool)), 0, "empty");
        assertEq(pool.storedBalances(), 0, "stored zero");
        assertEq(pool.lpSupply(), 0, "no lp");

        RebaseCoin27687 plain = new RebaseCoin27687();
        StablePool27687 plainPool = new StablePool27687(plain, false);
        plain.mint(address(plainPool), 1000 ether);
        plainPool.deposit(address(this), 1000 ether);
        uint256 plainGot = plainPool.removeLiquidity(address(this));
        assertEq(plainGot, 1000 ether, "no rebase");
        assertEq(plain.balanceOf(address(this)), 1000 ether, "plain lp");
        assertEq(plain.balanceOf(address(plainPool)), 0, "plain empty");
        assertEq(plainPool.storedBalances(), 0, "plain stored");

        RebaseCoin27687 synced = new RebaseCoin27687();
        StablePool27687 syncedPool = new StablePool27687(synced, true);
        synced.mint(address(syncedPool), 1000 ether);
        syncedPool.deposit(address(this), 1000 ether);
        synced.mint(address(syncedPool), 100 ether);
        uint256 syncGot = syncedPool.removeLiquidity(address(this));
        assertEq(syncGot, 1100 ether, "sync flag still pays");
        assertEq(synced.balanceOf(address(this)), 1100 ether, "sync lp");
        assertEq(synced.balanceOf(address(syncedPool)), 0, "sync empty");
        assertEq(syncedPool.storedBalances(), 0, "sync stored");

        console2.log("patched A");
        console2.log(gotA);
        console2.log("patched B");
        console2.log(gotB);
        console2.log("plain");
        console2.log(plainGot);
        console2.log("sync flag");
        console2.log(syncGot);
    }
}
