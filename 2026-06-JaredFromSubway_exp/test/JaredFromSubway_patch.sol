// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
// The PATCHED copy of the Playground model (patch/fix.diff): after the baited hop the
// mock bot revokes the bait wrapper's unspent WETH allowance (approve(bait, 0)).
// Everything else, including the staging exploit and the bait wrappers, is byte-for-byte
// the original model.
import {IWETH, BaitWrapper, MockMEVBot, JaredStagingExploit} from "../patch/src/test/2026-06-JaredFromSubway.sol";
// The ORIGINAL model, for the control test.
import {MockMEVBot as VulnMockMEVBot, JaredStagingExploit as VulnJaredStagingExploit} from "./2026-06-JaredFromSubway.sol";

/// An honest arb route: the hop really pulls the approved WETH (fully or partly).
contract HonestWrapper {
    uint256 public immutable pullAmt;

    constructor(uint256 pullAmt_) {
        pullAmt = pullAmt_;
    }

    function hop(address weth) external {
        IWETH(weth).transferFrom(msg.sender, address(this), pullAmt);
    }
}

interface IWETHAllowance {
    function allowance(address owner, address spender) external view returns (uint256);
}

// Patch verification for the JaredFromSubway Playground model (STAGE -> LURE -> SWEEP).
// The mock bot is installed at the real victim address and funded with the real
// 1,474.58 WETH it lost, exactly like the Playground (config codeOverrides + dealToken).
// The patched bot runtime etched here is the file the Playground overlay installs:
// patch/codeoverride/0x1f2f10d1c40777ae1da742455c65828ff36df387.hex.
//
// Run offline: _shared/run_poc.sh 2026-06-JaredFromSubway_exp -vv
contract JaredFromSubwayPatchTest is Test {
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant BOT = 0x1f2F10D1C40777AE1Da742455c65828FF36Df387;
    address constant PROFIT = 0x3e37f4A10d771Ba9dE44b6d301410b1BEdeA65d0;
    address constant CALLER = 0x5aF38735B215b00aa7C9f93fEd7ee415CeCB36e1;
    uint256 constant FORK_BLOCK = 25_360_695;
    uint256 constant WETH_DRAINED = 1_474_582_523_004_994_977_792;
    string constant PATCHED_BOT_RUNTIME = "patch/codeoverride/0x1f2f10d1c40777ae1da742455c65828ff36df387.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
    }

    function _installBot(bytes memory runtime) internal {
        vm.etch(BOT, runtime);
        deal(WETH, BOT, WETH_DRAINED);
    }

    function _applyPatch() internal {
        _installBot(vm.parseBytes(vm.trim(vm.readFile(PATCHED_BOT_RUNTIME))));
    }

    /// Control: the original model drains the bot's whole WETH inventory.
    function test_vulnerable_residualAllowanceDrainsBot() public {
        _installBot(type(VulnMockMEVBot).runtimeCode);
        uint256 profitBefore = IWETH(WETH).balanceOf(PROFIT);

        vm.prank(CALLER, CALLER);
        VulnJaredStagingExploit exploit = new VulnJaredStagingExploit(PROFIT);
        vm.prank(CALLER, CALLER);
        exploit.attack();

        uint256 gained = IWETH(WETH).balanceOf(PROFIT) - profitBefore;
        assertEq(gained, WETH_DRAINED, "attacker sweeps the bot's WETH");
        assertEq(IWETH(WETH).balanceOf(BOT), 0, "bot drained");
        emit log_named_decimal_uint("Vulnerable: WETH swept from the bot", gained, 18);
    }

    /// Same attack, patched bot: every bait's allowance is back to 0 after its hop, so the
    /// first sweep transferFrom fails WETH's allowance check and the whole attack reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 profitBefore = IWETH(WETH).balanceOf(PROFIT);

        vm.prank(CALLER, CALLER);
        JaredStagingExploit exploit = new JaredStagingExploit(PROFIT);
        vm.expectRevert(bytes(""));
        vm.prank(CALLER, CALLER);
        exploit.attack();

        assertEq(IWETH(WETH).balanceOf(BOT), WETH_DRAINED, "bot keeps all its WETH");
        assertEq(IWETH(WETH).balanceOf(PROFIT), profitBefore, "attacker gains nothing");
        emit log_named_decimal_uint("Patched: bot WETH after the attack", IWETH(WETH).balanceOf(BOT), 18);
    }

    /// The baited hop itself still runs, but leaves no allowance behind for a later pull.
    function test_patched_baitedHopLeavesNoAllowance() public {
        _applyPatch();
        BaitWrapper bait = new BaitWrapper();
        MockMEVBot(BOT).runBaitedArb(WETH, address(bait), WETH_DRAINED);
        assertEq(IWETHAllowance(WETH).allowance(BOT, address(bait)), 0, "no residual allowance");

        vm.expectRevert(bytes(""));
        bait.pull(WETH, BOT, PROFIT, 1);
        assertEq(IWETH(WETH).balanceOf(BOT), WETH_DRAINED, "bot keeps its WETH");
    }

    /// Honest routes still work: a hop that spends the approval gets its WETH, and one that
    /// spends only part of it has the rest revoked.
    function test_patched_honestHopStillPullsFunds() public {
        _applyPatch();
        HonestWrapper full = new HonestWrapper(10 ether);
        MockMEVBot(BOT).runBaitedArb(WETH, address(full), 10 ether);
        assertEq(IWETH(WETH).balanceOf(address(full)), 10 ether, "full hop received its WETH");
        assertEq(IWETHAllowance(WETH).allowance(BOT, address(full)), 0, "full hop: allowance 0");

        HonestWrapper part = new HonestWrapper(3 ether);
        MockMEVBot(BOT).runBaitedArb(WETH, address(part), 10 ether);
        assertEq(IWETH(WETH).balanceOf(address(part)), 3 ether, "partial hop received 3 WETH");
        assertEq(IWETHAllowance(WETH).allowance(BOT, address(part)), 0, "partial hop: 7 WETH residual revoked");

        assertEq(IWETH(WETH).balanceOf(BOT), WETH_DRAINED - 13 ether, "bot paid exactly what the hops used");
    }
}
