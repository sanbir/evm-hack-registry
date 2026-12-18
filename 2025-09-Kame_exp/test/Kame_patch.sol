// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
// The PATCHED copy of the Playground model (patch/fix.diff): MiniAggregationRouter.swap()
// only calls executors the owner registered. MiniUSDC and KameDrain are unchanged.
import {MiniUSDC, MiniAggregationRouter, KameDrain} from "../patch/src/test/2025-09-Kame.sol";
// The ORIGINAL model, for the control test.
import {
    MiniUSDC as VulnMiniUSDC,
    MiniAggregationRouter as VulnMiniAggregationRouter,
    KameDrain as VulnKameDrain
} from "./2025-09-Kame.sol";

// An honest liquidity adapter for the functionality test: it pays `amount` of its own token
// reserve to `to` and returns the amount, as a registered swap executor would.
contract MockSwapExecutor {
    MiniUSDC public immutable token;

    constructor(MiniUSDC token_) {
        token = token_;
    }

    function fill(address to, uint256 amount) external returns (uint256) {
        token.transfer(to, amount);
        return amount;
    }
}

// Patch verification for the Kame AggregationRouter model. The Sei archive is pruned at the
// attack block, so - exactly like the Playground (config codeOverrides + setup.steps) - the
// shims are installed at the real addresses and the victim gets 18,167.88 USDC and an
// unlimited approval to the router. The patched router runtime etched here is the file the
// Playground overlay installs: patch/codeoverride/<router>.hex.
//
// Run: _shared/run_poc.sh 2025-09-Kame_exp --match-path test/Kame_patch.sol -vv
contract KamePatchTest is Test {
    address constant USDC = 0xe15fC38F6D8c56aF07bbCBe3BAf5708A2Bf42392;
    address constant ROUTER = 0x14bb98581Ac1F1a43fD148db7d7D793308Dc4d80;
    address constant VICTIM = 0x9A9F47F38276f7F7618Aa50Ba94B49693293Ab50;
    address constant ATTACKER = 0x000000000000000000000000000000000000dEaD; // the Playground's attacker
    uint256 constant VICTIM_BALANCE = 18_167_880_000; // 18,167.88 USDC (6 decimals)
    string constant PATCHED_ROUTER_RUNTIME = "patch/codeoverride/0x14bb98581ac1f1a43fd148db7d7d793308dc4d80.hex";

    address routerOwner = makeAddr("router owner");
    address user = makeAddr("honest user");

    function _installVulnerable() internal {
        vm.etch(USDC, type(VulnMiniUSDC).runtimeCode);
        vm.etch(ROUTER, type(VulnMiniAggregationRouter).runtimeCode);
        VulnMiniUSDC(USDC).seed(VICTIM, ROUTER, VICTIM_BALANCE, type(uint256).max);
    }

    function _applyPatch() internal {
        vm.etch(USDC, type(MiniUSDC).runtimeCode);
        vm.etch(ROUTER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_ROUTER_RUNTIME))));
        MiniUSDC(USDC).seed(VICTIM, ROUTER, VICTIM_BALANCE, type(uint256).max);
    }

    function _usdc(address a) internal view returns (uint256) {
        return MiniUSDC(USDC).balanceOf(a);
    }

    /// Control: on the original router the attacker points executor at USDC with
    /// transferFrom(victim, attacker, balance) and the router, the approved spender, pays out.
    function test_vulnerable_approvalDrained() public {
        _installVulnerable();
        VulnKameDrain drain = new VulnKameDrain(ATTACKER);
        vm.prank(ATTACKER);
        drain.run();

        assertEq(_usdc(ATTACKER), VICTIM_BALANCE, "attacker takes the victim's USDC");
        assertEq(_usdc(VICTIM), 0, "victim drained");
        emit log_named_decimal_uint("Vulnerable: attacker USDC", _usdc(ATTACKER), 6);
        emit log_named_decimal_uint("Vulnerable: victim USDC left", _usdc(VICTIM), 6);
    }

    /// Same attack, patched router: USDC is not a registered executor, so swap() reverts
    /// before the call and the victim's approval is never used.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        KameDrain drain = new KameDrain(ATTACKER);
        vm.expectRevert(bytes("executor not allowed"));
        vm.prank(ATTACKER);
        drain.run();

        assertEq(_usdc(ATTACKER), 0, "attacker gains nothing");
        assertEq(_usdc(VICTIM), VICTIM_BALANCE, "victim keeps 18,167.88 USDC");
        assertEq(MiniUSDC(USDC).allowance(VICTIM, ROUTER), type(uint256).max, "approval untouched");
        emit log_named_decimal_uint("Patched: victim USDC after the attack", _usdc(VICTIM), 6);
    }

    /// Honest flow: the owner registers a liquidity adapter, and a swap through it still
    /// executes and returns the adapter's output. Registering an executor does not open the
    /// token itself as a call target, and only the owner can register.
    function test_patched_registeredExecutorSwapStillWorks() public {
        _applyPatch();
        // The real router is Ownable; give the etched copy an owner (slot 0, as in the source).
        vm.store(ROUTER, bytes32(uint256(0)), bytes32(uint256(uint160(routerOwner))));
        assertEq(MiniAggregationRouter(ROUTER).owner(), routerOwner, "owner slot");

        MockSwapExecutor adapter = new MockSwapExecutor(MiniUSDC(USDC));
        MiniUSDC(USDC).seed(address(adapter), address(0), 1_000e6, 0); // adapter liquidity

        vm.prank(user);
        vm.expectRevert(bytes("not owner"));
        MiniAggregationRouter(ROUTER).setExecutor(address(adapter), true);

        vm.prank(routerOwner);
        MiniAggregationRouter(ROUTER).setExecutor(address(adapter), true);
        assertTrue(MiniAggregationRouter(ROUTER).isExecutor(address(adapter)), "adapter registered");

        MiniAggregationRouter.SwapParams memory p;
        p.srcToken = USDC;
        p.dstToken = USDC;
        p.amount = 100e6;
        p.executor = payable(address(adapter));
        p.executeParams = abi.encodeCall(MockSwapExecutor.fill, (user, 100e6));
        p.extraData = hex"01";
        vm.prank(user);
        uint256 out = MiniAggregationRouter(ROUTER).swap(p);

        assertEq(out, 100e6, "swap returns the executor's output");
        assertEq(_usdc(user), 100e6, "user receives the swap output");
        emit log_named_decimal_uint("Patched: honest swap output (USDC)", out, 6);

        // The attack is still blocked with a registered executor in place.
        KameDrain drain = new KameDrain(ATTACKER);
        vm.expectRevert(bytes("executor not allowed"));
        vm.prank(ATTACKER);
        drain.run();
        assertEq(_usdc(VICTIM), VICTIM_BALANCE, "victim keeps its USDC");
    }
}
