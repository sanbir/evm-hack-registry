// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {IERC20, IPennysia, IPennysiaErrors, PennysiaExploit, HonestToken} from "./Pennysia_exp.sol";

// Patch verification for the PennysiaSettlement arbitrary venue call (Nov 2026).
//
// The fix (patch/fix.diff): executeSyncAttempt reverts with VenueNotAllowed unless the
// route's venue is on an owner-managed allowlist (syncVenueAllowed, appended after the
// existing storage). The patched runtime in patch/runtime/<address>.hex is the patched
// source (patch/src/...) compiled with the on-chain contract's exact compiler settings; it
// is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-11-Pennysia_exp --match-path test/Pennysia_patch.sol -vv

interface IPennysiaPatched {
    function owner() external view returns (address);
    function syncVenueAllowed(address venue) external view returns (bool);
    function setSyncVenueAllowed(address venue, bool allowed) external;
}

interface IPennysiaPatchedErrors {
    error NotOwner();
}

/// A plain swap venue for the functionality test: pulls `amountIn` of the sell token from
/// its caller (the settlement contract, via the route approval) and pays out USDC.
contract MockSwapVenue {
    IERC20 internal constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);

    function swap(address sellToken, uint256 amountIn, uint256 amountOut) external {
        require(IERC20(sellToken).transferFrom(msg.sender, address(this), amountIn), "pull");
        (bool ok,) = address(USDC).call(abi.encodeWithSignature("transfer(address,uint256)", msg.sender, amountOut));
        require(ok, "pay");
    }
}

contract PennysiaPatchTest is Test {
    IERC20 internal constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    address internal constant SETTLEMENT = 0x3Aad97E5a91b8e43b7Dc830aCEb004307678795E;
    address internal constant VICTIM = 0xF2Ff84D45783BD64913903516FA44B419F266998;
    uint256 internal constant STEAL = 5_000e6;
    string constant PATCHED_RUNTIME = "patch/runtime/0x3aad97e5a91b8e43b7dc830aceb004307678795e.hex";

    function setUp() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string("http://127.0.0.1:8545"));
        vm.createSelectFork(rpc, 26_399_313);
        vm.label(SETTLEMENT, "PennysiaSettlement");
        vm.label(address(USDC), "USDC");
        vm.label(VICTIM, "Victim");
    }

    function _applyPatch() internal {
        vm.etch(SETTLEMENT, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the same exploit takes the victim's 5,000 USDC.
    function test_vulnerable_victimDrained() public {
        uint256 victimBefore = USDC.balanceOf(VICTIM);
        PennysiaExploit exploit = new PennysiaExploit();
        exploit.attack();
        emit log_named_decimal_uint("vulnerable: victim USDC lost", victimBefore - USDC.balanceOf(VICTIM), 6);
        emit log_named_decimal_uint("vulnerable: exploit USDC", USDC.balanceOf(address(exploit)), 6);
        assertEq(USDC.balanceOf(VICTIM), victimBefore - STEAL, "victim drained");
        assertEq(USDC.balanceOf(address(exploit)), STEAL, "exploit paid");
    }

    /// The patched contract: the same attack reverts and the victim keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        assertFalse(IPennysiaPatched(SETTLEMENT).syncVenueAllowed(address(USDC)), "USDC is not a venue");

        uint256 victimBefore = USDC.balanceOf(VICTIM);
        uint256 allowanceBefore = USDC.allowance(VICTIM, SETTLEMENT);
        uint256 settlementBefore = USDC.balanceOf(SETTLEMENT);

        PennysiaExploit exploit = new PennysiaExploit();
        vm.expectRevert(IPennysiaErrors.AllSoftAttemptsFailed.selector);
        exploit.attack();

        emit log_named_decimal_uint("patched: victim USDC", USDC.balanceOf(VICTIM), 6);
        emit log_named_decimal_uint("patched: exploit USDC", USDC.balanceOf(address(exploit)), 6);
        assertEq(USDC.balanceOf(VICTIM), victimBefore, "victim keeps its USDC");
        assertEq(USDC.allowance(VICTIM, SETTLEMENT), allowanceBefore, "approval not spent");
        assertEq(USDC.balanceOf(address(exploit)), 0, "exploit gets nothing");
        assertEq(USDC.balanceOf(SETTLEMENT), settlementBefore, "settlement unchanged");
    }

    /// Only the owner can allowlist a venue, so an attacker cannot add USDC itself.
    function test_patched_onlyOwnerCanAllowVenue() public {
        _applyPatch();
        vm.prank(makeAddr("attacker"));
        vm.expectRevert(IPennysiaPatchedErrors.NotOwner.selector);
        IPennysiaPatched(SETTLEMENT).setSyncVenueAllowed(address(USDC), true);
        assertFalse(IPennysiaPatched(SETTLEMENT).syncVenueAllowed(address(USDC)));

        address owner = IPennysiaPatched(SETTLEMENT).owner();
        vm.prank(owner);
        IPennysiaPatched(SETTLEMENT).setSyncVenueAllowed(address(USDC), true);
        assertTrue(IPennysiaPatched(SETTLEMENT).syncVenueAllowed(address(USDC)));
    }

    /// The SYNC path still works for an honest swap through an allowlisted venue.
    function test_patched_allowlistedVenueSwapStillWorks() public {
        _applyPatch();
        MockSwapVenue venue = new MockSwapVenue();
        deal(address(USDC), address(venue), 1_000e6);
        vm.prank(IPennysiaPatched(SETTLEMENT).owner());
        IPennysiaPatched(SETTLEMENT).setSyncVenueAllowed(address(venue), true);

        address user = makeAddr("user");
        HonestToken sell = new HonestToken();
        sell.mint(user, 100e18);
        vm.prank(user);
        sell.approve(SETTLEMENT, 100e18);

        IPennysia.Route[] memory routes = new IPennysia.Route[](1);
        routes[0] = IPennysia.Route({
            kind: 0,
            spendAs: address(sell),
            quotedReturn: 250e6,
            value: 0,
            venue: address(venue),
            allowanceTarget: address(venue),
            approvalMode: 0,
            callData: abi.encodeCall(MockSwapVenue.swap, (address(sell), 100e18, 250e6))
        });

        uint256 victimBefore = USDC.balanceOf(VICTIM);
        vm.prank(user);
        uint256 got = IPennysia(SETTLEMENT).executeSwap(routes, address(sell), address(USDC), 100e18, 250e6, block.timestamp);

        emit log_named_decimal_uint("patched: honest swap USDC out", got, 6);
        assertEq(got, 250e6, "net output");
        assertEq(USDC.balanceOf(user), 250e6, "user paid");
        assertEq(sell.balanceOf(user), 0, "sell token pulled");
        assertEq(sell.balanceOf(address(venue)), 100e18, "venue received the input");
        assertEq(USDC.balanceOf(VICTIM), victimBefore, "bystander untouched");
    }
}
