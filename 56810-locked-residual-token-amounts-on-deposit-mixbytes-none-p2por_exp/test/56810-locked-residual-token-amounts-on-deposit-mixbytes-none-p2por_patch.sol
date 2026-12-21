// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): P2pYieldProxy._deposit
// forwards the leftover fee to the treasury, the fix P2P.org shipped in commit
// b7b2a4f. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs. P2pYieldProxyFixed is left unchanged.
import "../patch/src/test/56810-locked-residual-token-amounts-on-deposit-mixbytes-none-p2por.sol";

// Patch verification for finding 56810 (locked residual token amounts on deposit).
// The control (the residual stays locked on the original code) is the PoC's own
// test, test/56810-locked-residual-token-amounts-on-deposit-mixbytes-none-p2por_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56810PatchTest is Test {
    address constant TREASURY = address(0xBEEF);

    /// Same attack, patched proxy: the residual is forwarded during deposit, so
    /// withdrawAll leaves nothing stuck on the proxy.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        assertEq(e.forwarded(), 8_000 ether, "80% still forwarded");
        assertEq(e.accounted(), 8_000 ether, "only forwarded amount is tracked");
        assertEq(e.userGot(), 8_000 ether, "user still withdraws the accounted 8000");
        assertEq(e.residualBeforeWithdraw(), 0, "proxy holds nothing after deposit");
        assertEq(e.residualLocked(), 0, "no residual locked");
        assertEq(e.proxyAfterWithdraw(), 0, "proxy empty after withdraw");
        assertEq(e.token().balanceOf(address(e.proxy())), 0, "proxy YLD balance is 0");
        assertEq(e.token().balanceOf(TREASURY), 2_000 ether, "treasury received the residual");
        assertEq(e.token().balanceOf(address(e)), 8_000 ether, "user holds the withdrawn 8000");
        assertEq(e.token().balanceOf(address(e.underlying())), 0, "underlying paid out the 8000");
    }

    /// Honest deposit and withdraw still work: the user receives the accounted
    /// amount, the treasury receives the fee, and a 100% client share leaves no fee.
    function test_patched_depositAndWithdrawStillWork() public {
        Mini token = new Mini();
        Underlying underlying = new Underlying(token);
        P2pYieldProxy proxy = new P2pYieldProxy(token, underlying, 8_000);

        token.mint(address(this), 10_000 ether);
        token.approve(address(proxy), 10_000 ether);
        proxy._deposit(10_000 ether);

        assertEq(proxy.deposits(address(this)), 8_000 ether, "accounted deposit");
        assertEq(token.balanceOf(address(proxy)), 0, "proxy keeps nothing after deposit");
        assertEq(token.balanceOf(address(underlying)), 8_000 ether, "underlying holds forwarded amount");
        assertEq(token.balanceOf(TREASURY), 2_000 ether, "treasury holds the fee");

        uint256 got = proxy.withdrawAll();
        assertEq(got, 8_000 ether, "user receives accounted deposit");
        assertEq(token.balanceOf(address(this)), 8_000 ether, "user YLD after withdraw");
        assertEq(token.balanceOf(address(proxy)), 0, "proxy keeps nothing after withdraw");
        assertEq(proxy.deposits(address(this)), 0, "deposit cleared");

        Mini tokenFull = new Mini();
        Underlying underlyingFull = new Underlying(tokenFull);
        P2pYieldProxy proxyFull = new P2pYieldProxy(tokenFull, underlyingFull, 10_000);
        tokenFull.mint(address(this), 10_000 ether);
        tokenFull.approve(address(proxyFull), 10_000 ether);
        proxyFull._deposit(10_000 ether);
        assertEq(proxyFull.withdrawAll(), 10_000 ether, "full share withdraws everything");
        assertEq(tokenFull.balanceOf(address(proxyFull)), 0, "no residual at 10000 bps");
        assertEq(tokenFull.balanceOf(TREASURY), 0, "full-share deposit sends no fee");
    }
}
