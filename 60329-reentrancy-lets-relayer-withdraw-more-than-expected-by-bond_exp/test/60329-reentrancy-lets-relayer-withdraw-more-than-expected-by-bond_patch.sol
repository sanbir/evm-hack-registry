// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BondManager.finalizeWithdrawalBond
// is nonReentrant and clears the request, reduces totalLocked and debits the relayer's bond
// before the token transfer (Quantstamp's recommendation: non-reentrant modifier plus
// Checks-Effects-Interactions). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/60329-reentrancy-lets-relayer-withdraw-more-than-expected-by-bond.sol";

/// A relayer contract that re-enters finalizeWithdrawalBond from the token callback without
/// swallowing the error, to show the reentrant call itself is rejected.
contract StrictReentrantRelayer is IReceiver {
    BondManager public bond;
    CallbackToken public token;
    bytes public reentryError;

    constructor(BondManager _bond, CallbackToken _token) {
        bond = _bond;
        token = _token;
    }

    function onTokenReceived(address, uint256) external override {
        try bond.finalizeWithdrawalBond() {} catch (bytes memory err) {
            reentryError = err;
        }
    }

    function withdraw(uint256 amount) external {
        bond.executeWithdrawBond(amount);
        bond.finalizeWithdrawalBond();
    }
}

// Patch verification for finding 60329 (reentrancy in BondManager.finalizeWithdrawalBond).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/60329-reentrancy-lets-relayer-withdraw-more-than-expected-by-bond_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding60329PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant VICTIM = 0x8888888888888888888888888888888888888888;

    /// Same attack, patched BondManager: the callback's re-entry is rejected, the relayer
    /// gets only its 30, and run()'s check that it pulled 90 reverts the whole run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("pulled"));
        e.run();

        // The run is rolled back: no token or bond was created, nothing reached the relayer.
        assertEq(address(e.token()), address(0), "run rolled back");
        assertEq(e.pulled(), 0, "nothing pulled");

        // Replay the attack's steps outside run() to see the patched state when it does not revert.
        CallbackToken token = new CallbackToken();
        BondManager bond = new BondManager(token);
        StrictReentrantRelayer relayer = new StrictReentrantRelayer(bond, token);
        bond.depositFor(address(relayer), 30 ether);
        bond.depositFor(VICTIM, 70 ether);
        relayer.withdraw(30 ether);

        assertEq(token.balanceOf(address(relayer)), 30 ether, "only the requested 30");
        assertEq(token.balanceOf(address(bond)), 70 ether, "other relayer's 70 stays");
        assertEq(bond.totalLocked(), 70 ether, "accounting matches the balance");
        assertEq(bond.withdrawalAmount(address(relayer)), 0, "request cleared");
        assertEq(bond.bondOf(address(relayer)), 0, "relayer's bond debited");
        assertEq(bond.bondOf(VICTIM), 70 ether, "other relayer's bond untouched");
        assertEq(relayer.reentryError(), abi.encodeWithSignature("Error(string)", "reentrant"), "re-entry rejected");
        assertEq(token.balanceOf(ATTACKER), 0, "attacker got nothing");
    }

    /// An honest relayer (an EOA, no callback) can still bond, request and finalize a withdrawal;
    /// it can request again afterwards, and the lock is released between calls.
    function test_patched_honestWithdrawalStillWorks() public {
        CallbackToken token = new CallbackToken();
        BondManager bond = new BondManager(token);
        address relayer = makeAddr("relayer");
        bond.depositFor(relayer, 30 ether);
        bond.depositFor(VICTIM, 70 ether);

        vm.startPrank(relayer);
        bond.executeWithdrawBond(20 ether);
        bond.finalizeWithdrawalBond();
        assertEq(token.balanceOf(relayer), 20 ether, "first withdrawal");
        assertEq(bond.totalLocked(), 80 ether, "totalLocked after first");
        assertEq(bond.withdrawalAmount(relayer), 0, "first request cleared");

        vm.expectRevert(bytes("none"));
        bond.finalizeWithdrawalBond();

        bond.executeWithdrawBond(10 ether);
        bond.finalizeWithdrawalBond();
        vm.stopPrank();

        assertEq(token.balanceOf(relayer), 30 ether, "both withdrawals paid");
        assertEq(token.balanceOf(address(bond)), 70 ether, "bond keeps the rest");
        assertEq(bond.totalLocked(), 70 ether, "totalLocked matches");
        assertEq(bond.bondOf(relayer), 0, "relayer's bond fully withdrawn");
    }

    /// After withdrawing its whole bond, a relayer cannot request another withdrawal:
    /// the bond is debited on finalize, so the other relayer's 70 cannot be reached by
    /// repeating the honest flow either.
    function test_patched_cannotWithdrawBeyondOwnBond() public {
        CallbackToken token = new CallbackToken();
        BondManager bond = new BondManager(token);
        address relayer = makeAddr("relayer");
        bond.depositFor(relayer, 30 ether);
        bond.depositFor(VICTIM, 70 ether);

        vm.startPrank(relayer);
        bond.executeWithdrawBond(30 ether);
        bond.finalizeWithdrawalBond();
        vm.expectRevert(bytes("bond"));
        bond.executeWithdrawBond(30 ether);
        vm.stopPrank();

        assertEq(token.balanceOf(relayer), 30 ether, "only its own 30");
        assertEq(token.balanceOf(address(bond)), 70 ether, "other relayer's 70 stays");
        assertEq(bond.bondOf(VICTIM), 70 ether, "other relayer's bond untouched");
    }
}
