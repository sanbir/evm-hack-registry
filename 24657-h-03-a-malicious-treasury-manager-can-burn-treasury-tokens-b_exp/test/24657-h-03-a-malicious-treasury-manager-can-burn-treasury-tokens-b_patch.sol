// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched EIP1271Wallet: _validateOrder requires makerFee == 0 and takerFee == 0,
// the checks Notional shipped in staked-note commit dcab4a1. The Exploit is unchanged.
import "../patch/src/test/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b.sol";

// The control (the attack succeeds on the original code) is the PoC's own test,
// test/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract NotionalTreasuryFeePatchTest is Test {
    /// Same attack, patched wallet: validation reverts and no token moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.comp().balanceOf(address(e.wallet())), 100e18, "setup COMP");
        assertEq(e.weth().balanceOf(address(e.wallet())), 0, "setup WETH");
        assertEq(e.weth().balanceOf(address(e)), 50e18, "setup manager WETH");
        assertEq(e.comp().balanceOf(address(e)), 0, "setup manager COMP");

        vm.expectRevert(bytes("maker fee must be 0"));
        e.run();

        assertEq(e.comp().balanceOf(address(e.wallet())), 100e18, "treasury COMP unchanged");
        assertEq(e.weth().balanceOf(address(e.wallet())), 0, "treasury WETH unchanged");
        assertEq(e.weth().balanceOf(address(e)), 50e18, "manager WETH unchanged");
        assertEq(e.comp().balanceOf(address(e)), 0, "manager got no COMP");
    }

    /// A zero-fee order still sells COMP for WETH. A non-zero takerFee is rejected
    /// and moves nothing.
    function test_patched_zeroFeeSwapPaysTreasury() public {
        MockERC20 weth = new MockERC20("WETH", 18);
        MockERC20 comp = new MockERC20("COMP", 18);
        MockOracle oracle = new MockOracle(int256(5e17));
        EIP1271Wallet wallet = new EIP1271Wallet(weth, address(this));
        wallet.setOracle(address(comp), address(oracle), 1e8);

        comp.mint(address(wallet), 100e18);
        weth.mint(address(this), 50e18);
        weth.approve(address(wallet), type(uint256).max);

        EIP1271Wallet.Order memory badTakerFee = EIP1271Wallet.Order({
            makerToken: address(comp),
            takerToken: address(weth),
            feeRecipient: address(0),
            makerAmount: 100e18,
            takerAmount: 50e18,
            makerFee: 0,
            takerFee: 1
        });
        vm.expectRevert(bytes("taker fee must be 0"));
        wallet.validateOrder(badTakerFee);
        assertEq(comp.balanceOf(address(wallet)), 100e18, "takerFee reject moved COMP");
        assertEq(weth.balanceOf(address(wallet)), 0, "takerFee reject moved WETH");

        EIP1271Wallet.Order memory order = EIP1271Wallet.Order({
            makerToken: address(comp),
            takerToken: address(weth),
            feeRecipient: address(0),
            makerAmount: 100e18,
            takerAmount: 50e18,
            makerFee: 0,
            takerFee: 0
        });
        assertTrue(wallet.validateOrder(order), "zero-fee order valid");
        wallet.fillOrder(order, address(this));

        assertEq(comp.balanceOf(address(wallet)), 0, "treasury sold COMP");
        assertEq(weth.balanceOf(address(wallet)), 50e18, "treasury received WETH");
        assertEq(comp.balanceOf(address(this)), 100e18, "taker received COMP");
        assertEq(weth.balanceOf(address(this)), 0, "taker paid WETH");
    }
}
