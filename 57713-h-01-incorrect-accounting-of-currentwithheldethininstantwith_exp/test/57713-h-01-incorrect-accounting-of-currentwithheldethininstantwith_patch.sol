// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StPlumeMinter.withdraw() now
// subtracts the amount from currentWithheldETH on the instant path, the fix Mystic Finance
// shipped in commit bde77bc, and pays amount - fee as the real contract does. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, StPlumeMinter, EthToken} from
    "../patch/src/test/57713-h-01-incorrect-accounting-of-currentwithheldethininstantwith.sol";

// Patch verification for finding 57713 (instant withdraw leaves currentWithheldETH unchanged).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/57713-h-01-incorrect-accounting-of-currentwithheldethininstantwith_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57713PatchTest is Test {
    /// Same attack, patched minter: the withheld balance falls to 0 and Alice is paid 900,
    /// so the run's own check that the withheld balance stayed at 1,000 reverts and nothing
    /// is paid out.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EthToken token = e.ethToken();
        StPlumeMinter minter = e.minter();

        vm.expectRevert(bytes("withheld unchanged"));
        e.run();

        // The whole run is rolled back: Alice got nothing, the books were not inflated.
        assertEq(token.balanceOf(address(this)), 0, "alice paid nothing");
        assertEq(minter.currentWithheldETH(), 0, "no phantom withheld ETH");
        assertEq(minter.paid(), 0, "no payout recorded");

        // The same two calls the exploit makes, outside its require checks: the patched
        // minter pays the fair 900, keeps the 100 fee and clears the withheld balance.
        minter.fundWithheld(1_000e18);
        minter.withdraw(address(this), 1_000e18);
        assertEq(token.balanceOf(address(this)), 900e18, "alice paid the fair 900");
        assertEq(minter.paid(), minter.fairPayout(), "no overpayment");
        assertEq(minter.currentWithheldETH(), 0, "withheld falls by the full 1000");
        assertEq(minter.withHoldEth(), 100e18, "fee recorded");
        assertEq(token.balanceOf(address(minter)), 100e18, "fee kept by the minter");
    }

    /// Several instant withdrawals: currentWithheldETH tracks the ETH actually left, each
    /// user is paid amount - fee, and the minter's balance equals the recorded fees.
    function test_patched_instantWithdrawalsTrackWithheld() public {
        EthToken token = new EthToken();
        StPlumeMinter minter = new StPlumeMinter(token);
        minter.fundWithheld(1_000e18);

        minter.withdraw(address(0xA1), 400e18);
        assertEq(minter.currentWithheldETH(), 600e18, "1000 - 400");
        assertEq(token.balanceOf(address(0xA1)), 360e18, "400 - 10% fee");

        minter.withdraw(address(0xA2), 600e18);
        assertEq(minter.currentWithheldETH(), 0, "600 - 600");
        assertEq(token.balanceOf(address(0xA2)), 540e18, "600 - 10% fee");

        assertEq(minter.withHoldEth(), 100e18, "40 + 60 fees");
        assertEq(token.balanceOf(address(minter)), minter.withHoldEth(), "balance backs the recorded fees");

        // The withheld pool is empty, so a further instant withdrawal cannot be served from it.
        vm.expectRevert();
        minter.withdraw(address(0xA3), 1e18);
    }
}
