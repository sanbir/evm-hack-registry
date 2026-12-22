// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UFarmPool.quexCallback and
// _settleWithdrawals handle at most MAX_REQUESTS_PER_CALLBACK (5) queue items per call,
// as the Hexens remediation for UFARM1-2 asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/62437-ufarm1-2-quex-callback-can-be-permanently-dosed-by-congestin.sol";

// Patch verification for finding 62437 (UFarmPool.quexCallback loops the whole queue).
// The control (the callback runs out of gas on the original code) is the PoC's own test,
// test/62437-ufarm1-2-quex-callback-can-be-permanently-dosed-by-congestin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62437PatchTest is Test {
    uint256 internal constant AMOUNT = 100e18;
    uint256 internal constant SPAM = 800;
    uint256 internal constant QUEX_GAS = 1_000_000;

    function _callback(UFarmPool pool, uint256 totalCost) internal returns (bool ok, uint256 gasUsed) {
        uint256 before = gasleft();
        (ok,) = address(pool).call{gas: QUEX_GAS}(
            abi.encodeCall(UFarmPool.quexCallback, (uint256(1), UFarmPool.DataItem({totalCost: totalCost})))
        );
        gasUsed = before - gasleft();
    }

    /// Same attack, patched pool: the 1m-gas callback no longer runs out of gas, so the
    /// exploit's own check that it did fails and the run reverts. Replaying the same
    /// steps shows the queued withdrawal of 100 is paid despite the 800 empty requests.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ValueToken token = e.token();
        UFarmPool pool = e.pool();
        Investor investor = e.investor();

        vm.expectRevert(bytes("callback must run out of gas"));
        e.run();

        // The same steps, without the exploit's require(!ok): the callback succeeds.
        token.mint(address(investor), AMOUNT);
        investor.approveAndDeposit(token, pool, AMOUNT);
        investor.queueExit(pool, AMOUNT);
        pool.floodDepositQueue(SPAM);
        assertEq(pool.depositQueueLength(), SPAM, "800 empty requests queued");

        (bool ok, uint256 gasUsed) = _callback(pool, AMOUNT);
        assertTrue(ok, "callback fits in 1m gas");
        assertEq(token.balanceOf(address(investor)), AMOUNT, "investor paid 100");
        assertEq(token.balanceOf(address(pool)), 0, "pool paid out");
        assertEq(pool.sharesOf(address(investor)), 0, "shares burned");
        assertEq(pool.paidOut(), AMOUNT, "paidOut 100");
        assertEq(pool.withdrawQueueLength(), 0, "withdrawal settled");
        assertEq(pool.depositQueueLength(), SPAM - pool.MAX_REQUESTS_PER_CALLBACK(), "5 requests handled");
        console2.log("patched callback gas", gasUsed);

        // Later callbacks keep draining the spam, 5 at a time, each inside 1m gas.
        uint256 rounds;
        while (pool.depositQueueLength() > 0) {
            (bool okN,) = _callback(pool, 0);
            assertTrue(okN, "every later callback succeeds");
            rounds++;
        }
        assertEq(rounds, 159, "the rest drains in 159 more callbacks");
    }

    /// The patched callback still settles honest requests: a funded deposit mints shares
    /// and is marked used, and withdrawals above the cap are paid over two callbacks,
    /// with a full batch of 5 funded deposits plus 5 withdrawals inside 1m gas.
    function test_patched_depositsAndWithdrawalsStillSettle() public {
        ValueToken token = new ValueToken();
        UFarmPool pool = new UFarmPool(token);
        uint256 cap = pool.MAX_REQUESTS_PER_CALLBACK();

        // 6 investors with 10 each, all queued to withdraw.
        Investor[] memory investors = new Investor[](cap + 1);
        for (uint256 i = 0; i < investors.length; ++i) {
            investors[i] = new Investor();
            token.mint(address(investors[i]), 10e18);
            investors[i].approveAndDeposit(token, pool, 10e18);
            investors[i].queueExit(pool, 10e18);
        }

        // 5 funded deposit requests of 1 wei each from this contract.
        token.mint(address(this), cap);
        token.approve(address(pool), type(uint256).max);
        pool.floodDepositQueue(cap);

        (bool ok, uint256 gasUsed) = _callback(pool, 0);
        assertTrue(ok, "full batch fits in 1m gas");
        console2.log("full batch gas", gasUsed);
        assertEq(pool.depositQueueLength(), 0, "all 5 deposits handled");
        assertGt(pool.sharesOf(address(this)), 0, "shares minted");
        assertEq(pool.highWaterMark(), cap, "deposits counted");
        assertTrue(pool.__usedDepositsRequests(bytes32(uint256(1))), "request marked used");
        assertEq(pool.withdrawQueueLength(), 1, "one withdrawal left for the next callback");
        assertEq(pool.paidOut(), cap * 10e18, "5 withdrawals paid");
        assertEq(token.balanceOf(address(investors[0])), 0, "oldest withdrawal waits");
        assertEq(token.balanceOf(address(investors[cap])), 10e18, "newest withdrawal paid");

        (bool ok2,) = _callback(pool, 0);
        assertTrue(ok2, "second callback");
        assertEq(pool.withdrawQueueLength(), 0, "queue empty");
        assertEq(token.balanceOf(address(investors[0])), 10e18, "last withdrawal paid");
        assertEq(pool.paidOut(), (cap + 1) * 10e18, "all 60 paid");
        assertEq(token.balanceOf(address(pool)), cap, "pool keeps only the 5 wei deposited");
    }
}
