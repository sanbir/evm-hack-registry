// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingManager no longer
// initializes unstakeFeeRate on its declaration, and setToken, the proxy's setup call
// (the model's stand-in for Kinetiq's initialize(), which sets the token and the fee),
// writes unstakeFeeRate = 10 into proxy storage. This is the change Kinetiq shipped in
// e2bac5c. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/58595-initialization-upon-declaration-will-not-work-for-proxied-co.sol";

// Patch verification for finding 58595 (declaration initializer never reaches the proxy).
// The control (the proxy pays 1,000 with a 0 fee on the original code) is the PoC's own
// test, test/58595-initialization-upon-declaration-will-not-work-for-proxied-co_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58595PatchTest is Test {
    uint256 internal constant AMOUNT = 1_000e18;

    /// Same run, patched StakingManager: setToken writes the fee into the proxy, so the
    /// proxy unstake pays 900, not 1,000. The run's own checks expect the buggy state
    /// (implementation rate 10, proxy rate 0) and revert, rolling everything back.
    /// Replaying the proxy flow by hand then shows the proxy charges the fee.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EthToken token = e.ethToken();
        Proxy proxy = e.proxy();

        vm.expectRevert(bytes("implementation fee is 10"));
        e.run();

        // The run was rolled back: nothing minted, nothing paid out.
        assertEq(token.balanceOf(address(this)), 0, "user got nothing");
        assertEq(token.balanceOf(address(proxy)), 0, "proxy unfunded after rollback");

        // The same proxy flow the run performs: fund, setToken, unstake 1,000.
        token.mint(address(proxy), AMOUNT);
        StakingManager(address(proxy)).setToken(token);
        assertEq(StakingManager(address(proxy)).unstakeFeeRate(), 10, "proxy fee slot is 10");
        uint256 paid = StakingManager(address(proxy)).unstake(address(this), AMOUNT);

        assertEq(paid, 900e18, "proxy pays the fair 900");
        assertEq(token.balanceOf(address(this)), 900e18, "user receives 900, not 1000");
        assertEq(token.balanceOf(address(proxy)), 100e18, "proxy keeps the 100 fee");
        console2.log("patched proxy payout for 1000 unstaked");
        console2.log(paid);
    }

    /// The patched StakingManager still works behind a proxy: setup writes the token and
    /// the fee, unstake charges 10%, initializeFee still sets 10, and a zero amount pays 0.
    function test_patched_proxyUnstakeChargesFee() public {
        EthToken token = new EthToken();
        StakingManager impl = new StakingManager(token);
        Proxy proxy = new Proxy(address(impl));
        StakingManager sm = StakingManager(address(proxy));

        assertEq(sm.unstakeFeeRate(), 0, "nothing set before setup");
        sm.setToken(token);
        assertEq(address(sm.ethToken()), address(token), "token in proxy storage");
        assertEq(sm.unstakeFeeRate(), 10, "fee in proxy storage");

        token.mint(address(proxy), 300e18);
        address alice = address(0xA11CE);
        assertEq(sm.unstake(alice, 200e18), 180e18, "200 unstaked pays 180");
        assertEq(token.balanceOf(alice), 180e18, "alice paid 180");
        assertEq(token.balanceOf(address(proxy)), 120e18, "proxy keeps 100 left + 20 fee");
        assertEq(sm.unstake(alice, 0), 0, "zero pays zero");

        // The explicit initializer still writes the same rate.
        sm.initializeFee();
        assertEq(sm.unstakeFeeRate(), 10, "initializeFee keeps 10");
        assertEq(sm.unstake(alice, 100e18), 90e18, "100 unstaked pays 90");
        assertEq(token.balanceOf(address(proxy)), 30e18, "fees stay in the proxy");
    }
}
