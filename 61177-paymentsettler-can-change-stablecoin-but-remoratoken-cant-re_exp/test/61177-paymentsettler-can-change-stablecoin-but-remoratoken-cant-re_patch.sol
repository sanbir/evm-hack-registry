// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RemoraToken no longer stores its
// own stablecoin. Its public stablecoin() reads PaymentSettler.stablecoin(), and claimDividend
// no longer compares two coins. This follows Remora's fix (commit ced21ba): remove stablecoin
// from RemoraToken and let PaymentSettler move the coins. Everything else, including the Exploit
// and the run it performs, is byte-for-byte the vulnerable file.
import "../patch/src/test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re.sol";
// The ORIGINAL contracts under other names, only for the contrast in
// test_vulnerable_fundingTheNewCoinDoesNotHelp.
import {
    Stablecoin as VulnStablecoin,
    PaymentSettler as VulnPaymentSettler,
    RemoraToken as VulnRemoraToken
} from "./61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re.sol";

// Patch verification for finding 61177 (PaymentSettler can change stablecoin, RemoraToken can't).
// The control (the claim is bricked on the original code) is the PoC's own test,
// test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61177PatchTest is Test {
    /// Same run, patched token: after changeStablecoin the token reports the settler's new coin,
    /// so the exploit's check that the token is stuck on the old coin fails and run() reverts.
    /// The two addresses can no longer disagree, and once the settler holds the coin it now
    /// uses, the holder's claim pays.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Stablecoin oldCoin = e.oldCoin();
        Stablecoin newCoin = e.newCoin();
        PaymentSettler settler = e.settler();
        RemoraToken token = e.token();

        vm.expectRevert(bytes("token coin stuck"));
        e.run();

        // The run was rolled back.
        assertEq(settler.stablecoin(), address(oldCoin), "settler coin unchanged");
        assertEq(oldCoin.balanceOf(address(settler)), 0, "no funding left behind");
        assertEq(token.dividendOwed(address(e)), 0, "no dividend booked");

        // The same steps as run(), without the exploit's assertions.
        oldCoin.mint(address(settler), 1000);
        token.setDividend(address(e), 1000);
        settler.changeStablecoin(address(newCoin));
        assertEq(token.stablecoin(), address(newCoin), "token follows the settler");
        assertEq(token.stablecoin(), settler.stablecoin(), "one coin, no mismatch");

        // The claim pays in the settler's current coin. The 1000 funded before the switch are
        // the old coin, so the settler first has to hold the new one (an operator step that the
        // original code could not complete: its claim stops at the coin comparison).
        newCoin.mint(address(settler), 1000);
        token.claimDividend(address(e));
        assertEq(newCoin.balanceOf(address(e)), 1000, "holder paid 1000");
        assertEq(newCoin.balanceOf(address(settler)), 0, "settler paid out");
        assertEq(token.dividendOwed(address(e)), 0, "dividend cleared");
        emit log_named_uint("holder paid after the switch (new USDC)", newCoin.balanceOf(address(e)));
    }

    /// Honest flow on the patched contracts: a claim before the switch pays in the old coin, a
    /// claim after the switch pays in the new one, and stablecoin() always matches the settler.
    function test_patched_claimPaysInTheSettlersCoin() public {
        Stablecoin oldCoin = new Stablecoin();
        Stablecoin newCoin = new Stablecoin();
        PaymentSettler settler = new PaymentSettler(address(oldCoin));
        RemoraToken token = new RemoraToken(address(oldCoin), settler);
        address holder = address(0xBEEF);

        assertEq(token.stablecoin(), address(oldCoin), "starts on the old coin");
        oldCoin.mint(address(settler), 1000);
        token.setDividend(holder, 1000);
        token.claimDividend(holder);
        assertEq(oldCoin.balanceOf(holder), 1000, "paid in the old coin");
        assertEq(oldCoin.balanceOf(address(settler)), 0, "settler empty");

        settler.changeStablecoin(address(newCoin));
        assertEq(token.stablecoin(), address(newCoin), "follows the switch");
        newCoin.mint(address(settler), 500);
        token.setDividend(holder, 500);
        token.claimDividend(holder);
        assertEq(newCoin.balanceOf(holder), 500, "paid in the new coin");
        assertEq(oldCoin.balanceOf(holder), 1000, "old payout untouched");
        assertEq(token.dividendOwed(holder), 0, "dividend cleared");

        vm.expectRevert(PaymentSettler.InvalidAddress.selector);
        settler.changeStablecoin(address(0));
    }

    /// Contrast on the ORIGINAL contracts: even after the settler is funded in the new coin,
    /// the claim still reverts on the coin comparison, because RemoraToken.stablecoin has no setter.
    function test_vulnerable_fundingTheNewCoinDoesNotHelp() public {
        VulnStablecoin oldCoin = new VulnStablecoin();
        VulnStablecoin newCoin = new VulnStablecoin();
        VulnPaymentSettler settler = new VulnPaymentSettler(address(oldCoin));
        VulnRemoraToken token = new VulnRemoraToken(address(oldCoin), settler);
        address holder = address(0xBEEF);

        token.setDividend(holder, 1000);
        settler.changeStablecoin(address(newCoin));
        newCoin.mint(address(settler), 1000);

        vm.expectRevert(bytes("stablecoin mismatch"));
        token.claimDividend(holder);
        assertEq(token.stablecoin(), address(oldCoin), "token stuck on the old coin");
        assertEq(newCoin.balanceOf(holder), 0, "holder paid nothing");
        assertEq(token.dividendOwed(holder), 1000, "dividend still owed");
    }
}
