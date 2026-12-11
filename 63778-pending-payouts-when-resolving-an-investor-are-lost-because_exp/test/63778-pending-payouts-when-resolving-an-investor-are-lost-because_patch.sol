// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DividendManager.claimPayout
// also pays (and clears) the caller's _resolvedPay, and _resolvePay accumulates into
// _resolvedPay[newAddress] instead of overwriting it. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63778-pending-payouts-when-resolving-an-investor-are-lost-because.sol";

// Patch verification for finding 63778 (resolved payouts are never claimable).
// The control (the payout is locked on the original code) is the PoC's own test,
// test/63778-pending-payouts-when-resolving-an-investor-are-lost-because_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63778PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant OLD = 0x000000000000000000000000000000000000010D;
    address internal constant OLD2 = 0x000000000000000000000000000000000000020d;

    uint256 internal constant P = 1_000_000000; // 1,000 USDC (6 decimals)

    /// Same run, patched manager: the new address's claimPayout now pays out the
    /// migrated 1,000 USDC, so the run's check that the new address received nothing
    /// fails and nothing is recorded as locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("new address could not claim the migrated payout"));
        e.run();

        // The run was rolled back: no manager, no marker, nothing recorded at the sink.
        assertEq(e.dmAddr(), address(0), "run rolled back");
        assertEq(e.sinkMarkerBalance(), 0, "no locked amount recorded");
        assertEq(vm.computeCreateAddress(address(e), 4).code.length, 0, "marker never deployed");

        // The same sequence the exploit performs, on the patched manager, step by step.
        MiniToken usdc = new MiniToken("USD Coin", "USDC", 6);
        DividendManager dm = new DividendManager(address(usdc));
        Investor investor = new Investor();
        dm.setPending(OLD, P);
        usdc.mint(address(dm), P);

        dm.resolveUser(OLD, address(investor));
        assertEq(dm.resolvedPayOf(address(investor)), uint128(P), "payout migrated to the new address");
        assertEq(dm.pendingOf(OLD), 0, "old holder's pending consumed");

        investor.claim(address(dm));
        assertEq(usdc.balanceOf(address(investor)), P, "new address received the 1,000 USDC");
        assertEq(usdc.balanceOf(address(dm)), 0, "nothing locked in the manager");
        assertEq(dm.resolvedPayOf(address(investor)), 0, "_resolvedPay cleared on claim");
        console2.log("patched: new address received", usdc.balanceOf(address(investor)));
    }

    /// Two old accounts resolved to the same new address: the amounts add up and the
    /// whole sum is claimable once; a second claim pays nothing more.
    function test_patched_secondResolveAccumulates() public {
        MiniToken usdc = new MiniToken("USD Coin", "USDC", 6);
        DividendManager dm = new DividendManager(address(usdc));
        Investor investor = new Investor();

        uint256 p1 = 400_000000; // 400 USDC
        uint256 p2 = 600_000000; // 600 USDC
        dm.setPending(OLD, p1);
        dm.setPending(OLD2, p2);
        usdc.mint(address(dm), p1 + p2);

        dm.resolveUser(OLD, address(investor));
        dm.resolveUser(OLD2, address(investor));
        assertEq(dm.resolvedPayOf(address(investor)), uint128(p1 + p2), "amounts accumulate");

        investor.claim(address(dm));
        assertEq(usdc.balanceOf(address(investor)), p1 + p2, "full 1,000 USDC received");
        assertEq(usdc.balanceOf(address(dm)), 0, "nothing locked");

        investor.claim(address(dm));
        assertEq(usdc.balanceOf(address(investor)), p1 + p2, "second claim pays nothing more");
    }

    /// A holder's own pending payout is still paid as before, together with any
    /// migrated payout, and only once.
    function test_patched_ownAndResolvedPayoutClaimable() public {
        MiniToken usdc = new MiniToken("USD Coin", "USDC", 6);
        DividendManager dm = new DividendManager(address(usdc));
        Investor holder = new Investor();
        Investor plain = new Investor();

        dm.setPending(address(plain), 250_000000);
        dm.setPending(address(holder), 300_000000);
        dm.setPending(OLD, P);
        usdc.mint(address(dm), 250_000000 + 300_000000 + P);

        // A holder that was never involved in a resolve: unchanged behaviour.
        plain.claim(address(dm));
        assertEq(usdc.balanceOf(address(plain)), 250_000000, "own payout paid");
        assertEq(dm.pendingOf(address(plain)), 0, "own pending cleared");

        // A holder with its own pending plus a migrated payout gets both.
        dm.resolveUser(OLD, address(holder));
        holder.claim(address(dm));
        assertEq(usdc.balanceOf(address(holder)), 300_000000 + P, "own + migrated payout");
        assertEq(usdc.balanceOf(address(dm)), 0, "manager fully paid out");

        holder.claim(address(dm));
        assertEq(usdc.balanceOf(address(holder)), 300_000000 + P, "no double payment");
    }
}
