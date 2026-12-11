// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OracleLess.execute sets the
// fill target's tokenIn allowance back to 0 right after target.call, as Oku shipped
// (gfx-labs/oku-custom-order-types commit c753e13). Everything else is byte-for-byte the
// vulnerable file, including the Exploit, the MaliciousTarget and the attack they run.
import "../patch/src/test/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address.sol";

/// @dev Honest fill target: pulls `spend` tokenIn from the caller and pays `pay` tokenOut.
contract HonestSwapper {
    IERC20 public tokenIn;
    IERC20 public tokenOut;

    constructor(IERC20 _tokenIn, IERC20 _tokenOut) {
        tokenIn = _tokenIn;
        tokenOut = _tokenOut;
    }

    function swap(uint256 spend, uint256 pay) external {
        tokenIn.transferFrom(msg.sender, address(this), spend);
        tokenOut.transfer(msg.sender, pay);
    }
}

// Patch verification for finding 44376 (Oku H-6, residual fill-target approval).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address_exp.sol (test_exploit).
//
// Run offline: forge test --offline -vv
contract OkuUnspentApprovalPatchTest is Test {
    address constant VICTIM = address(0xA11CE);

    /// Same attack, patched OracleLess: the fill leaves no allowance behind, so the run's
    /// own residual check fails and nothing is drained. A step-by-step replay of the same
    /// sequence shows the victim's 100e18 inventory stays in the vault.
    function test_patched_exploitBlocked() public {
        // 1) The PoC's Exploit, unchanged: run() reverts at its residual-allowance check.
        Exploit e = new Exploit();
        vm.expectRevert(bytes("residual allowance missing"));
        e.run();
        assertEq(e.tokenIn().balanceOf(address(e.attacker())), 0, "attacker received nothing");
        assertEq(e.tokenIn().allowance(address(e.oracleLess()), address(e.target())), 0, "no allowance");

        // 2) Replay the same calls one by one to assert the harm directly.
        MockToken tokenIn = new MockToken();
        MockToken tokenOut = new MockToken();
        OracleLess vault = new OracleLess();
        MaliciousTarget mal = new MaliciousTarget(IERC20(address(tokenIn)), IERC20(address(tokenOut)));
        address attacker = makeAddr("attacker");

        tokenIn.mint(address(this), 200 ether);
        tokenOut.mint(address(mal), 1);

        // Victim parks 100e18 as a pending order.
        tokenIn.approve(address(vault), 100 ether);
        uint96 victimOrder =
            vault.createOrder(IERC20(address(tokenIn)), IERC20(address(tokenIn)), 100 ether, 9 ether, VICTIM);

        // Attacker's 100e18 order, filled through the malicious target (spends 1 wei).
        tokenIn.approve(address(vault), 100 ether);
        uint96 attackerOrder =
            vault.createOrder(IERC20(address(tokenIn)), IERC20(address(tokenOut)), 100 ether, 0, attacker);
        vault.fillOrder(attackerOrder, address(mal), "");

        // Attacker got back only their own unspent tokenIn and the 1 wei tokenOut.
        assertEq(tokenIn.balanceOf(attacker), 100 ether - 1, "refund of own order only");
        assertEq(tokenOut.balanceOf(attacker), 1, "1 wei tokenOut");
        // The fix: no residual allowance for the target.
        assertEq(tokenIn.allowance(address(vault), address(mal)), 0, "allowance revoked");

        // The drain call now fails and the victim's inventory stays in the vault.
        vm.expectRevert(bytes("allow"));
        mal.spendAllowance(address(vault), attacker, 100 ether - 1);
        assertEq(tokenIn.balanceOf(address(vault)), 100 ether, "victim inventory intact");
        assertFalse(vault.filled(victimOrder), "victim order still pending");
    }

    /// Honest fills still work: a full fill and a partial fill (unspent tokenIn refunded),
    /// tokenOut delivered, and the target never keeps an allowance afterwards.
    function test_patched_honestFillsStillWork() public {
        MockToken tokenIn = new MockToken();
        MockToken tokenOut = new MockToken();
        OracleLess vault = new OracleLess();
        HonestSwapper swapper = new HonestSwapper(IERC20(address(tokenIn)), IERC20(address(tokenOut)));
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        tokenIn.mint(address(this), 150 ether);
        tokenOut.mint(address(swapper), 1000 ether);
        tokenIn.approve(address(vault), 150 ether);
        uint96 aliceOrder =
            vault.createOrder(IERC20(address(tokenIn)), IERC20(address(tokenOut)), 100 ether, 190 ether, alice);
        uint96 bobOrder =
            vault.createOrder(IERC20(address(tokenIn)), IERC20(address(tokenOut)), 50 ether, 40 ether, bob);
        assertEq(tokenIn.balanceOf(address(vault)), 150 ether, "inventory");

        // Full fill: swapper takes all 100e18 tokenIn, pays 200e18 tokenOut.
        vault.fillOrder(aliceOrder, address(swapper), abi.encodeCall(HonestSwapper.swap, (100 ether, 200 ether)));
        assertTrue(vault.filled(aliceOrder), "alice filled");
        assertEq(tokenOut.balanceOf(alice), 200 ether, "alice tokenOut");
        assertEq(tokenIn.balanceOf(alice), 0, "no refund on full fill");
        assertEq(tokenIn.allowance(address(vault), address(swapper)), 0, "no allowance after full fill");
        assertEq(tokenIn.balanceOf(address(vault)), 50 ether, "bob's inventory untouched");

        // Partial fill: swapper takes 30e18 of 50e18, pays 45e18; 20e18 refunded to bob.
        vault.fillOrder(bobOrder, address(swapper), abi.encodeCall(HonestSwapper.swap, (30 ether, 45 ether)));
        assertEq(tokenOut.balanceOf(bob), 45 ether, "bob tokenOut");
        assertEq(tokenIn.balanceOf(bob), 20 ether, "bob refund of unspent tokenIn");
        assertEq(tokenIn.allowance(address(vault), address(swapper)), 0, "no allowance after partial fill");
        assertEq(tokenIn.balanceOf(address(vault)), 0, "vault settled");
        assertEq(tokenIn.balanceOf(address(swapper)), 130 ether, "swapper received exactly what it spent");
    }
}
