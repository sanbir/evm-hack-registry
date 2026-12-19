// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy of the PoC contracts. withdrawAll clears stakedAt when the
// caller still holds a Prime token, the change Venus shipped in xvsUpdated
// (commit 9d31816). Issue of an irrevocable token still does not touch the clock.
import "../patch/src/test/28832-h-01-primesol-user-can-claim-prime-token-without-having-any.sol";

// Patch verification for Venus Prime H-01 (#28832).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/28832-h-01-primesol-user-can-claim-prime-token-without-having-any_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract PrimeStakedAtPatchTest is Test {
    address[] internal one;

    function setUp() public {
        one = new address[](1);
        one[0] = address(this);
    }

    /// Same attack, patched Prime: claim reverts once the full withdrawal has
    /// cleared the staking clock, and the reverted run leaves no token behind.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Prime prime = e.prime();
        assertEq(prime.stake(address(e)), 0, "setup: nothing staked");
        assertEq(prime.stakedAt(address(e)), 0, "setup: no timestamp");
        (bool existsBefore,) = prime.tokens(address(e));
        assertFalse(existsBefore, "setup: no token");

        vm.expectRevert(bytes("IneligibleToClaim"));
        e.run();

        assertEq(prime.stake(address(e)), 0, "no stake left");
        assertEq(prime.stakedAt(address(e)), 0, "no timestamp left");
        (bool exists, bool irrevocable) = prime.tokens(address(e));
        assertFalse(exists, "no Prime token minted");
        assertFalse(irrevocable, "no irrevocable token minted");
        assertEq(e.stakeWhenClaimed(), 0, "claim did not record a balance");
    }

    /// A staker who simply waits out the 90-day period still receives a revocable token.
    function test_patched_claimAfterStakingPeriod() public {
        Prime prime = new Prime();
        prime.deposit(10_000 ether);
        assertEq(prime.stakedAt(address(this)), 1, "clock starts at deposit");
        prime.elapse(90 days);
        prime.claim();

        (bool exists, bool irrevocable) = prime.tokens(address(this));
        assertTrue(exists, "revocable token minted");
        assertFalse(irrevocable, "claimed token is revocable");
        assertEq(prime.stake(address(this)), 10_000 ether, "stake remains");
        assertEq(prime.stakedAt(address(this)), 0, "claim still clears the clock");
    }

    /// Irrevocable issue does not wipe a live clock. A holder who keeps the XVS
    /// can claim a revocable token after that irrevocable token is burned.
    function test_patched_keptStakeClaimsAfterBurn() public {
        Prime prime = new Prime();
        prime.deposit(10_000 ether);
        prime.issue(true, one);
        assertEq(prime.stakedAt(address(this)), 1, "issue leaves the deposit clock");
        (bool exists, bool irrevocable) = prime.tokens(address(this));
        assertTrue(exists && irrevocable, "irrevocable token minted");

        prime.elapse(100 days);
        prime.burn(address(this));
        prime.claim();

        (exists, irrevocable) = prime.tokens(address(this));
        assertTrue(exists, "revocable token claimed");
        assertFalse(irrevocable, "claimed token is revocable");
        assertEq(prime.stake(address(this)), 10_000 ether, "stake kept");
        assertEq(prime.stakedAt(address(this)), 0, "claim clears the clock");
    }

    /// Full exit while a token exists clears the clock. Staking again starts a
    /// new period, and that later claim still succeeds.
    function test_patched_fullExitClearsClockAndRestakeCanClaim() public {
        Prime prime = new Prime();
        prime.deposit(10_000 ether);
        prime.issue(true, one);
        assertEq(prime.stakedAt(address(this)), 1, "issue leaves the deposit clock");

        prime.withdrawAll();
        assertEq(prime.stake(address(this)), 0, "stake withdrawn");
        assertEq(prime.stakedAt(address(this)), 0, "clock cleared");
        (bool exists, bool irrevocable) = prime.tokens(address(this));
        assertTrue(exists && irrevocable, "irrevocable token remains after exit");

        prime.elapse(100 days);
        prime.burn(address(this));
        vm.expectRevert(bytes("IneligibleToClaim"));
        prime.claim();
        (exists,) = prime.tokens(address(this));
        assertFalse(exists, "burned token was not replaced");

        prime.deposit(10_000 ether);
        assertEq(prime.stakedAt(address(this)), 1 + 100 days, "a new deposit starts a new clock");
        prime.elapse(90 days);
        prime.claim();
        (exists, irrevocable) = prime.tokens(address(this));
        assertTrue(exists, "revocable token after the fresh stake");
        assertFalse(irrevocable, "claimed token is revocable");
        assertEq(prime.stake(address(this)), 10_000 ether, "restaked balance remains");
    }
}
