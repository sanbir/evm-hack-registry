// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the slippage hook books
// each swap's loss before it runs, from the swap's own parameters (amountIn and the
// guaranteed amountOutMinimum) instead of a tokenOut balance delta, the design Aera
// shipped in PR 319. The router enforces the minimum like Uniswap does. The Exploit
// and the attack it runs are byte-for-byte the vulnerable file's.
import "../patch/src/test/58289-incorrect-calculation-of-the-received-swap-amount-allows-gua.sol";

// Patch verification for finding 58289 (balance-delta double-count bypasses the daily
// loss limit). The control (the attack succeeds on the original code) is the PoC's own
// test, test/58289-incorrect-calculation-of-the-received-swap-amount-allows-gua_exp.sol.
//
// Run offline: forge test --offline -vv

/// @dev A guardian that does declare a minimum on the bad swap and still nests a fair
///      swap from the router callback, to show the declared minimum cannot be faked.
contract NestingGuardian is ISwapCallback {
    Vault public vault;
    MockRouter public router;
    uint256 public constant MIN_OUT = 19_990 ether;

    function init(Vault _vault, MockRouter _router) external {
        vault = _vault;
        router = _router;
    }

    function onSwapCallback() external {
        vault.submit(false, 10 ether, MIN_OUT); // nested fair swap, 20000 DAI out
    }

    function attack() external {
        router.armCallback(address(this));
        vault.submit(true, 10 ether, MIN_OUT); // bad swap claiming a 19990 DAI minimum
    }
}

contract IncorrectSwapAmountPatchTest is Test {
    uint256 constant FAIR_RATE = 2000;
    uint256 constant DAILY_LOSS_LIMIT = 1000 ether;

    MockERC20 weth;
    MockERC20 dai;
    AttackerSink sink;
    MockRouter router;
    SlippageHook hook;

    function _deploy(address guardian) internal returns (Vault vault) {
        weth = new MockERC20("WETH");
        dai = new MockERC20("DAI");
        sink = new AttackerSink();
        router = new MockRouter(weth, dai, address(sink));
        hook = new SlippageHook(FAIR_RATE, DAILY_LOSS_LIMIT);
        vault = new Vault(weth, dai, router, hook, guardian);
        weth.mint(address(vault), 20 ether);
        dai.mint(address(router), 30000 ether);
    }

    /// Same attack, patched code: the bad swap declares no minimum, so its before-hook
    /// books the full 20000 DAI input value as loss and reverts on the 1000 DAI limit
    /// before any WETH moves. The nested swap never runs.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vault vault = e.vault();

        vm.expectRevert(bytes("ExceedsDailyLoss"));
        e.run();

        assertEq(e.weth().balanceOf(address(e.attackerSink())), 0, "sink got no WETH");
        assertEq(e.weth().balanceOf(address(vault)), 20 ether, "vault keeps its 20 WETH");
        assertEq(e.dai().balanceOf(address(vault)), 0, "no swap executed");
        assertEq(e.hook().cumulativeDailyLoss(address(vault)), 0, "nothing booked");
    }

    /// An honest fair swap with a realistic minimum still goes through, and the booked
    /// loss is the 10 DAI slippage tolerance the guardian declared.
    function test_patched_fairSwapWithMinimumStillWorks() public {
        Vault vault = _deploy(address(this));

        vault.submit(false, 10 ether, 19_990 ether);

        assertEq(dai.balanceOf(address(vault)), 20_000 ether, "vault received 20000 DAI");
        assertEq(weth.balanceOf(address(vault)), 10 ether, "10 WETH swapped");
        assertEq(hook.cumulativeDailyLoss(address(vault)), 10 ether, "worst-case loss booked");

        // a second swap is booked on top of the first and still within the limit
        dai.mint(address(router), 10_000 ether); // top up the pool for a second 20000 DAI fill
        vault.submit(false, 10 ether, 19_990 ether);
        assertEq(hook.cumulativeDailyLoss(address(vault)), 20 ether, "losses accumulate");
        assertEq(dai.balanceOf(address(vault)), 40_000 ether, "second swap paid");
    }

    /// Declaring a high minimum on the bad swap does not help: the minimum is checked
    /// against that swap's own output (1 DAI), not the vault's balance, so the router
    /// reverts and the nested fair swap is rolled back with it.
    function test_patched_declaredMinimumEnforcedOnNestedBadSwap() public {
        NestingGuardian g = new NestingGuardian();
        Vault vault = _deploy(address(g));
        g.init(vault, router);

        vm.expectRevert(bytes("Too little received"));
        g.attack();

        assertEq(weth.balanceOf(address(sink)), 0, "sink got no WETH");
        assertEq(weth.balanceOf(address(vault)), 20 ether, "vault keeps its 20 WETH");
        assertEq(hook.cumulativeDailyLoss(address(vault)), 0, "nothing booked");
    }

    /// A swap whose declared minimum leaves more than the daily limit of slippage is
    /// rejected up front.
    function test_patched_dailyLimitStillEnforced() public {
        Vault vault = _deploy(address(this));

        vm.expectRevert(bytes("ExceedsDailyLoss"));
        vault.submit(false, 10 ether, 18_000 ether); // up to 2000 DAI loss > 1000 limit

        assertEq(weth.balanceOf(address(vault)), 20 ether, "no WETH moved");
    }
}
