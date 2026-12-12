// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeCollector.claimNFTUnderlying
// reads its token balance before the call to `target` and reverts with
// ClaimCollectorUnderlyingFailed unless the balance rose by at least `amount`. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum.sol";

/// A pool that answers withdrawUnderlying but sends only a tenth of what was asked.
contract ShortPool {
    function withdrawUnderlying(address token, address to, uint256 amount) external returns (bool) {
        require(Token(token).transfer(to, amount / 10), "send");
        return true;
    }
}

// Patch verification for finding 66364 (Pashov H-23, FeeCollector will be DoS'd).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum_exp.sol.
//
// Run offline: forge test --offline -vv
contract FeeCollectorPatchTest is Test {
    bytes32 constant LENDING = keccak256("LENDING");

    /// Same attack, patched FeeCollector: the fake pool sends nothing, so the claim reverts
    /// before any fee bucket is credited and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeCollector collector = e.collector();
        Token token = e.token();

        vm.expectRevert(FeeCollector.ClaimCollectorUnderlyingFailed.selector);
        e.run();

        assertEq(collector.treasuryOf(address(token)), 0, "treasury not inflated");
        assertEq(e.treasuryBook(), 0, "no 500 RAAC treasury book");
        assertEq(e.stuck(), 0, "no stuck fees recorded");
        assertFalse(e.distributeReverted(), "distribute never failed");
        assertEq(token.balanceOf(address(collector)), 0, "nothing stuck in the collector");
    }

    /// The attack's steps one by one against the patched contract: 100 real RAAC sits on the
    /// collector, the 1000 RAAC fake claim is refused, the books stay at 0, and a later honest
    /// claim books and pays out normally (the collector is not frozen).
    function test_patched_fakeClaimRefusedRealFeesFlow() public {
        Token token = new Token();
        FakePool fake = new FakePool();
        HonestPool honest = new HonestPool();
        FeeCollector collector = new FeeCollector(address(token));

        token.mint(address(this), 100 ether);
        token.approve(address(collector), 100 ether);
        collector.receiveFees(address(token), 100 ether);

        vm.expectRevert(FeeCollector.ClaimCollectorUnderlyingFailed.selector);
        collector.claimNFTUnderlying(address(token), address(fake), 1000 ether, LENDING);
        assertEq(collector.treasuryOf(address(token)), 0, "no phantom treasury book");
        assertEq(token.balanceOf(address(collector)), 100 ether, "real fees still there");

        token.mint(address(honest), 100 ether);
        assertTrue(collector.claimNFTUnderlying(address(token), address(honest), 100 ether, LENDING), "honest claim");
        assertEq(collector.treasuryOf(address(token)), 50 ether, "treasury booked 50 percent of 100");

        address treasury = makeAddr("treasury");
        collector.distribute(address(token), treasury);
        assertEq(token.balanceOf(treasury), 50 ether, "treasury paid 50 RAAC");
        assertEq(token.balanceOf(address(collector)), 150 ether, "the rest stays for the other buckets");
    }

    /// An honest pool works end to end; a pool that delivers only part of `amount` is refused.
    function test_patched_honestPoolClaimsShortPoolRefused() public {
        Token token = new Token();
        HonestPool honest = new HonestPool();
        ShortPool short = new ShortPool();
        FeeCollector collector = new FeeCollector(address(token));
        token.mint(address(honest), 1000 ether);
        token.mint(address(short), 1000 ether);

        vm.expectRevert(FeeCollector.ClaimCollectorUnderlyingFailed.selector);
        collector.claimNFTUnderlying(address(token), address(short), 1000 ether, LENDING);
        assertEq(collector.treasuryOf(address(token)), 0, "short delivery not booked");

        assertTrue(collector.claimNFTUnderlying(address(token), address(honest), 1000 ether, LENDING), "claim");
        assertEq(token.balanceOf(address(collector)), 1000 ether, "1000 RAAC arrived");
        assertEq(collector.treasuryOf(address(token)), 500 ether, "treasury booked 500");

        address treasury = makeAddr("treasury");
        collector.distribute(address(token), treasury);
        assertEq(token.balanceOf(treasury), 500 ether, "treasury paid 500 RAAC");
    }
}
